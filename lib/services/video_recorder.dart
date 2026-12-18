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
  String? _workingPath;
  String? _fileName;
  int? _channel;
  bool _stopping = false;

  bool get isRecording => _player != null && !_stopping;
  int? get recordingChannel => _channel;

  Future<String> startRtspRecording({
    required int channel,
    required String rtspUrl,
  }) async {
    if (isRecording) {
      throw StateError('A recording is already in progress.');
    }

    final fileName = _buildFileName(channel);
    final workingPath = await _resolveWorkingPath(fileName);

    final player = Player(
      configuration: const PlayerConfiguration(
        bufferSize: 4 * 1024 * 1024,
        muted: true,
      ),
    );

    final platform = player.platform;
    if (platform is! NativePlayer) {
      await player.dispose();
      throw UnsupportedError(
        'libmpv native stream recording is not available on this platform.',
      );
    }

    Future<void> setProp(String k, String v) async {
      try {
        await platform.setProperty(k, v);
      } catch (_) {}
    }

    await setProp('vo', 'null');
    await setProp('ao', 'null');
    await setProp('rtsp-transport', 'tcp');
    await setProp('network-timeout', '15');
    await setProp('cache', 'no');
    await setProp('stream-record', workingPath);

    _player = player;
    _workingPath = workingPath;
    _fileName = fileName;
    _channel = channel;
    _stopping = false;

    _errorSub = player.stream.error.listen((err) {
      if (_stopping || err.isEmpty || !identical(_player, player)) return;
      final ch = _channel;
      unawaited(stop(discardOnEmpty: true));
      onUnexpectedExit?.call(ch, err);
    });

    _completedSub = player.stream.completed.listen((completed) {
      if (_stopping || !completed || !identical(_player, player)) return;
      final ch = _channel;
      unawaited(stop());
      onUnexpectedExit?.call(ch, 'RTSP stream ended');
    });

    await player.open(Media(rtspUrl), play: true);
    return Platform.isAndroid ? 'Movies/HikLens/$fileName' : workingPath;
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
    _errorSub = null;
    _completedSub = null;

    try {
      final platform = player.platform;
      if (platform is NativePlayer) {
        try {
          // Clearing stream-record flushes & finalizes the MP4 moov atom.
          await platform.setProperty('stream-record', '');
        } catch (_) {}
      }
      await player.stop();
    } finally {
      await player.dispose();
      _stopping = false;
    }

    if (workingPath == null || fileName == null) return null;
    final file = File(workingPath);
    if (!await file.exists()) return null;
    final length = await file.length();
    if (length == 0) {
      if (discardOnEmpty) {
        try {
          await file.delete();
        } catch (_) {}
      }
      return null;
    }

    if (Platform.isAndroid) {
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

  static Future<String> _resolveWorkingPath(String fileName) async {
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
