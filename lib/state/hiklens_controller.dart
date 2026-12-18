import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:window_manager/window_manager.dart';

import '../models/dvr_config.dart';
import '../services/alert_stream_client.dart';
import '../services/hikvision_sdk_service.dart';
import '../services/http_snapshot_worker.dart';
import '../services/settings_repository.dart';
import '../services/snapshot_saver.dart';
import '../services/steam_deck_service.dart';
import '../services/video_recorder.dart';

typedef RtspScreenshotProvider = Future<Uint8List?> Function();

class HikLensController extends ChangeNotifier {
  HikLensController(
    this._repository, {
    bool? steamDeckModeOverride,
    bool enableGamepadReader = true,
  }) : steamDeckMode = steamDeckModeOverride ??
            (SteamDeckService.isSteamDeckHardware() ||
                SteamDeckService.isSteamGamingMode()) {
    _recorder = DesktopVideoRecorder(
      onUnexpectedExit: (ch, reason) {
        if (_disposed) return;
        appendLog(ch, 'error', 'Recording stopped unexpectedly: $reason');
        showToast('Recording stopped: $reason');
      },
    );
    _config = _repository.loadDvrConfig();
    _settings = _repository.loadViewerSettings(_config.channels);
    _tiles = {
      for (final ch in _config.channels) ch: CameraTileState(channel: ch),
    };
    if (_settings.visibleChannels.isNotEmpty) {
      _selectedGridChannel = _settings.visibleChannels.first;
    }

    _restartStreams();
    _restartAlertStream();
    if (enableGamepadReader) {
      _startGamepadReader();
    }
  }

  final SettingsRepository _repository;
  final bool steamDeckMode;

  late DvrConfig _config;
  late ViewerSettings _settings;
  late Map<int, CameraTileState> _tiles;
  late final DesktopVideoRecorder _recorder;

  int? _focusedChannel;
  int? _selectedGridChannel;
  bool _paused = false;
  bool _isFullscreen = false;
  bool _appInForeground = true;
  bool _disposed = false;
  bool _encodingSdkFrame = false;
  String _alertStatus = 'AlertStream Idle';
  String? _connectedGamepad;
  String? _toastMessage;
  int _logCounter = 0;
  final List<ActivityLogEntry> _logs = [];

  final Map<int, HttpSnapshotWorker> _httpWorkers = {};
  final Map<int, HikvisionSdkStreamWorker> _sdkWorkers = {};
  final Map<int, Timer> _motionTimers = {};
  final Map<int, RtspScreenshotProvider> _rtspScreenshotProviders = {};

  AlertStreamClient? _alertClient;
  LinuxGamepadReader? _gamepadReader;
  VoidCallback? onOpenRecordingsRequested;

  bool get isDesktop => Platform.isLinux || Platform.isWindows || Platform.isMacOS;
  DvrConfig get config => _config;
  ViewerSettings get settings => _settings;
  Map<int, CameraTileState> get tiles => Map.unmodifiable(_tiles);
  int? get focusedChannel => _focusedChannel;
  int? get selectedGridChannel => _selectedGridChannel;
  bool get paused => _paused;
  bool get effectivePaused => _paused || !_appInForeground;
  bool get isFullscreen => _isFullscreen;
  String get alertStatus => _alertStatus;
  String? get connectedGamepad => _connectedGamepad;
  String? get toastMessage => _toastMessage;
  List<ActivityLogEntry> get logs => List.unmodifiable(_logs);
  bool get isRecording => _recorder.isRecording;
  int? get recordingChannel => _recorder.recordingChannel;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void consumeToast() {
    if (_toastMessage != null) {
      _toastMessage = null;
      _safeNotify();
    }
  }

  void showToast(String message) {
    _toastMessage = message;
    _safeNotify();
  }

  void registerRtspScreenshotProvider(int channel, RtspScreenshotProvider? provider) {
    if (provider == null) {
      _rtspScreenshotProviders.remove(channel);
    } else {
      _rtspScreenshotProviders[channel] = provider;
    }
  }

