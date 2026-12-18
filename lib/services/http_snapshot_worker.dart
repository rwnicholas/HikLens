import 'dart:async';
import 'dart:typed_data';

import '../models/dvr_config.dart';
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
/// sessions with selectable FPS and automatic exponential backoff.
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
        final fps = (_framesCounted / elapsedSec);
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
      _clients.add(client);
      unawaited(_runLoop(workerId, client));
    }
  }

  void stop() {
    _running = false;
    _fpsTimer?.cancel();
    _fpsTimer = null;
    for (final client in _clients) {
      client.close();
    }
    _clients.clear();
  }

  Future<void> _runLoop(int workerId, DigestHttpClient client) async {
    if (workerId > 0) {
      await Future<void>.delayed(Duration(milliseconds: workerId * 80));
    }
    var backoffMs = 500;
    var failureLogged = false;

    while (_running) {
      if (paused) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        continue;
      }
      if (workerId > 0 && targetFps <= 5) {
        await Future<void>.delayed(const Duration(milliseconds: 160));
        continue;
      }

      final maxRes = effectiveMaxResolution(qualityMode, isFocused: focused);
      final uri = Uri.parse(config.snapshotUrl(channel, maxResolution: maxRes));
      final reqStart = DateTime.now();

      try {
        final response = await client.get(
          uri,
          timeout: const Duration(milliseconds: 2500),
        );
        if (!_running) break;

        if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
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
        } else {
          onStatus(channel, 'HTTP ${response.statusCode}', false);
          if (!failureLogged) {
            onErrorLog(
              channel,
              'HTTP snapshot request failed (HTTP ${response.statusCode})',
            );
            failureLogged = true;
          }
          await Future<void>.delayed(Duration(milliseconds: backoffMs));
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
        await Future<void>.delayed(Duration(milliseconds: backoffMs));
        backoffMs = (backoffMs * 1.5).round().clamp(500, 4000);
      }

      final elapsedMs = DateTime.now().difference(reqStart).inMilliseconds;
      final workerCount = targetFps <= 5 ? 1 : 2;
      final clampedFps = targetFps.clamp(1, 30);
      final targetGapMs = ((workerCount * 1000) / clampedFps).round();
      if (elapsedMs < targetGapMs) {
        await Future<void>.delayed(Duration(milliseconds: targetGapMs - elapsedMs));
      }
    }
  }

  /// Fast JPEG SOF header dimension parser (avoids full software decode just to read WxH).
  static (int, int)? parseJpegDimensions(Uint8List bytes) {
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
