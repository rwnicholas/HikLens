import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;

import '../models/dvr_config.dart';
import '../models/hikvision_recording.dart';
import 'cancellable_delay.dart';
import 'video_recorder.dart';

class HikvisionSdkException implements Exception {
  HikvisionSdkException(this.message);
  final String message;

  @override
  String toString() => message;
}

class HikvisionSdkInstallation {
  const HikvisionSdkInstallation({
    required this.root,
    required this.libraryDirectory,
    required this.componentDirectory,
    required this.streamHelper,
  });

  final Directory root;
  final Directory libraryDirectory;
  final Directory componentDirectory;
  final File streamHelper;
}

/// Runtime discovery, local helper build/verification, DVR recording search,
/// and live/playback binary frame streaming via the optional Linux HCNetSDK.
class HikvisionSdkService {
  static const String sdkDownloadUrl =
      'https://www.hikvision.com/en/support/tools/hitools/clf4633a00e385d6ea/';
  static const String _recordingPrefix = 'HIKVISION_RECORDING ';
  static const String _diagnosticPrefix = 'HIKVISION_DIAGNOSTIC ';
  static const int _maxFrameBytes = 128 * 1024 * 1024;

  static Map<String, String> helperRuntimeEnvironment({
    required Directory libraryDirectory,
    required Directory componentDirectory,
  }) {
    final env = cleanHostLibraryEnvironment();
    env['EGL_PLATFORM'] = 'surfaceless';
    env.remove('DISPLAY');
    env.remove('WAYLAND_DISPLAY');
    final ldPaths = <String>[libraryDirectory.path, componentDirectory.path];
    final existing = (env['LD_LIBRARY_PATH'] ?? '').trim();
    if (existing.isNotEmpty) ldPaths.add(existing);
    env['LD_LIBRARY_PATH'] = ldPaths.join(':');
    return env;
  }

  static List<Directory> _candidateRoots(String configuredDir) {
    final home = Platform.environment['HOME'] ?? '';
    final trimmed = configuredDir.trim();
    if (trimmed.isNotEmpty) {
      return [Directory(trimmed.replaceFirst('~', home))];
    }
    final envDir = (Platform.environment['HIKVISION_SDK_DIR'] ?? '').trim();
    return [
      if (envDir.isNotEmpty) Directory(envDir.replaceFirst('~', home)),
      if (home.isNotEmpty)
        Directory(p.join(home, 'Downloads', 'EN-HCNetSDKV6.1.11.40_build20260922_linux64')),
      Directory('/opt/hikvision-sdk'),
      Directory('/usr/local/lib/hikvision-sdk'),
    ];
  }

  static List<File> _candidateHelpers(Directory root) {
    final home = Platform.environment['HOME'] ?? '';
    final envHelper = (Platform.environment['HIKVISION_HELPER_PATH'] ?? '').trim();
    final exeDir = p.dirname(Platform.resolvedExecutable);
    return [
      if (envHelper.isNotEmpty) File(envHelper.replaceFirst('~', home)),
      if (home.isNotEmpty)
        File(p.join(home, '.local', 'lib', 'hiklens', 'hikvision_stream_helper')),
      File(p.join(root.path, 'app', 'hikvision_stream_helper')),
      File(p.join(exeDir, 'hikvision_stream_helper')),
      File('/app/lib/hiklens/hikvision_stream_helper'),
    ];
  }

  static Directory _findHelperSourceDirectory() {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = [
      Directory(p.join(Directory.current.path, 'hikvision-sdk')),
      Directory(p.join(exeDir, 'hikvision-sdk')),
      Directory('/app/share/hiklens/hikvision-sdk'),
    ];
    for (final candidate in candidates) {
      if (File(p.join(candidate.path, 'Makefile')).existsSync() &&
          File(p.join(candidate.path, 'sdk_stream_test.cpp')).existsSync()) {
        return candidate;
      }
    }
    throw HikvisionSdkException(
      'Hikvision helper build sources are missing. Searched: '
      '${candidates.map((d) => d.path).join(', ')}',
    );
  }