  void updateRtspTileStatus(
    int channel, {
    required String status,
    required bool isOnline,
    int width = 0,
    int height = 0,
  }) {
    if (_disposed) return;
    final prev = _tiles[channel] ?? CameraTileState(channel: channel);
    final nextWidth = width > 0 ? width : prev.width;
    final nextHeight = height > 0 ? height : prev.height;
    if (prev.status == status &&
        prev.isOnline == isOnline &&
        prev.width == nextWidth &&
        prev.height == nextHeight) {
      return;
    }
    _tiles[channel] = prev.copyWith(
      status: status,
      isOnline: isOnline,
      width: nextWidth,
      height: nextHeight,
    );
    _safeNotify();
  }

  void onAppForegroundChanged(bool inForeground) {
    if (_disposed || _appInForeground == inForeground) return;
    _appInForeground = inForeground;
    if (inForeground) {
      _restartStreams();
      _restartAlertStream();
    } else {
      _stopAllWorkers();
      _stopAlertStream();
    }
    _safeNotify();
  }

  Future<void> updateDvrConfig(DvrConfig newConfig) async {
    if (_recorder.isRecording) {
      await _recorder.stop();
    }
    _config = newConfig;
    await _repository.saveDvrConfig(newConfig);

    final updatedVisible = _settings.visibleChannels
        .where((ch) => newConfig.channels.contains(ch))
        .toList();
    final effectiveVisible =
        updatedVisible.isEmpty ? List<int>.from(newConfig.channels) : updatedVisible;
    _settings = _settings.copyWith(visibleChannels: effectiveVisible);
    await _repository.saveViewerSettings(_settings);

    if (_focusedChannel != null && !newConfig.channels.contains(_focusedChannel)) {
      _focusedChannel = null;
    }
    if (_selectedGridChannel == null ||
        !effectiveVisible.contains(_selectedGridChannel)) {
      _selectedGridChannel = effectiveVisible.firstOrNull;
    }

    // Dispose SDK images for channels removed from config.
    for (final entry in _tiles.entries) {
      if (!newConfig.channels.contains(entry.key)) {
        entry.value.sdkImage?.dispose();
      }
    }
    _tiles = {
      for (final ch in newConfig.channels)
        ch: _tiles[ch] ?? CameraTileState(channel: ch),
    };

    appendLog(null, 'info', 'DVR configuration updated (${newConfig.ip})');
    _restartStreams();
    _restartAlertStream();
    _safeNotify();
  }

  Future<void> setEngine(VideoEngine engine) async {
    if (_settings.engine == engine) return;
    if (_recorder.isRecording) {
      await _recorder.stop();
    }
    _settings = _settings.copyWith(engine: engine);
    await _repository.saveViewerSettings(_settings);
    appendLog(null, 'info', 'Switched video engine to ${engine.label}');
    _restartStreams();
    _safeNotify();
  }

  Future<void> setQualityMode(QualityMode mode) async {
    if (_settings.qualityMode == mode) return;
    _settings = _settings.copyWith(qualityMode: mode);
    await _repository.saveViewerSettings(_settings);
    for (final worker in _httpWorkers.values) {
      worker.qualityMode = mode;
    }
    if (_settings.engine == VideoEngine.hikvisionSdk) {
      _restartStreams();
    }
    _safeNotify();
  }

  Future<void> setTargetFps(int fps) async {
    final clamped = fps.clamp(1, 30);
    if (_settings.targetFps == clamped) return;
    _settings = _settings.copyWith(targetFps: clamped);
    await _repository.saveViewerSettings(_settings);
    for (final worker in _httpWorkers.values) {
      worker.targetFps = clamped;
    }
    for (final worker in _sdkWorkers.values) {
      worker.targetFps = clamped;
    }
    _safeNotify();
  }

  Future<void> setVisibleChannels(List<int> channels) async {
    if (channels.isEmpty) return;
    _settings = _settings.copyWith(visibleChannels: channels);
    await _repository.saveViewerSettings(_settings);
    if (_selectedGridChannel == null || !channels.contains(_selectedGridChannel)) {
      _selectedGridChannel = channels.first;
    }
    _restartStreams();
    _safeNotify();
  }

