import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'snapshot_saver.dart';

/// Cross-platform MP4 live RTSP recorder powered by `media_kit` (`libmpv`
/// `stream-record`). Works identically on Windows, Linux, Android, and iOS
/// with zero external `ffmpeg` installation required.
class MediaKitVideoRecorder {
  MediaKitVideoRecorder({this.onUnexpectedExit});

  final void Function(int? channel, String reason)? onUnexpectedExit;

  Player? _player;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<PlayerLog>? _logSub;
  String? _workingPath;
  String? _fileName;
  int? _channel;
  bool _starting = false;
  bool _stopping = false;
  bool _usedOverrideDir = false;
  String? _lastDiagnostic;

  bool get isRecording => (_starting || _player != null) && !_stopping;
  int? get recordingChannel => _channel;
  String? get lastDiagnostic => _lastDiagnostic;

  Future<String> startRtspRecording({
    required int channel,
    required String rtspUrl,
    String? overrideOutputDirectory,
  }) async {
    if (isRecording) {
      throw StateError('A recording is already in progress.');
    }

    _starting = true;
    _channel = channel;
    _usedOverrideDir =
        overrideOutputDirectory != null && overrideOutputDirectory.isNotEmpty;
    _lastDiagnostic = null;

    Player? player;
    try {
      final fileName = _buildFileName(channel);
      final workingPath = await _resolveWorkingPath(
        fileName,
        overrideOutputDirectory: overrideOutputDirectory,
      );

      player = Player(
        configuration: const PlayerConfiguration(
          bufferSize: 4 * 1024 * 1024,
          muted: true,
          logLevel: MPVLogLevel.warn,
        ),
      );

      final platform = player.platform;
      if (platform is! NativePlayer) {
        await player.dispose();
        player = null;
        throw UnsupportedError(
          'libmpv native stream recording is not available on this platform.',
        );
      }

      Future<void> setProp(String k, String v) async {
        try {
          await platform.setProperty(k, v);
        } catch (_) {}
      }

      // CRITICAL:
      // 1. media_kit defaults headless Players (no VideoController) to `vid=no`,
      //    which discards all video packets before `stream-record` sees them.
      //    Explicitly set `vid=auto` so video packets are demuxed & recorded.
      // 2. Hikvision DVRs stream G.711 PCM (alaw/ulaw) audio, which causes
      //    libavformat's MP4 muxer to abort silently with a 0-byte file.
      //    Explicitly disable audio (`aid=no`) & subtitles (`sid=no`) so H.264/
      //    H.265 video muxes cleanly into standard `.mp4`.
      await setProp('vid', 'auto');
      await setProp('aid', 'no');
      await setProp('sid', 'no');
      await setProp('vo', 'null');
      await setProp('ao', 'null');
      await setProp('rtsp-transport', 'tcp');
      if (rtspUrl.toLowerCase().startsWith('rtsp://')) {
        await setProp('demuxer-lavf-o', 'rtsp_transport=tcp');
      }
      await setProp('demuxer-lavf-analyzeduration', '1');
      await setProp('demuxer-lavf-probesize', '65536');
      await setProp('network-timeout', '15');
      await setProp('cache', 'no');
      await setProp('stream-record', workingPath);

      final activePlayer = player;
      _player = activePlayer;
      _workingPath = workingPath;
      _fileName = fileName;
      _stopping = false;

      _logSub = activePlayer.stream.log.listen((entry) {
        if (_stopping || !identical(_player, activePlayer)) return;
        final text = entry.text.trim();
        if (text.isEmpty) return;
        if (entry.level == 'error' ||
            entry.level == 'fatal' ||
            (entry.prefix == 'recorder' && !text.contains('experimental feature'))) {
          _lastDiagnostic = '${entry.prefix}: $text';
        }
      });

      _errorSub = activePlayer.stream.error.listen((err) {
        if (_stopping || err.isEmpty || !identical(_player, activePlayer)) return;
        _lastDiagnostic = err;
        final ch = _channel;
        unawaited(stop(discardOnEmpty: true));
        onUnexpectedExit?.call(ch, err);
      });

      _completedSub = activePlayer.stream.completed.listen((completed) {
        if (_stopping || !completed || !identical(_player, activePlayer)) return;
        final ch = _channel;
        unawaited(stop());
        onUnexpectedExit?.call(ch, 'RTSP stream ended');
      });

      await activePlayer.open(Media(rtspUrl), play: true);
      _starting = false;
      return (Platform.isAndroid && !_usedOverrideDir)
          ? 'Movies/HikLens/$fileName'
          : workingPath;
    } catch (_) {
      _starting = false;
      if (_player != null) {
        await stop(discardOnEmpty: true);
      } else {
        _channel = null;
        await player?.dispose();
      }
      rethrow;
    }
  }

