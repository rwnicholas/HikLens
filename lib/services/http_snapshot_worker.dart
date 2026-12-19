import 'dart:async';
import 'dart:typed_data';

import '../models/dvr_config.dart';
import 'cancellable_delay.dart';
import 'digest_http_client.dart';

class HttpSnapshotFrame {
  const HttpSnapshotFrame({
    required this.channel,
    required this.jpegBytes,
    required this.width,
    required this.height,
  });

  final int channel;
  final Uint8List jpegBytes;
  final int width;
  final int height;
}

/// Polls Hikvision ISAPI JPEG snapshots using persistent HTTP Digest keep-alive
/// sessions with selectable FPS, image validation, and cancellable backoff.
class HttpSnapshotWorker {
  HttpSnapshotWorker({
    required this.channel,
    required this.config,
    required this.onFrame,
    required this.onStatus,
    required this.onFps,
    required this.onErrorLog,
  });

  final int channel;
  final DvrConfig config;
  final void Function(HttpSnapshotFrame frame) onFrame;
  final void Function(int channel, String status, bool isOnline) onStatus;
  final void Function(int channel, double fps) onFps;
  final void Function(int channel, String message) onErrorLog;

  bool paused = false;
  bool focused = false;
  QualityMode qualityMode = QualityMode.auto;
  int targetFps = 10;

  bool _running = false;
  final List<DigestHttpClient> _clients = [];
  final List<CancellableDelay> _delays = [];
  Timer? _fpsTimer;
  int _framesCounted = 0;
  DateTime _lastFpsTick = DateTime.now();