  Future<void> setEventsVisible(bool visible) async {
    if (_settings.eventsVisible == visible) return;
    _settings = _settings.copyWith(eventsVisible: visible);
    await _repository.saveViewerSettings(_settings);
    _restartAlertStream();
    _safeNotify();
  }

  Future<void> setAutoSaveOnMotion(bool enabled) async {
    if (_settings.autoSaveOnMotion == enabled) return;
    _settings = _settings.copyWith(autoSaveOnMotion: enabled);
    await _repository.saveViewerSettings(_settings);
    _safeNotify();
  }

  Future<void> setArtifactDirectory(String directory) async {
    _settings = _settings.copyWith(artifactDirectory: directory.trim());
    await _repository.saveViewerSettings(_settings);
    _safeNotify();
  }

  void togglePause() {
    _paused = !_paused;
    for (final worker in _httpWorkers.values) {
      worker.paused = _paused;
    }
    for (final worker in _sdkWorkers.values) {
      worker.paused = _paused;
    }
    _safeNotify();
  }

  void focusChannel(int? channel) {
    if (_focusedChannel == channel) return;
    _focusedChannel = channel;
    if (channel != null) {
      _selectedGridChannel = channel;
    }
    if (_settings.engine == VideoEngine.httpFast ||
        _settings.engine == VideoEngine.hikvisionSdk) {
      _restartStreams();
    }
    _safeNotify();
  }

  void selectGridChannel(int channel) {
    if (!_settings.visibleChannels.contains(channel)) return;
    _selectedGridChannel = channel;
    _safeNotify();
  }

  void stepFocusedChannel(int delta) {
    final visible = _settings.visibleChannels;
    if (visible.isEmpty) return;
    final current = _focusedChannel ?? _selectedGridChannel ?? visible.first;
    final idx = visible.indexOf(current);
    final safeIdx = idx < 0 ? 0 : idx;
    final nextIdx = (safeIdx + delta) % visible.length;
    final resolvedIdx = nextIdx < 0 ? nextIdx + visible.length : nextIdx;
    final nextChannel = visible[resolvedIdx];
    if (_focusedChannel != null) {
      focusChannel(nextChannel);
    } else {
      selectGridChannel(nextChannel);
    }
  }

  void moveGridSelection(int dRow, int dCol, {required int columns}) {
    final visible = _settings.visibleChannels;
    if (visible.isEmpty || columns < 1) return;
    final current = _selectedGridChannel ?? visible.first;
    final idx = visible.indexOf(current).clamp(0, visible.length - 1);
    final row = idx ~/ columns;
    final col = idx % columns;
    final nextRow = (row + dRow).clamp(0, (visible.length - 1) ~/ columns);
    final nextCol = (col + dCol).clamp(0, columns - 1);
    final nextIdx = (nextRow * columns + nextCol).clamp(0, visible.length - 1);
    _selectedGridChannel = visible[nextIdx];
    _safeNotify();
  }

  Future<void> toggleFullscreen() async {
    if (!isDesktop) return;
    try {
      _isFullscreen = !await windowManager.isFullScreen();
      await windowManager.setFullScreen(_isFullscreen);
      _safeNotify();
    } catch (_) {}
  }

  Future<void> exitFullscreenIfActive() async {
    if (!isDesktop || !_isFullscreen) return;
    try {
      _isFullscreen = false;
      await windowManager.setFullScreen(false);
      _safeNotify();
    } catch (_) {}
  }

