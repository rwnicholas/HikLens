import 'dart:io' show Platform;

import 'package:shared_preferences/shared_preferences.dart';

import '../models/dvr_config.dart';

class SettingsRepository {
  SettingsRepository(this._prefs);

  final SharedPreferences _prefs;

  static const _keyIp = 'dvr/ip';
  static const _keyHttpPort = 'dvr/http_port';
  static const _keyRtspPort = 'dvr/rtsp_port';
  static const _keySdkPort = 'dvr/sdk_port';
  static const _keyUsername = 'dvr/username';
  static const _keyPassword = 'dvr/password';
  static const _keyVerificationCode = 'dvr/stream_verification_code';
  static const _keySdkDirectory = 'dvr/sdk_directory';
  static const _keyChannels = 'dvr/channels';

  static const _keyEngine = 'viewer/backend';
  static const _keyQuality = 'viewer/quality';
  static const _keyFps = 'viewer/fps';
  static const _keyVisibleChannels = 'viewer/visible_channels';
  static const _keyEventsVisible = 'viewer/events_visible';
  static const _keyAutoSaveMotion = 'viewer/auto_save_motion';

  DvrConfig loadDvrConfig() {
    final env = Platform.environment;
    final defaultIp = env['DVR_IP']?.trim().isNotEmpty == true
        ? env['DVR_IP']!.trim()
        : DvrConfig.defaultPlaceholderIp;
    final defaultHttpPort = int.tryParse((env['DVR_HTTP_PORT'] ?? '').trim());
    final defaultRtspPort = int.tryParse((env['DVR_RTSP_PORT'] ?? '').trim());
    final defaultSdkPort = int.tryParse((env['DVR_SDK_PORT'] ?? '').trim());
    final defaultUser = env['DVR_USERNAME']?.trim() ?? '';
    final defaultPass = env['DVR_PASSWORD'] ?? '';
    final defaultCode = env['HIKVISION_STREAM_VERIFICATION_CODE'] ?? '';
    final defaultSdkDir = env['HIKVISION_SDK_DIR']?.trim() ?? '';

    final savedChannels = _prefs.getString(_keyChannels);
    final channels = (savedChannels != null ? DvrConfig.parseChannels(savedChannels) : null) ??
        const [1, 2, 3, 4];

    int clampPort(int? value, int fallback) {
      if (value == null || value < 1 || value > 65535) return fallback;
      return value;
    }

    return DvrConfig(
      ip: (_prefs.getString(_keyIp) ?? defaultIp).trim(),
      httpPort: clampPort(_prefs.getInt(_keyHttpPort) ?? defaultHttpPort, 80),
      rtspPort: clampPort(_prefs.getInt(_keyRtspPort) ?? defaultRtspPort, 554),
      sdkPort: clampPort(_prefs.getInt(_keySdkPort) ?? defaultSdkPort, 8000),
      username: (_prefs.getString(_keyUsername) ?? defaultUser).trim(),
      password: _prefs.getString(_keyPassword) ?? defaultPass,
      streamVerificationCode: _prefs.getString(_keyVerificationCode) ?? defaultCode,
      sdkDirectory: (_prefs.getString(_keySdkDirectory) ?? defaultSdkDir).trim(),
      channels: channels,
    );
  }

  Future<void> saveDvrConfig(DvrConfig config) async {
    await _prefs.setString(_keyIp, config.ip.trim());
    await _prefs.setInt(_keyHttpPort, config.httpPort);
    await _prefs.setInt(_keyRtspPort, config.rtspPort);
    await _prefs.setInt(_keySdkPort, config.sdkPort);
    await _prefs.setString(_keyUsername, config.username.trim());
    await _prefs.setString(_keyPassword, config.password);
    await _prefs.setString(_keyVerificationCode, config.streamVerificationCode);
    await _prefs.setString(_keySdkDirectory, config.sdkDirectory.trim());
    await _prefs.setString(_keyChannels, config.channels.join(','));
  }

  ViewerSettings loadViewerSettings(List<int> configuredChannels) {
    final envEngine = (Platform.environment['HIKLENS_ENGINE'] ?? '').trim();
    final defaultEngine = VideoEngine.fromStorageKey(
      envEngine.isEmpty ? null : envEngine,
      fallback: VideoEngine.rtsp,
    );
    var engine = VideoEngine.fromStorageKey(
      _prefs.getString(_keyEngine),
      fallback: defaultEngine,
    );
    if (!VideoEngine.availableForCurrentPlatform().contains(engine)) {
      engine = defaultEngine;
    }

    final quality = QualityMode.fromStorageKey(_prefs.getString(_keyQuality));
    final savedFps = _prefs.getInt(_keyFps) ?? 10;
    final fps = const [5, 10, 15, 30].contains(savedFps) ? savedFps : 10;

    final rawVisible = _prefs.getString(_keyVisibleChannels);
    final parsedVisible =
        rawVisible != null ? DvrConfig.parseChannels(rawVisible) : null;
    final filteredVisible = parsedVisible
            ?.where((ch) => configuredChannels.contains(ch))
            .toList() ??
        <int>[];
    final visibleChannels =
        filteredVisible.isEmpty ? List<int>.from(configuredChannels) : filteredVisible;

    return ViewerSettings(
      engine: engine,
      qualityMode: quality,
      targetFps: fps,
      visibleChannels: visibleChannels,
      eventsVisible: _prefs.getBool(_keyEventsVisible) ?? true,
      autoSaveOnMotion: _prefs.getBool(_keyAutoSaveMotion) ?? false,
    );
  }

  Future<void> saveViewerSettings(ViewerSettings settings) async {
    await _prefs.setString(_keyEngine, settings.engine.storageKey);
    await _prefs.setString(_keyQuality, settings.qualityMode.storageKey);
    await _prefs.setInt(_keyFps, settings.targetFps);
    await _prefs.setString(_keyVisibleChannels, settings.visibleChannels.join(','));
    await _prefs.setBool(_keyEventsVisible, settings.eventsVisible);
    await _prefs.setBool(_keyAutoSaveMotion, settings.autoSaveOnMotion);
  }
}