  Future<String?> stop({bool discardOnEmpty = false}) async {
    final player = _player;
    final workingPath = _workingPath;
    final fileName = _fileName;
    if (player == null) return null;

    _stopping = true;
    _player = null;
    _workingPath = null;
    _fileName = null;
    _channel = null;

    await _errorSub?.cancel();
    await _completedSub?.cancel();
    await _logSub?.cancel();
    _errorSub = null;
    _completedSub = null;
    _logSub = null;

    try {
      final platform = player.platform;
      if (platform is NativePlayer) {
        try {
          // Clearing stream-record flushes & finalizes the MP4 moov atom.
          await platform.setProperty('stream-record', '');
        } catch (_) {}
      }
      await player.stop();
      // Give libmpv a brief moment to finish closing & flushing the output file.
      await Future<void>.delayed(const Duration(milliseconds: 150));
    } finally {
      await player.dispose();
      _stopping = false;
    }

    if (workingPath == null || fileName == null) return null;
    final file = File(workingPath);
    if (!await file.exists()) return null;
    final length = await file.length();
    // An empty MP4 header written by libmpv with zero video frames is ~347 bytes.
    if (length < 1024) {
      try {
        await file.delete();
      } catch (_) {}
      return null;
    }

    if (Platform.isAndroid && !_usedOverrideDir) {
      try {
        final saved = await SnapshotSaver.saveVideoFile(
          fileName: fileName,
          sourcePath: workingPath,
        );
        try {
          await file.delete();
        } catch (_) {}
        return saved;
      } catch (_) {
        return workingPath;
      }
    }

    return workingPath;
  }

  static String _buildFileName(int channel) {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final ts =
        '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
    return 'cam${channel}_$ts.mp4';
  }

  static Future<String> _resolveWorkingPath(
    String fileName, {
    String? overrideOutputDirectory,
  }) async {
    if (overrideOutputDirectory != null && overrideOutputDirectory.isNotEmpty) {
      final dir = Directory(overrideOutputDirectory);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return p.join(dir.path, fileName);
    }
    if (Platform.isAndroid) {
      final tmp = await getTemporaryDirectory();
      return p.join(tmp.path, fileName);
    }
    final dirPath = await SnapshotSaver.resolveVideosDirectory();
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return p.join(dir.path, fileName);
  }
}

/// Removes AppImage / bundled LD_LIBRARY_PATH entries when spawning host
/// binaries on Linux (used by the optional Linux Hikvision SDK helper).
Map<String, String> cleanHostLibraryEnvironment([Map<String, String>? base]) {
  final env = Map<String, String>.from(base ?? Platform.environment);
  if (!Platform.isLinux) return env;

  if (env.containsKey('LD_LIBRARY_PATH_ORIG')) {
    final orig = env['LD_LIBRARY_PATH_ORIG']?.trim() ?? '';
    if (orig.isNotEmpty) {
      env['LD_LIBRARY_PATH'] = orig;
    } else {
      env.remove('LD_LIBRARY_PATH');
    }
    return env;
  }

  final existing = env['LD_LIBRARY_PATH']?.trim() ?? '';
  if (existing.isNotEmpty) {
    final filtered = existing
        .split(':')
        .where(
          (entry) =>
              entry.isNotEmpty &&
              !entry.contains('/_internal') &&
              !entry.contains('/app/extra/hiklens') &&
              !entry.contains('/usr/lib/hiklens'),
        )
        .toList();
    if (filtered.isNotEmpty) {
      env['LD_LIBRARY_PATH'] = filtered.join(':');
    } else {
      env.remove('LD_LIBRARY_PATH');
    }
  }
  return env;
}