  Future<void> saveSnapshot({int? channel}) async {
    final target = channel ??
        _focusedChannel ??
        _selectedGridChannel ??
        _settings.visibleChannels.firstOrNull;
    if (target == null) return;
    final tile = _tiles[target];

    try {
      Uint8List? bytes;
      String ext = 'jpg';
      if (_settings.engine == VideoEngine.rtsp) {
        final provider = _rtspScreenshotProviders[target];
        if (provider != null) {
          bytes = await provider();
        }
      } else if (_settings.engine == VideoEngine.httpFast) {
        bytes = tile?.jpegBytes;
      } else if (_settings.engine == VideoEngine.hikvisionSdk && tile?.sdkImage != null) {
        bytes = await SnapshotSaver.encodeUiImageAsPng(tile!.sdkImage!);
        ext = 'png';
      }

      if (_disposed) return;
      if (bytes == null || bytes.isEmpty) {
        showToast('No frame available on Cam $target yet');
        return;
      }

      final path = await SnapshotSaver.saveImageBytes(
        channel: target,
        bytes: bytes,
        extension: ext,
        width: tile?.width ?? 0,
        height: tile?.height ?? 0,
        configuredDirectory: _settings.artifactDirectory,
      );
      if (_disposed) return;
      appendLog(target, 'info', 'Snapshot saved: $path');
      showToast('Saved Cam $target snapshot');
    } catch (err) {
      if (_disposed) return;
      appendLog(target, 'error', 'Snapshot failed: $err');
      showToast('Snapshot failed: $err');
    }
  }

  Future<void> toggleRecording({int? channel}) async {
    if (!isDesktop) {
      showToast('MP4 recording via FFmpeg is available on Desktop.');
      return;
    }
    if (_recorder.isRecording) {
      final recCh = _recorder.recordingChannel;
      final savedPath = await _recorder.stop();
      if (_disposed) return;
      if (savedPath != null) {
        appendLog(recCh, 'info', 'Recording saved: $savedPath');
        showToast('Recording saved: $savedPath');
      }
      _safeNotify();
      return;
    }

    final target = channel ??
        _focusedChannel ??
        _selectedGridChannel ??
        _settings.visibleChannels.firstOrNull;
    if (target == null) return;

    try {
      String outPath;
      if (_settings.engine == VideoEngine.httpFast) {
        outPath = await _recorder.startFramePipeRecording(
          channel: target,
          fps: _settings.targetFps,
          inputCodec: 'mjpeg',
          configuredDirectory: _settings.artifactDirectory,
        );
      } else if (_settings.engine == VideoEngine.hikvisionSdk) {
        outPath = await _recorder.startFramePipeRecording(
          channel: target,
          fps: _settings.targetFps,
          inputCodec: 'png',
          configuredDirectory: _settings.artifactDirectory,
        );
      } else {
        final stream = effectiveRtspStream(
          _settings.qualityMode,
          isFocused: _focusedChannel == target,
        );
        outPath = await _recorder.startRtspRecording(
          channel: target,
          rtspUrl: _config.rtspUrl(target, stream: stream),
          configuredDirectory: _settings.artifactDirectory,
        );
      }
      if (_disposed) return;
      appendLog(target, 'info', 'Started recording Cam $target → $outPath');
      showToast('Recording Cam $target…');
      _safeNotify();
    } catch (err) {
      if (_disposed) return;
      appendLog(target, 'error', 'Recording error: $err');
      showToast('Recording error: $err');
    }
  }

  Future<void> launchExternalHqRtsp({int? channel}) async {
    if (!isDesktop) return;
    final target = channel ??
        _focusedChannel ??
        _selectedGridChannel ??
        _config.channels.firstOrNull;
    if (target == null) return;
    try {
      await DesktopVideoRecorder.launchExternalHqRtsp(
        config: _config,
        channel: target,
      );
      showToast('Launched external ffplay for Cam $target');
    } catch (err) {
      appendLog(target, 'error', 'Failed to launch ffplay: $err');
      showToast('Failed to launch ffplay (is FFmpeg installed?)');
    }
  }

  void clearLogs() {
    _logs.clear();
    _safeNotify();
  }

  void appendLog(int? channel, String level, String message, [String? timestamp]) {
    if (_disposed) return;
    final entry = ActivityLogEntry(
      id: ++_logCounter,
      timestamp: timestamp ?? AlertStreamClient.formatCurrentTime(),
      channel: channel,
      level: level,
      message: message,
    );
    _logs.insert(0, entry);
    if (_logs.length > 200) {
      _logs.removeRange(200, _logs.length);
    }
    _safeNotify();
  }

