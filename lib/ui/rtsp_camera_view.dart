import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../state/hiklens_controller.dart';
import '../theme/hiklens_theme.dart';

/// Cross-platform hardware-accelerated RTSP player powered by `media_kit` (libmpv)
/// for Windows, Linux, Android, and iOS.
class RtspCameraView extends StatefulWidget {
  const RtspCameraView({
    super.key,
    required this.rtspUrl,
    required this.paused,
    required this.onStatusChanged,
    required this.onScreenshotProviderReady,
  });

  final String rtspUrl;
  final bool paused;
  final void Function(String status, bool isOnline, int width, int height) onStatusChanged;
  final void Function(RtspScreenshotProvider? provider) onScreenshotProviderReady;

  @override
  State<RtspCameraView> createState() => _RtspCameraViewState();
}

class _RtspCameraViewState extends State<RtspCameraView> {
  Player? _player;
  VideoController? _videoController;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _reconnectTimer;
  int _width = 0;
  int _height = 0;
  bool _hasVideo = false;
  bool _disposed = false;
  String? _openedUrl;

  @override
  void initState() {
    super.initState();
    unawaited(_initPlayer());
  }

  @override
  void didUpdateWidget(covariant RtspCameraView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rtspUrl != widget.rtspUrl && _player != null) {
      unawaited(_openStream());
    }
    if (oldWidget.paused != widget.paused && _player != null) {
      _applyPausedState();
    }
  }

  /// Defers status notifications off the synchronous build/initState/didUpdateWidget
  /// frame to guarantee `notifyListeners()` never runs during a Flutter build phase.
  void _notifyStatus(String status, bool isOnline, int width, int height) {
    if (_disposed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed) {
        widget.onStatusChanged(status, isOnline, width, height);
      }
    });
  }

  Future<void> _setMpvPropertySafe(
    NativePlayer platform,
    String key,
    String value,
  ) async {
    try {
      await platform.setProperty(key, value);
    } catch (_) {
      // Gracefully ignore properties unsupported by a given libmpv version.
    }
  }

  Future<void> _initPlayer() async {
    try {
      final player = Player(
        configuration: const PlayerConfiguration(
          bufferSize: 4 * 1024 * 1024,
          muted: true,
        ),
      );
      if (_disposed) {
        await player.dispose();
        return;
      }

      // Low-latency RTSP-over-TCP mpv properties (FFmpeg 5/6/7/8+ safe).
      final platform = player.platform;
      if (platform is NativePlayer) {
        await _setMpvPropertySafe(platform, 'aid', 'no');
        await _setMpvPropertySafe(platform, 'sid', 'no');
        await _setMpvPropertySafe(platform, 'rtsp-transport', 'tcp');
        await _setMpvPropertySafe(platform, 'demuxer-lavf-o', 'rtsp_transport=tcp');
        await _setMpvPropertySafe(platform, 'demuxer-lavf-analyzeduration', '1');
        await _setMpvPropertySafe(platform, 'demuxer-lavf-probesize', '65536');
        await _setMpvPropertySafe(platform, 'network-timeout', '15');
        await _setMpvPropertySafe(platform, 'profile', 'low-latency');
        await _setMpvPropertySafe(platform, 'cache', 'no');
        await _setMpvPropertySafe(platform, 'hwdec', 'auto-safe');
        await _setMpvPropertySafe(platform, 'untimed', 'yes');
      }

      if (_disposed) {
        await player.dispose();
        return;
      }

      final controller = VideoController(player);
      _player = player;
      _videoController = controller;

      widget.onScreenshotProviderReady(() async {
        final p = _player;
        if (p == null || _disposed) return null;
        return p.screenshot(format: 'image/jpeg');
      });

      _subs.add(
        player.stream.width.listen((w) {
          if (_disposed || w == null || w <= 0) return;
          _width = w;
          if (_height > 0) {
            _hasVideo = true;
            _notifyStatus('Online (RTSP)', true, _width, _height);
            if (mounted) setState(() {});
          }
        }),
      );
      _subs.add(
        player.stream.height.listen((h) {
          if (_disposed || h == null || h <= 0) return;
          _height = h;
          if (_width > 0) {
            _hasVideo = true;
            _notifyStatus('Online (RTSP)', true, _width, _height);
            if (mounted) setState(() {});
          }
        }),
      );
      _subs.add(
        player.stream.videoParams.listen((params) {
          if (_disposed) return;
          final w = params.w ?? 0;
          final h = params.h ?? 0;
          if (w > 0 && h > 0) {
            _width = w;
            _height = h;
            _hasVideo = true;
            _notifyStatus('Online (RTSP)', true, _width, _height);
            if (mounted) setState(() {});
          }
        }),
      );
      _subs.add(
        player.stream.playing.listen((isPlaying) {
          if (_disposed) return;
          if (isPlaying && !widget.paused) {
            _hasVideo = true;
            _notifyStatus('Online (RTSP)', true, _width, _height);
            if (mounted) setState(() {});
          }
        }),
      );
      _subs.add(
        player.stream.error.listen((err) {
          if (_disposed || err.isEmpty) return;
          _hasVideo = false;
          _notifyStatus('RTSP reconnecting…', false, _width, _height);
          _scheduleReconnect();
          if (mounted) setState(() {});
        }),
      );
      _subs.add(
        player.stream.completed.listen((completed) {
          if (_disposed || !completed || widget.paused) return;
          _hasVideo = false;
          _notifyStatus('RTSP reconnecting…', false, _width, _height);
          _scheduleReconnect();
        }),
      );

      if (mounted) {
        setState(() {});
      }
      await _openStream();
    } catch (_) {
      if (!_disposed) {
        _notifyStatus('RTSP unavailable', false, 0, 0);
      }
    }
  }

  Future<void> _openStream() async {
    final player = _player;
    if (player == null || _disposed) return;
    _reconnectTimer?.cancel();
    final targetUrl = widget.rtspUrl;
    _openedUrl = targetUrl;
    _hasVideo = false;
    _notifyStatus('Connecting RTSP…', false, _width, _height);
    try {
      await player.open(
        Media(targetUrl),
        play: !widget.paused,
      );
      // If widget.rtspUrl changed while open() was awaiting, open the newer URL.
      if (!_disposed && widget.rtspUrl != _openedUrl) {
        unawaited(_openStream());
      } else if (!_disposed && player.state.playing && !widget.paused) {
        _hasVideo = true;
        if (mounted) setState(() {});
      }
    } catch (_) {
      if (!_disposed) {
        _notifyStatus('RTSP error', false, _width, _height);
        _scheduleReconnect();
      }
    }
  }

  void _applyPausedState() {
    final player = _player;
    if (player == null || _disposed) return;
    if (widget.paused) {
      _reconnectTimer?.cancel();
      unawaited(player.pause());
    } else {
      unawaited(player.play());
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 4), () {
      if (!_disposed && !widget.paused) {
        unawaited(_openStream());
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _reconnectTimer?.cancel();
    widget.onScreenshotProviderReady(null);
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
    unawaited(_player?.dispose());
    _player = null;
    _videoController = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _videoController;
    if (controller == null) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2, color: HikColors.sky),
        ),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        Video(
          controller: controller,
          controls: NoVideoControls,
          fit: BoxFit.contain,
          fill: HikColors.background,
        ),
        if (!_hasVideo && !widget.paused)
          const Center(
            child: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: HikColors.sky,
              ),
            ),
          ),
      ],
    );
  }
}
