import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../models/dvr_config.dart';
import 'snapshot_saver.dart';

/// Desktop FFmpeg MP4 recorder & external HQ ffplay launcher.
class DesktopVideoRecorder {
  DesktopVideoRecorder({this.onUnexpectedExit});

  final void Function(int? channel, String reason)? onUnexpectedExit;

  Process? _process;
  String? _outputPath;
  int? _channel;
  int _framesWritten = 0;
  bool _stopping = false;
  final List<String> _stderrTail = [];

  bool get isRecording => _process != null && !_stopping;
  int? get recordingChannel => _channel;
  String? get outputPath => _outputPath;
  int get framesWritten => _framesWritten;

  /// Starts recording an RTSP stream directly via FFmpeg (`-c:v copy`).
  Future<String> startRtspRecording({
    required int channel,
    required String rtspUrl,
    String configuredDirectory = '',
  }) async {
    if (isRecording) {
      throw StateError('A recording is already in progress.');
    }
    final outPath = await _buildOutputPath(channel, configuredDirectory);
    final args = <String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-rtsp_transport',
      'tcp',
      '-i',
      rtspUrl,
      '-an',
      '-c:v',
      'copy',
      '-movflags',
      '+faststart',
      outPath,
    ];
    await _spawnProcess(channel: channel, outPath: outPath, args: args);
    return outPath;
  }

  /// Starts recording image frames piped from HTTP Snapshot (`mjpeg`) or
  /// Hikvision SDK (`png`) mode into H.264 MP4.
  Future<String> startFramePipeRecording({
    required int channel,
    required int fps,
    String inputCodec = 'mjpeg',
    String configuredDirectory = '',
  }) async {
    if (isRecording) {
      throw StateError('A recording is already in progress.');
    }
    final outPath = await _buildOutputPath(channel, configuredDirectory);
    final safeFps = fps.clamp(1, 30);
    final args = <String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-f',
      'image2pipe',
      '-vcodec',
      inputCodec,
      '-framerate',
      '$safeFps',
      '-i',
      '-',
      '-an',
      '-c:v',
      'libx264',
      '-preset',
      'veryfast',
      '-crf',
      '23',
      '-pix_fmt',
      'yuv420p',
      '-movflags',
      '+faststart',
      outPath,
    ];
    await _spawnProcess(channel: channel, outPath: outPath, args: args);
    return outPath;
  }

  Future<void> _spawnProcess({
    required int channel,
    required String outPath,
    required List<String> args,
  }) async {
    Process proc;
    try {
      proc = await Process.start(
        'ffmpeg',
        args,
        environment: cleanHostLibraryEnvironment(),
      );
    } on ProcessException catch (exc) {
      throw Exception(
        'FFmpeg was not found or could not start. Install FFmpeg to record MP4 videos. (${exc.message})',
      );
    }

    _process = proc;
    _outputPath = outPath;
    _channel = channel;
    _framesWritten = 0;
    _stopping = false;
    _stderrTail.clear();

    proc.stdout.drain<void>();
    proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) return;
      _stderrTail.add(trimmed);
      if (_stderrTail.length > 8) {
        _stderrTail.removeAt(0);
      }
    });

    unawaited(
      proc.exitCode.then((code) {
        if (!identical(_process, proc)) return;
        final wasStopping = _stopping;
        final ch = _channel;
        _process = null;
        _outputPath = null;
        _channel = null;
        _stopping = false;
        if (!wasStopping) {
          final detail = _stderrTail.isNotEmpty
              ? _stderrTail.last
              : 'FFmpeg exited with code $code';
          onUnexpectedExit?.call(ch, detail);
        }
      }),
    );
  }

  void addEncodedFrame(Uint8List frameBytes) {
    final proc = _process;
    if (proc == null || _stopping) return;
    try {
      proc.stdin.add(frameBytes);
      _framesWritten++;
    } catch (_) {
      // Pipe may already be closing.
    }
  }

  Future<String?> stop() async {
    final proc = _process;
    final path = _outputPath;
    if (proc == null) return null;
    _stopping = true;
    try {
      try {
        proc.stdin.write('q');
        await proc.stdin.flush();
      } catch (_) {}
      try {
        await proc.stdin.close();
      } catch (_) {}

      await proc.exitCode.timeout(
        const Duration(seconds: 4),
        onTimeout: () {
          proc.kill(ProcessSignal.sigterm);
          return proc.exitCode.timeout(
            const Duration(seconds: 2),
            onTimeout: () {
              proc.kill(ProcessSignal.sigkill);
              return -1;
            },
          );
        },
      );
    } finally {
      if (identical(_process, proc)) {
        _process = null;
        _outputPath = null;
        _channel = null;
        _stopping = false;
      }
    }
    return path;
  }

  Future<String> _buildOutputPath(int channel, String configuredDirectory) async {
    final dirPath = await SnapshotSaver.resolveArtifactDirectory(configuredDirectory);
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final ts =
        '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
    return p.join(dir.path, 'cam${channel}_$ts.mp4');
  }

  /// Launches external `ffplay` with low-latency flags and OS-appropriate hwaccel.
  static Future<void> launchExternalHqRtsp({
    required DvrConfig config,
    required int channel,
  }) async {
    final rtspUrl = config.rtspUrl(channel, stream: 1);
    final args = <String>[
      '-rtsp_transport',
      'tcp',
      '-fflags',
      'nobuffer',
      '-flags',
      'low_delay',
      '-framedrop',
      if (Platform.isLinux) ...['-hwaccel', 'vaapi'],
      if (Platform.isWindows) ...['-hwaccel', 'd3d11va'],
      '-window_title',
      'Camera $channel - HikLens HQ RTSP Stream',
      rtspUrl,
    ];
    await Process.start(
      'ffplay',
      args,
      mode: ProcessStartMode.detached,
      environment: cleanHostLibraryEnvironment(),
    );
  }
}

/// Removes AppImage / bundled LD_LIBRARY_PATH entries when spawning host binaries
/// such as `ffmpeg`, `ffplay`, or `make`/`g++`.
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
