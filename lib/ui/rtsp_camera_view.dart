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

  @override
  void initState() {
    super.initState();
    _initPlayer();
  }

  @override
  void didUpdateWidget(covariant RtspCameraView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rtspUrl != widget.rtspUrl) {
      _openStream();
    }
    if (oldWidget.paused != widget.paused) {
      _applyPausedState();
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

      // Low-latency RTSP-over-TCP mpv properties (gracefully ignored if unsupported).
      final platform = player.platform;
      if (platform is NativePlayer) {
        await platform.setProperty('rtsp-transport', 'tcp');
        await platform.setProperty('profile', 'low-latency');
        await platform.setProperty('cache', 'no');
        await platform.setProperty('demuxer-lavf-o', 'rtsp_transport=tcp,stimeout=15000000');
        await platform.setProperty('hwdec', 'auto-safe');
        await platform.setProperty('untimed', 'yes');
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
            widget.onStatusChanged('Online (RTSP)', true, _width, _height);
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
            widget.onStatusChanged('Online (RTSP)', true, _width, _height);
            if (mounted) setState(() {});
          }
        }),
      );
      _subs.add(
        player.stream.playing.listen((isPlaying) {
          if (_disposed) return;
          if (isPlaying && !widget.paused) {
            _hasVideo = true;
            widget.onStatusChanged('Online (RTSP)', true, _width, _height);
            if (mounted) setState(() {});
          }
        }),
      );
      _subs.add(
        player.stream.error.listen((err) {
          if (_disposed || err.isEmpty) return;
          _hasVideo = false;
          widget.onStatusChanged('RTSP reconnecting…', false, _width, _height);
          _scheduleReconnect();
          if (mounted) setState(() {});
        }),
      );
      _subs.add(
        player.stream.completed.listen((completed) {
          if (_disposed || !completed || widget.paused) return;
          _hasVideo = false;
          widget.onStatusChanged('RTSP reconnecting…', false, _width, _height);
          _scheduleReconnect();
        }),
      );

      if (mounted) {
        setState(() {});
      }
      await _openStream();
    } catch (err) {
      if (!_disposed) {
        widget.onStatusChanged('RTSP unavailable', false, 0, 0);
      }
    }
  }

  Future<void> _openStream() async {
    final player = _player;
    if (player == null || _disposed) return;
    _reconnectTimer?.cancel();
    _hasVideo = false;
    widget.onStatusChanged('Connecting RTSP…', false, _width, _height);
    try {
      await player.open(
        Media(widget.rtspUrl),
        play: !widget.paused,
      );
    } catch (_) {
      if (!_disposed) {
        widget.onStatusChanged('RTSP error', false, _width, _height);
        _scheduleReconnect();
      }
    }
  }

  void _applyPausedState() {
    final player = _player;
    if (player == null || _disposed) return;
    if (widget.paused) {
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
