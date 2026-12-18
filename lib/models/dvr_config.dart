import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

enum VideoEngine {
  rtsp('RTSP', 'RTSP (Hardware Decode)', 'RTSP'),
  httpFast('HTTP', 'HTTP Snapshot (Fast)', 'HTTP'),
  hikvisionSdk('HIKVISION', 'Hikvision SDK (Encrypted)', 'SDK');

  const VideoEngine(this.storageKey, this.label, this.shortLabel);

  final String storageKey;
  final String label;
  final String shortLabel;

  static VideoEngine fromStorageKey(String? raw, {required VideoEngine fallback}) {
    for (final value in VideoEngine.values) {
      if (value.storageKey == raw || value.name == raw) {
        return value;
      }
    }
    return fallback;
  }

  static List<VideoEngine> availableForCurrentPlatform() {
    if (Platform.isLinux) {
      return VideoEngine.values;
    }
    return const [VideoEngine.rtsp, VideoEngine.httpFast];
  }
}

enum QualityMode {
  auto('auto', 'Auto (1080p Focus / 480p Grid)', 'Auto'),
  max('max', 'Max (1080p Full HD Always)', '1080p'),
  standard('standard', 'Standard (480p Fast)', '480p');

  const QualityMode(this.storageKey, this.label, this.shortLabel);

  final String storageKey;
  final String label;
  final String shortLabel;

  static QualityMode fromStorageKey(String? raw) {
    for (final value in QualityMode.values) {
      if (value.storageKey == raw || value.name == raw) {
        return value;
      }
    }
    return QualityMode.auto;
  }
}

class DvrConfig {
  const DvrConfig({
    this.ip = defaultPlaceholderIp,
    this.httpPort = 80,
    this.rtspPort = 554,
    this.sdkPort = 8000,
    this.username = '',
    this.password = '',
    this.streamVerificationCode = '',
    this.sdkDirectory = '',
    this.channels = const [1, 2, 3, 4],
  });

  static const String defaultPlaceholderIp = '192.0.2.1';

  final String ip;
  final int httpPort;
  final int rtspPort;
  final int sdkPort;
  final String username;
  final String password;
  final String streamVerificationCode;
  final String sdkDirectory;
  final List<int> channels;

  bool get isConfigured => ip.trim().isNotEmpty && ip.trim() != defaultPlaceholderIp;

  /// Formats the host safely for URI embedding (brackets bare IPv6 literals).
  String get formattedHost {
    final trimmed = ip.trim();
    if (trimmed.contains(':') &&
        !trimmed.startsWith('[') &&
        !trimmed.endsWith(']')) {
      return '[$trimmed]';
    }
    return trimmed;
  }

  String snapshotUrl(int channel, {required bool maxResolution}) {
    final base =
        'http://$formattedHost:$httpPort/ISAPI/Streaming/channels/${channel}01/picture';
    if (maxResolution) {
      return '$base?videoResolutionWidth=1920&videoResolutionHeight=1080';
    }
    return base;
  }

  String rtspUrl(int channel, {int stream = 1}) {
    final creds = (username.isNotEmpty || password.isNotEmpty)
        ? '${Uri.encodeComponent(username)}:${Uri.encodeComponent(password)}@'
        : '';
    return 'rtsp://$creds$formattedHost:$rtspPort/Streaming/Channels/${channel}0$stream';
  }

  String alertUrl() =>
      'http://$formattedHost:$httpPort/ISAPI/Event/notification/alertStream';

  DvrConfig copyWith({
    String? ip,
    int? httpPort,
    int? rtspPort,
    int? sdkPort,
    String? username,
    String? password,
    String? streamVerificationCode,
    String? sdkDirectory,
    List<int>? channels,
  }) {
    return DvrConfig(
      ip: ip ?? this.ip,
      httpPort: httpPort ?? this.httpPort,
      rtspPort: rtspPort ?? this.rtspPort,
      sdkPort: sdkPort ?? this.sdkPort,
      username: username ?? this.username,
      password: password ?? this.password,
      streamVerificationCode: streamVerificationCode ?? this.streamVerificationCode,
      sdkDirectory: sdkDirectory ?? this.sdkDirectory,
      channels: channels ?? this.channels,
    );
  }