  static Future<HikvisionSdkInstallation> discover({
    String configuredDirectory = '',
  }) async {
    if (!Platform.isLinux) {
      throw HikvisionSdkException(
        'The optional Hikvision HCNetSDK backend is currently supported on Linux only.',
      );
    }

    final candidates = _candidateRoots(configuredDirectory);
    Directory? root;
    for (final candidate in candidates) {
      if (candidate.existsSync()) {
        root = candidate.absolute;
        break;
      }
    }
    if (root == null) {
      throw HikvisionSdkException(
        'Hikvision Linux SDK directory was not found. Configure it in Settings or '
        'set HIKVISION_SDK_DIR. Searched: ${candidates.map((d) => d.path).join(', ')}',
      );
    }

    final libDir = Directory(p.join(root.path, 'lib'));
    final compDir = Directory(p.join(libDir.path, 'HCNetSDKCom'));
    final requiredLibs = [
      'libhcnetsdk.so',
      'libPlayCtrl.so',
      'libhpr.so',
      'libHCCore.so',
      'libAudioRender.so',
    ];
    final missing = <String>[];
    for (final libName in requiredLibs) {
      final path = p.join(libDir.path, libName);
      if (!File(path).existsSync()) {
        missing.add(path);
      }
    }
    if (!compDir.existsSync() ||
        !compDir.listSync().any((e) => e.path.endsWith('.so'))) {
      missing.add(compDir.path);
    }
    if (missing.isNotEmpty) {
      throw HikvisionSdkException(
        'The configured directory is not a complete Hikvision Linux SDK; '
        'missing: ${missing.join(', ')}',
      );
    }

    File? helper;
    for (final candidate in _candidateHelpers(root)) {
      if (candidate.existsSync() && _isExecutable(candidate)) {
        helper = candidate.absolute;
        break;
      }
    }
    if (helper == null) {
      throw HikvisionSdkException(
        'Hikvision stream helper is not built or not executable. Open Settings and click '
        '"Build / Verify Helper", or run: make -C hikvision-sdk helper SDK_ROOT="${root.path}"',
      );
    }

    _verifyElfBinary(File(p.join(libDir.path, 'libhcnetsdk.so')));
    _verifyElfBinary(File(p.join(libDir.path, 'libPlayCtrl.so')));
    _verifyElfBinary(helper);

    final checkResult = await Process.run(
      helper.path,
      const ['--check-sdk'],
      environment: helperRuntimeEnvironment(
        libraryDirectory: libDir,
        componentDirectory: compDir,
      ),
    ).timeout(const Duration(seconds: 10));
    if (checkResult.exitCode != 0) {
      final detail = _cleanOutput(
        '${checkResult.stderr}\n${checkResult.stdout}',
      );
      throw HikvisionSdkException(
        'Hikvision helper could not load SDK dependencies (exit ${checkResult.exitCode}): '
        '${detail.isEmpty ? 'no details' : detail}',
      );
    }

    return HikvisionSdkInstallation(
      root: root,
      libraryDirectory: libDir,
      componentDirectory: compDir,
      streamHelper: helper,
    );
  }

  static Future<HikvisionSdkInstallation> buildAndVerifyHelper(
    String sdkDirectory,
  ) async {
    if (!Platform.isLinux) {
      throw HikvisionSdkException(
        'Building the Hikvision helper is supported on Linux only.',
      );
    }
    final home = Platform.environment['HOME'] ?? '';
    final root = Directory(sdkDirectory.trim().replaceFirst('~', home));
    if (!root.existsSync()) {
      throw HikvisionSdkException('Hikvision SDK directory does not exist: ${root.path}');
    }
    final sourceDir = _findHelperSourceDirectory();
    try {
      final result = await Process.run(
        'make',
        ['-B', '-C', sourceDir.path, 'helper', 'SDK_ROOT=${root.path}'],
        environment: cleanHostLibraryEnvironment(),
      ).timeout(const Duration(seconds: 180));
      if (result.exitCode != 0) {
        final detail = _cleanOutput('${result.stderr}\n${result.stdout}');
        throw HikvisionSdkException(
          'Hikvision helper build failed (exit ${result.exitCode}): '
          '${detail.isEmpty ? 'no details' : detail}',
        );
      }
    } on ProcessException catch (exc) {
      throw HikvisionSdkException(
        'Could not run make to build the Hikvision helper. Install make and g++. (${exc.message})',
      );
    }
    return discover(configuredDirectory: root.path);
  }

