import 'package:material_ui/material_ui.dart';

import '../models/dvr_config.dart';
import '../state/hiklens_controller.dart';
import '../theme/hiklens_theme.dart';
import 'rtsp_camera_view.dart';

class CameraTile extends StatelessWidget {
  const CameraTile({
    super.key,
    required this.tile,
    required this.config,
    required this.engine,
    required this.qualityMode,
    required this.paused,
    required this.isFocused,
    required this.isSelected,
    required this.isRecordingThisChannel,
    required this.onTap,
    required this.onDoubleTap,
    required this.onRtspStatus,
    required this.onRtspScreenshotProvider,
  });

  final CameraTileState tile;
  final DvrConfig config;
  final VideoEngine engine;
  final QualityMode qualityMode;
  final bool paused;
  final bool isFocused;
  final bool isSelected;
  final bool isRecordingThisChannel;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final void Function(String status, bool online, int w, int h) onRtspStatus;
  final void Function(RtspScreenshotProvider? provider) onRtspScreenshotProvider;

  @override
  Widget build(BuildContext context) {
    final Color borderColor;
    final double borderWidth;
    if (tile.motionActive) {
      borderColor = HikColors.red;
      borderWidth = 2.5;
    } else if (isRecordingThisChannel) {
      borderColor = HikColors.red.withValues(alpha: 0.85);
      borderWidth = 2.0;
    } else if (isSelected && !isFocused) {
      borderColor = HikColors.sky;
      borderWidth = 2.0;
    } else {
      borderColor = HikColors.border;
      borderWidth = 1.0;
    }

    final dotColor = paused
        ? HikColors.amber
        : tile.isOnline
            ? HikColors.green
            : tile.status.startsWith('Connecting') ||
                    tile.status.startsWith('Starting') ||
                    tile.status.startsWith('Checking')
                ? HikColors.amber
                : HikColors.red;

    final rateBadge = paused
        ? 'PAUSED'
        : engine == VideoEngine.rtsp
            ? 'RTSP'
            : tile.fps > 0
                ? '${tile.fps.toStringAsFixed(1)} fps'
                : null;

    Widget content = Container(
      decoration: BoxDecoration(
        color: HikColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor, width: borderWidth),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _buildVideoBody(),
          // Top overlay badges
          Positioned(
            top: 6,
            left: 6,
            right: 6,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _BadgePill(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Cam ${tile.channel}',
                        style: const TextStyle(
                          color: HikColors.textPrimary,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (isRecordingThisChannel) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(
                            color: HikColors.red,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'REC',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                      if (tile.motionActive) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(
                            color: HikColors.red,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'MOTION',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (tile.width > 0 && tile.height > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: _BadgePill(
                          child: Text(
                            '${tile.width}x${tile.height}',
                            style: const TextStyle(
                              color: HikColors.sky,
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    if (rateBadge != null)
                      _BadgePill(
                        child: Text(
                          rateBadge,
                          style: const TextStyle(
                            color: HikColors.textPrimary,
                            fontSize: 10,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          // Bottom status banner when offline/error or connecting in RTSP
          if (!tile.isOnline &&
              !paused &&
              tile.status.isNotEmpty &&
              tile.status != 'Idle' &&
              (engine == VideoEngine.rtsp ||
                  tile.jpegBytes != null ||
                  tile.sdkImage != null))
            Positioned(
              left: 6,
              bottom: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: tile.status.startsWith('Connecting')
                      ? const Color(0xCC0B0E14)
                      : const Color(0xCC991B1B),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  tile.status,
                  style: const TextStyle(color: Colors.white, fontSize: 11),
                ),
              ),
            ),
        ],
      ),
    );

    if (onTap != null || onDoubleTap != null) {
      content = GestureDetector(
        onTap: onTap,
        onDoubleTap: onDoubleTap,
        child: content,
      );
    }

    return content;
  }

  Widget _buildVideoBody() {
    if (engine == VideoEngine.rtsp && config.isConfigured) {
      final stream = effectiveRtspStream(qualityMode, isFocused: isFocused);
      final rtspUrl = config.rtspUrl(tile.channel, stream: stream);
      return RtspCameraView(
        key: ValueKey('rtsp_${tile.channel}_$stream'),
        rtspUrl: rtspUrl,
        paused: paused,
        onStatusChanged: onRtspStatus,
        onScreenshotProviderReady: onRtspScreenshotProvider,
      );
    }

    if (engine == VideoEngine.hikvisionSdk && tile.sdkImage != null) {
      final img = RawImage(
        image: tile.sdkImage,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
      );
      return isFocused
          ? InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: SizedBox.expand(child: img),
            )
          : img;
    }

    if (tile.jpegBytes != null) {
      final img = Image.memory(
        tile.jpegBytes!,
        gaplessPlayback: true,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => Center(
          child: Text(
            'Cam ${tile.channel}: Invalid frame',
            style: const TextStyle(color: HikColors.textMuted, fontSize: 12),
          ),
        ),
      );
      return isFocused
          ? InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: SizedBox.expand(child: img),
            )
          : img;
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Cam ${tile.channel}',
              style: const TextStyle(
                color: HikColors.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              paused ? 'Paused' : tile.status,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: HikColors.textMuted,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BadgePill extends StatelessWidget {
  const _BadgePill({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xB80B0E14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: child,
    );
  }
}