  static List<int>? parseChannels(String raw) {
    final tokens = raw
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return null;
    final parsed = <int>[];
    for (final token in tokens) {
      final value = int.tryParse(token);
      if (value == null || value < 1) return null;
      parsed.add(value);
    }
    if (parsed.toSet().length != parsed.length) return null;
    return parsed;
  }
}

class ViewerSettings {
  const ViewerSettings({
    this.engine = VideoEngine.rtsp,
    this.qualityMode = QualityMode.auto,
    this.targetFps = 10,
    this.visibleChannels = const [1, 2, 3, 4],
    this.eventsVisible = true,
    this.autoSaveOnMotion = false,
    this.artifactDirectory = '',
  });

  final VideoEngine engine;
  final QualityMode qualityMode;
  final int targetFps;
  final List<int> visibleChannels;
  final bool eventsVisible;
  final bool autoSaveOnMotion;
  final String artifactDirectory;

  ViewerSettings copyWith({
    VideoEngine? engine,
    QualityMode? qualityMode,
    int? targetFps,
    List<int>? visibleChannels,
    bool? eventsVisible,
    bool? autoSaveOnMotion,
    String? artifactDirectory,
  }) {
    return ViewerSettings(
      engine: engine ?? this.engine,
      qualityMode: qualityMode ?? this.qualityMode,
      targetFps: targetFps ?? this.targetFps,
      visibleChannels: visibleChannels ?? this.visibleChannels,
      eventsVisible: eventsVisible ?? this.eventsVisible,
      autoSaveOnMotion: autoSaveOnMotion ?? this.autoSaveOnMotion,
      artifactDirectory: artifactDirectory ?? this.artifactDirectory,
    );
  }
}

class ActivityLogEntry {
  const ActivityLogEntry({
    required this.id,
    required this.timestamp,
    required this.channel,
    required this.level,
    required this.message,
  });

  final int id;
  final String timestamp;
  final int? channel;
  final String level; // 'motion', 'error', 'warn', 'info'
  final String message;
}

class CameraTileState {
  const CameraTileState({
    required this.channel,
    this.jpegBytes,
    this.sdkImage,
    this.width = 0,
    this.height = 0,
    this.status = 'Idle',
    this.isOnline = false,
    this.fps = 0.0,
    this.motionActive = false,
  });

  final int channel;
  final Uint8List? jpegBytes;
  final ui.Image? sdkImage;
  final int width;
  final int height;
  final String status;
  final bool isOnline;
  final double fps;
  final bool motionActive;

  CameraTileState copyWith({
    Uint8List? jpegBytes,
    bool clearJpeg = false,
    ui.Image? sdkImage,
    bool clearSdkImage = false,
    int? width,
    int? height,
    String? status,
    bool? isOnline,
    double? fps,
    bool? motionActive,
  }) {
    return CameraTileState(
      channel: channel,
      jpegBytes: clearJpeg ? null : (jpegBytes ?? this.jpegBytes),
      sdkImage: clearSdkImage ? null : (sdkImage ?? this.sdkImage),
      width: width ?? this.width,
      height: height ?? this.height,
      status: status ?? this.status,
      isOnline: isOnline ?? this.isOnline,
      fps: fps ?? this.fps,
      motionActive: motionActive ?? this.motionActive,
    );
  }
}

bool effectiveMaxResolution(QualityMode mode, {required bool isFocused}) {
  return switch (mode) {
    QualityMode.max => true,
    QualityMode.standard => false,
    QualityMode.auto => isFocused,
  };
}

/// Hikvision RTSP stream index: 1 = main stream (1080p), 2 = sub stream (480p).
int effectiveRtspStream(QualityMode mode, {required bool isFocused}) {
  return effectiveMaxResolution(mode, isFocused: isFocused) ? 1 : 2;
}

/// Hikvision SDK stream type: 0 = main stream, 1 = sub stream.
int effectiveSdkStreamType(QualityMode mode, {required bool isFocused}) {
  return effectiveMaxResolution(mode, isFocused: isFocused) ? 0 : 1;
}

int cameraGridColumns(int cameraCount, {required bool isWide}) {
  if (cameraCount <= 1) return 1;
  if (isWide) {
    return math.sqrt(cameraCount).ceil();
  }
  if (cameraCount == 2) return 1;
  if (cameraCount <= 6) return 2;
  return 3;
}