  void start() {
    if (_running) return;
    _running = true;
    _framesCounted = 0;
    _lastFpsTick = DateTime.now();
    onStatus(channel, 'Connecting…', false);

    _fpsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_running) return;
      final now = DateTime.now();
      final elapsedSec = now.difference(_lastFpsTick).inMilliseconds / 1000.0;
      if (elapsedSec >= 0.9) {
        final fps = _framesCounted / elapsedSec;
        onFps(channel, double.parse(fps.toStringAsFixed(1)));
        _framesCounted = 0;
        _lastFpsTick = now;
      }
    });

    for (var workerId = 0; workerId < 2; workerId++) {
      final client = DigestHttpClient(
        username: config.username,
        password: config.password,
      );
      final delay = CancellableDelay();
      _clients.add(client);
      _delays.add(delay);
      unawaited(_runLoop(workerId, client, delay));
    }
  }

  void stop() {
    _running = false;
    _fpsTimer?.cancel();
    _fpsTimer = null;
    for (final delay in _delays) {
      delay.cancel();
    }
    _delays.clear();
    for (final client in _clients) {
      client.close();
    }
    _clients.clear();
  }

  Future<void> _runLoop(
    int workerId,
    DigestHttpClient client,
    CancellableDelay delay,
  ) async {
    if (workerId > 0) {
      await delay.wait(Duration(milliseconds: workerId * 80));
    }
    var backoffMs = 500;
    var failureLogged = false;

    while (_running) {
      if (paused) {
        await delay.wait(const Duration(milliseconds: 120));
        continue;
      }
      if (workerId > 0 && targetFps <= 5) {
        await delay.wait(const Duration(milliseconds: 160));
        continue;
      }

      final maxRes = effectiveMaxResolution(qualityMode, isFocused: focused);
      final reqStart = DateTime.now();

      try {
        final uri = Uri.parse(config.snapshotUrl(channel, maxResolution: maxRes));
        final response = await client.get(
          uri,
          timeout: const Duration(milliseconds: 2500),
        );
        if (!_running) break;

        if (response.statusCode == 200 && isValidImagePayload(response.bodyBytes)) {
          final bytes = response.bodyBytes;
          final dims = parseJpegDimensions(bytes);
          _framesCounted++;
          backoffMs = 500;
          failureLogged = false;
          onFrame(
            HttpSnapshotFrame(
              channel: channel,
              jpegBytes: bytes,
              width: dims?.$1 ?? 0,
              height: dims?.$2 ?? 0,
            ),
          );
          onStatus(channel, 'Online', true);
        } else if (response.statusCode == 200) {
          onStatus(channel, 'Invalid image', false);
          if (!failureLogged) {
            onErrorLog(
              channel,
              'HTTP snapshot returned non-image data (${response.bodyBytes.length} bytes)',
            );
            failureLogged = true;
          }
          await delay.wait(Duration(milliseconds: backoffMs));
          backoffMs = (backoffMs * 1.5).round().clamp(500, 4000);
        } else {
          onStatus(channel, 'HTTP ${response.statusCode}', false);
          if (!failureLogged) {
            onErrorLog(
              channel,
              'HTTP snapshot request failed (HTTP ${response.statusCode})',
            );
            failureLogged = true;
          }
          await delay.wait(Duration(milliseconds: backoffMs));
          backoffMs = (backoffMs * 1.5).round().clamp(500, 4000);
        }
      } catch (err) {
        if (!_running) break;
        onStatus(channel, 'Offline', false);
        if (!failureLogged) {
          onErrorLog(
            channel,
            'HTTP snapshot request failed (${err.runtimeType})',
          );
          failureLogged = true;
        }
        await delay.wait(Duration(milliseconds: backoffMs));
        backoffMs = (backoffMs * 1.5).round().clamp(500, 4000);
      }

      if (!_running) break;
      final elapsedMs = DateTime.now().difference(reqStart).inMilliseconds;
      final workerCount = targetFps <= 5 ? 1 : 2;
      final clampedFps = targetFps.clamp(1, 30);
      final targetGapMs = ((workerCount * 1000) / clampedFps).round();
      if (elapsedMs < targetGapMs) {
        await delay.wait(Duration(milliseconds: targetGapMs - elapsedMs));
      }
    }
  }

  /// Verifies that the payload begins with a valid JPEG (SOI + EOI) or PNG
  /// signature so HTML/XML error pages served with HTTP 200 never crash the UI.
  static bool isValidImagePayload(Uint8List bytes) {
    if (bytes.length < 8) return false;
    // JPEG SOI (FF D8) and EOI (FF D9)
    if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
      // Allow trailing padding bytes after EOI that some DVRs emit.
      final tailStart = bytes.length > 64 ? bytes.length - 64 : 2;
      for (var i = bytes.length - 2; i >= tailStart; i--) {
        if (bytes[i] == 0xFF && bytes[i + 1] == 0xD9) {
          return true;
        }
      }
      return false;
    }
    // PNG signature (89 50 4E 47 0D 0A 1A 0A)
    return bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A;
  }

  /// Fast header-only dimension parser for JPEG (SOF) and PNG (IHDR).
  static (int, int)? parseJpegDimensions(Uint8List bytes) {
    // PNG IHDR header (bytes 16..23)
    if (bytes.length >= 24 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      final width = (bytes[16] << 24) |
          (bytes[17] << 16) |
          (bytes[18] << 8) |
          bytes[19];
      final height = (bytes[20] << 24) |
          (bytes[21] << 16) |
          (bytes[22] << 8) |
          bytes[23];
      if (width > 0 && height > 0) return (width, height);
    }
    if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
      return null;
    }
    var offset = 2;
    while (offset + 9 < bytes.length) {
      if (bytes[offset] != 0xFF) {
        offset++;
        continue;
      }
      while (offset < bytes.length && bytes[offset] == 0xFF) {
        offset++;
      }
      if (offset >= bytes.length) break;
      final marker = bytes[offset++];
      if (marker == 0xD9 || marker == 0xDA) break;
      if (offset + 2 > bytes.length) break;
      final segLen = (bytes[offset] << 8) | bytes[offset + 1];
      if (segLen < 2 || offset + segLen > bytes.length) break;

      final isSof = (marker >= 0xC0 && marker <= 0xC3) ||
          (marker >= 0xC5 && marker <= 0xC7) ||
          (marker >= 0xC9 && marker <= 0xCB) ||
          (marker >= 0xCD && marker <= 0xCF);
      if (isSof && segLen >= 7) {
        final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
        final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
        if (width > 0 && height > 0) {
          return (width, height);
        }
      }
      offset += segLen;
    }
    return null;
  }
}