  static Future<List<HikvisionRecording>> listRecordings({
    required DvrConfig config,
    required int channel,
    required String startTime,
    required String endTime,
  }) async {
    final installation = await discover(configuredDirectory: config.sdkDirectory);
    final env = helperRuntimeEnvironment(
      libraryDirectory: installation.libraryDirectory,
      componentDirectory: installation.componentDirectory,
    )
      ..addAll({
        'HIKVISION_HOST': config.ip,
        'HIKVISION_PORT': '${config.sdkPort}',
        'HIKVISION_USERNAME': config.username,
        'HIKVISION_PASSWORD': config.password,
        'HIKVISION_CHANNEL': '$channel',
        'HIKVISION_START_TIME': startTime.trim(),
        'HIKVISION_END_TIME': endTime.trim(),
      });

    final result = await Process.run(
      installation.streamHelper.path,
      const ['--list-recordings'],
      environment: env,
    ).timeout(const Duration(seconds: 45));

    if (result.exitCode != 0) {
      final detail = _cleanOutput('${result.stderr}\n${result.stdout}');
      throw HikvisionSdkException(
        'Could not search DVR recordings (exit ${result.exitCode}): '
        '${detail.isEmpty ? 'no details' : detail}',
      );
    }

    final recordings = <HikvisionRecording>[];
    for (final rawLine in LineSplitter.split(result.stdout.toString())) {
      final line = rawLine.trim();
      if (!line.startsWith(_recordingPrefix)) continue;
      final payload = jsonDecode(line.substring(_recordingPrefix.length));
      if (payload is Map<String, dynamic>) {
        recordings.add(
          HikvisionRecording.fromJson(payload, fallbackChannel: channel),
        );
      }
    }
    return recordings;
  }

  static bool _isExecutable(File file) {
    try {
      final stat = file.statSync();
      return (stat.mode & 0x49) != 0; // any execute bit (0111)
    } catch (_) {
      return false;
    }
  }

  static void _verifyElfBinary(File file) {
    RandomAccessFile? raf;
    try {
      raf = file.openSync();
      final header = raf.readSync(20);
      if (header.length < 20 ||
          header[0] != 0x7F ||
          header[1] != 0x45 ||
          header[2] != 0x4C ||
          header[3] != 0x46) {
        throw HikvisionSdkException(
          'SDK file is not a valid Linux ELF binary: ${file.path}',
        );
      }
    } on HikvisionSdkException {
      rethrow;
    } catch (err) {
      throw HikvisionSdkException('Cannot read SDK binary ${file.path}: $err');
    } finally {
      raf?.closeSync();
    }
  }

  static String _cleanOutput(String text) {
    return LineSplitter.split(text)
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && line != 'Cannot load libcuda.so.1')
        .join('\n');
  }
}

/// Runs `hikvision_stream_helper` in live preview or DVR recording playback mode,
/// reading raw `HIKF` BGRA/RGB32 packets from stdout and diagnostics from stderr.
class HikvisionSdkStreamWorker {
  HikvisionSdkStreamWorker({
    required this.channel,
    required this.config,
    required this.onFrame,
    required this.onStatus,
    required this.onFps,
    required this.onLog,
    this.playbackMode = false,
    this.recordingName = '',
    this.startTime = '',
    this.endTime = '',
    this.playbackPositionPercent = 0,
    this.playbackSpeedSteps = 0,
    this.streamType = 0,
    this.onPlaybackProgress,
    this.onPlaybackOsdTime,
    this.onPlaybackFinished,
  });

  final int channel;
  final DvrConfig config;
  final void Function(int channel, ui.Image image, int width, int height) onFrame;
  final void Function(int channel, String status, bool isOnline) onStatus;
  final void Function(int channel, double fps) onFps;
  final void Function(int channel, String level, String message) onLog;

  final bool playbackMode;
  final String recordingName;
  final String startTime;
  final String endTime;
  final int playbackPositionPercent;
  final int playbackSpeedSteps;
  final int streamType;
  final void Function(int percent)? onPlaybackProgress;
  final void Function(String osdTime)? onPlaybackOsdTime;
  final void Function(bool ok, String message)? onPlaybackFinished;