  void handleGamepadAction(String action, {int gridColumns = 2}) {
    if (_disposed) return;
    switch (action) {
      case 'dpad_up':
        if (_focusedChannel == null) moveGridSelection(-1, 0, columns: gridColumns);
        break;
      case 'dpad_down':
        if (_focusedChannel == null) moveGridSelection(1, 0, columns: gridColumns);
        break;
      case 'dpad_left':
        if (_focusedChannel == null) {
          moveGridSelection(0, -1, columns: gridColumns);
        } else {
          stepFocusedChannel(-1);
        }
        break;
      case 'dpad_right':
        if (_focusedChannel == null) {
          moveGridSelection(0, 1, columns: gridColumns);
        } else {
          stepFocusedChannel(1);
        }
        break;
      case 'prev_camera':
        stepFocusedChannel(-1);
        break;
      case 'next_camera':
        stepFocusedChannel(1);
        break;
      case 'activate':
        if (_focusedChannel != null) {
          focusChannel(null);
        } else if (_selectedGridChannel != null) {
          focusChannel(_selectedGridChannel);
        }
        break;
      case 'back':
        if (_focusedChannel != null) {
          focusChannel(null);
        } else if (_isFullscreen) {
          unawaited(exitFullscreenIfActive());
        }
        break;
      case 'snapshot':
        unawaited(saveSnapshot());
        break;
      case 'record':
        unawaited(toggleRecording());
        break;
      case 'recordings':
        onOpenRecordingsRequested?.call();
        break;
      case 'pause':
        togglePause();
        break;
      case 'toggle_events':
        unawaited(setEventsVisible(!_settings.eventsVisible));
        break;
      case 'fullscreen':
        unawaited(toggleFullscreen());
        break;
    }
  }

  void _restartStreams() {
    _stopAllWorkers();
    if (_disposed || !_appInForeground || !_config.isConfigured) return;

    final activeChannels = _focusedChannel != null
        ? <int>[_focusedChannel!]
        : _settings.visibleChannels;

    if (_settings.engine == VideoEngine.httpFast) {
      for (final ch in activeChannels) {
        final worker = HttpSnapshotWorker(
          channel: ch,
          config: _config,
          onFrame: _handleHttpFrame,
          onStatus: _handleWorkerStatus,
          onFps: _handleWorkerFps,
          onErrorLog: (channel, msg) => appendLog(channel, 'error', msg),
        )
          ..paused = _paused
          ..focused = (_focusedChannel == ch)
          ..qualityMode = _settings.qualityMode
          ..targetFps = _settings.targetFps;
        _httpWorkers[ch] = worker;
        worker.start();
      }
    } else if (_settings.engine == VideoEngine.hikvisionSdk) {
      for (final ch in activeChannels) {
        final streamType = effectiveSdkStreamType(
          _settings.qualityMode,
          isFocused: _focusedChannel == ch,
        );
        final worker = HikvisionSdkStreamWorker(
          channel: ch,
          config: _config,
          streamType: streamType,
          onFrame: _handleSdkFrame,
          onStatus: _handleWorkerStatus,
          onFps: _handleWorkerFps,
          onLog: appendLog,
        )
          ..paused = _paused
          ..targetFps = _settings.targetFps;
        _sdkWorkers[ch] = worker;
        worker.start();
      }
    }
  }

  void _stopAllWorkers() {
    for (final worker in _httpWorkers.values) {
      worker.stop();
    }
    _httpWorkers.clear();
    for (final worker in _sdkWorkers.values) {
      unawaited(worker.stop());
    }
    _sdkWorkers.clear();
  }