  bool paused = false;
  int targetFps = 10;

  bool _running = false;
  final CancellableDelay _retryDelay = CancellableDelay();
  Process? _process;
  int _framesCounted = 0;
  DateTime _lastFpsTick = DateTime.now();
  DateTime _lastEmitTime = DateTime.fromMillisecondsSinceEpoch(0);
  Map<String, dynamic> _lastDiagnostics = {};

  void start() {
    if (_running) return;
    _running = true;
    _retryDelay.reset();
    unawaited(_runLoop());
  }

  Future<void> stop() async {
    _running = false;
    _retryDelay.cancel();
    final proc = _process;
    _process = null;
    if (proc != null) {
      proc.kill(ProcessSignal.sigterm);
      try {
        await proc.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {
        proc.kill(ProcessSignal.sigkill);
      }
    }
  }

  Future<void> _runLoop() async {
    onStatus(channel, 'Checking Hikvision SDK…', false);
    HikvisionSdkInstallation installation;
    try {
      installation = await HikvisionSdkService.discover(
        configuredDirectory: config.sdkDirectory,
      );
    } on HikvisionSdkException catch (exc) {
      onStatus(channel, 'Hikvision SDK unavailable', false);
      onLog(channel, 'error', exc.message);
      onPlaybackFinished?.call(false, exc.message);
      return;
    }

    while (_running) {
      onStatus(
        channel,
        playbackMode
            ? 'Starting recording playback…'
            : 'Starting Hikvision ${streamType == 0 ? 'main' : 'sub'}-stream…',
        false,
      );

      final exitCode = await _runSingleSession(installation);
      if (!_running) {
        if (playbackMode) {
          onPlaybackFinished?.call(true, 'Playback stopped.');
        }
        return;
      }

      if (playbackMode) {
        final error = (_lastDiagnostics['decoder_error'] ?? '').toString();
        if (exitCode == 0 && error.isEmpty) {
          onPlaybackProgress?.call(100);
          onStatus(channel, 'Playback finished', false);
          onPlaybackFinished?.call(true, 'Playback finished.');
        } else {
          final msg = error.isNotEmpty
              ? error
              : 'Hikvision playback helper exited ($exitCode).';
          onStatus(channel, 'Playback error', false);
          onLog(channel, 'error', msg);
          onPlaybackFinished?.call(false, msg);
        }
        return;
      }

      final error = (_lastDiagnostics['decoder_error'] ?? '').toString();
      if (error.isNotEmpty) {
        onStatus(channel, 'Hikvision decode error', false);
        onLog(channel, 'error', 'Hikvision decoder: $error');
      } else if (exitCode != 0) {
        onStatus(channel, 'Hikvision exited ($exitCode)', false);
      }
      await _retryDelay.wait(const Duration(seconds: 5));
    }
  }

  Future<int> _runSingleSession(HikvisionSdkInstallation installation) async {
    final env = HikvisionSdkService.helperRuntimeEnvironment(
      libraryDirectory: installation.libraryDirectory,
      componentDirectory: installation.componentDirectory,
    )
      ..addAll({
        'HIKVISION_HOST': config.ip,
        'HIKVISION_PORT': '${config.sdkPort}',
        'HIKVISION_USERNAME': config.username,
        'HIKVISION_PASSWORD': config.password,
        'HIKVISION_STREAM_VERIFICATION_CODE': config.streamVerificationCode,
        'HIKVISION_CHANNEL': '$channel',
        'HIKVISION_STREAM_TYPE': '$streamType',
        'HIKVISION_RUN_SECONDS': '0',
        'HIKVISION_PLAYM4_KEY_LENGTH': '128',
        'HIKVISION_TARGET_FPS': '30',
        'HIKVISION_FRAME_FD': '1', // stdout binary frame stream
        if (playbackMode) ...{
          'HIKVISION_PLAYBACK': '1',
          'HIKVISION_PLAYBACK_FILE': recordingName,
          'HIKVISION_START_TIME': startTime,
          'HIKVISION_END_TIME': endTime,
          'HIKVISION_PLAYBACK_POS': '$playbackPositionPercent',
          'HIKVISION_PLAYBACK_SPEED_STEPS': '$playbackSpeedSteps',
        },
      });

    final proc = await Process.start(
      installation.streamHelper.path,
      playbackMode ? const ['--playback'] : const [],
      environment: env,
    );
    _process = proc;

    final stderrSub = proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleDiagnosticLine);

    final buffer = BytesBuilder(copy: false);
    var pending = Uint8List(0);

    try {
      await for (final chunk in proc.stdout) {
        if (!_running) break;
        if (pending.isNotEmpty) {
          buffer.add(pending);
          pending = Uint8List(0);
        }
        buffer.add(chunk);
        var data = buffer.takeBytes();
        var offset = 0;

        while (data.length - offset >= 16) {
          // Verify magic "HIKF"
          if (data[offset] != 0x48 ||
              data[offset + 1] != 0x49 ||
              data[offset + 2] != 0x4B ||
              data[offset + 3] != 0x46) {
            onLog(channel, 'error', 'Invalid HIKF frame header from SDK helper.');
            proc.kill(ProcessSignal.sigterm);
            break;
          }
          final bd = ByteData.sublistView(data, offset, offset + 16);
          final width = bd.getUint32(4, Endian.little);
          final height = bd.getUint32(8, Endian.little);
          final byteCount = bd.getUint32(12, Endian.little);
          final expected = width * height * 4;
          if (width < 1 ||
              height < 1 ||
              byteCount != expected ||
              byteCount > HikvisionSdkService._maxFrameBytes) {
            onLog(channel, 'error', 'Invalid SDK frame dimensions ($width x $height).');
            proc.kill(ProcessSignal.sigterm);
            break;
          }
          if (data.length - offset < 16 + byteCount) {
            break;
          }
          final pixels = Uint8List.fromList(
            data.sublist(offset + 16, offset + 16 + byteCount),
          );
          offset += 16 + byteCount;
          await _emitRgb32Frame(pixels, width, height);
        }

        if (offset < data.length) {
          pending = Uint8List.fromList(data.sublist(offset));
        }
      }
    } finally {
      await stderrSub.cancel();
      if (_process == proc) {
        _process = null;
      }
    }
    return proc.exitCode;
  }

  Future<void> _emitRgb32Frame(Uint8List bgraPixels, int width, int height) async {
    final now = DateTime.now();
    final minGapMs = (1000 / targetFps.clamp(1, 30)).round();
    if (paused || now.difference(_lastEmitTime).inMilliseconds < minGapMs) {
      return;
    }
    _lastEmitTime = now;

    // PlayCtrl RGB32 is little-endian BGRA8888 (alpha may be 0x00 -> force 0xFF).
    for (var i = 3; i < bgraPixels.length; i += 4) {
      bgraPixels[i] = 0xFF;
    }

    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      bgraPixels,
      width,
      height,
      ui.PixelFormat.bgra8888,
      completer.complete,
    );
    final image = await completer.future;
    if (!_running) {
      image.dispose();
      return;
    }

    _framesCounted++;
    onFrame(channel, image, width, height);
    onStatus(
      channel,
      playbackMode ? 'Playing (Hikvision SDK)' : 'Online (Hikvision SDK)',
      true,
    );
    final elapsedSec = now.difference(_lastFpsTick).inMilliseconds / 1000.0;
    if (elapsedSec >= 1.0) {
      onFps(channel, double.parse((_framesCounted / elapsedSec).toStringAsFixed(1)));
      _framesCounted = 0;
      _lastFpsTick = now;
    }
  }

  void _handleDiagnosticLine(String rawLine) {
    final line = rawLine.trim();
    if (!line.startsWith(HikvisionSdkService._diagnosticPrefix)) return;
    try {
      final decoded = jsonDecode(
        line.substring(HikvisionSdkService._diagnosticPrefix.length),
      );
      if (decoded is! Map<String, dynamic>) return;
      _lastDiagnostics = decoded;
      final osd = (decoded['playback_osd_time'] ?? '').toString().trim();
      if (osd.isNotEmpty) {
        onPlaybackOsdTime?.call(osd);
      }
      final progress = decoded['playback_progress'];
      if (progress is int && progress >= 0 && progress <= 100) {
        onPlaybackProgress?.call(progress);
      }
    } catch (_) {}
  }
}