  void _handleHttpFrame(HttpSnapshotFrame frame) {
    if (_disposed) return;
    final prev = _tiles[frame.channel] ?? CameraTileState(channel: frame.channel);
    _tiles[frame.channel] = prev.copyWith(
      jpegBytes: frame.jpegBytes,
      width: frame.width > 0 ? frame.width : prev.width,
      height: frame.height > 0 ? frame.height : prev.height,
      isOnline: true,
      status: 'Online',
    );
    if (_recorder.isRecording && _recorder.recordingChannel == frame.channel) {
      _recorder.addEncodedFrame(frame.jpegBytes);
    }
    _safeNotify();
  }

  void _handleSdkFrame(int channel, ui.Image image, int width, int height) {
    if (_disposed) {
      image.dispose();
      return;
    }
    final prev = _tiles[channel] ?? CameraTileState(channel: channel);
    prev.sdkImage?.dispose();
    _tiles[channel] = prev.copyWith(
      sdkImage: image,
      width: width,
      height: height,
      isOnline: true,
      status: 'Online (Hikvision SDK)',
    );
    if (_recorder.isRecording &&
        _recorder.recordingChannel == channel &&
        !_encodingSdkFrame) {
      _encodingSdkFrame = true;
      unawaited(
        SnapshotSaver.encodeUiImageAsPng(image).then((png) {
          if (png != null && _recorder.isRecording && _recorder.recordingChannel == channel) {
            _recorder.addEncodedFrame(png);
          }
        }).whenComplete(() => _encodingSdkFrame = false),
      );
    }
    _safeNotify();
  }

  void _handleWorkerStatus(int channel, String status, bool isOnline) {
    if (_disposed) return;
    final prev = _tiles[channel] ?? CameraTileState(channel: channel);
    if (prev.status == status && prev.isOnline == isOnline) return;
    _tiles[channel] = prev.copyWith(status: status, isOnline: isOnline);
    _safeNotify();
  }

  void _handleWorkerFps(int channel, double fps) {
    if (_disposed) return;
    final prev = _tiles[channel] ?? CameraTileState(channel: channel);
    if (prev.fps == fps) return;
    _tiles[channel] = prev.copyWith(fps: fps);
    _safeNotify();
  }

  void _restartAlertStream() {
    _stopAlertStream();
    if (_disposed || !_appInForeground || !_config.isConfigured || !_settings.eventsVisible) {
      _alertStatus = 'AlertStream Paused';
      _safeNotify();
      return;
    }
    _alertClient = AlertStreamClient(
      config: _config,
      onMotion: _handleMotionEvent,
      onStatus: (status) {
        if (_disposed || _alertStatus == status) return;
        _alertStatus = status;
        _safeNotify();
      },
    )..start();
  }

  void _stopAlertStream() {
    _alertClient?.stop();
    _alertClient = null;
  }

  void _handleMotionEvent(int channel, String timestamp) {
    if (_disposed) return;
    appendLog(channel, 'motion', 'Motion detected on Camera $channel', timestamp);
    final prev = _tiles[channel] ?? CameraTileState(channel: channel);
    _tiles[channel] = prev.copyWith(motionActive: true);
    _safeNotify();

    if (_settings.autoSaveOnMotion) {
      unawaited(saveSnapshot(channel: channel));
    }

    _motionTimers[channel]?.cancel();
    _motionTimers[channel] = Timer(const Duration(seconds: 5), () {
      if (_disposed) return;
      final cur = _tiles[channel];
      if (cur == null) return;
      _tiles[channel] = cur.copyWith(motionActive: false);
      _safeNotify();
    });
  }

  void _startGamepadReader() {
    if (!Platform.isLinux) return;
    _gamepadReader = LinuxGamepadReader(
      onAction: handleGamepadAction,
      onConnected: (deviceName) {
        if (_disposed) return;
        _connectedGamepad = deviceName;
        _safeNotify();
      },
    )..start();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopAllWorkers();
    _stopAlertStream();
    unawaited(_recorder.stop());
    unawaited(_gamepadReader?.stop());
    for (final timer in _motionTimers.values) {
      timer.cancel();
    }
    _motionTimers.clear();
    for (final tile in _tiles.values) {
      tile.sdkImage?.dispose();
    }
    super.dispose();
  }
}
