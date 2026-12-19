import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/dvr_config.dart';
import '../state/hiklens_controller.dart';
import '../theme/hiklens_theme.dart';
import 'camera_picker_dialog.dart';
import 'camera_tile.dart';
import 'events_panel.dart';
import 'recordings_dialog.dart';
import 'settings_dialog.dart';

class HikLensShell extends StatefulWidget {
  const HikLensShell({super.key, required this.controller});

  final HikLensController controller;

  @override
  State<HikLensShell> createState() => _HikLensShellState();
}

class _HikLensShellState extends State<HikLensShell> with WidgetsBindingObserver {
  final FocusNode _keyboardFocusNode = FocusNode();
  int _lastGridColumns = 2;

  HikLensController get _ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ctrl.addListener(_onControllerChanged);
    _ctrl.onOpenRecordingsRequested = _openRecordingsDialog;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ctrl.removeListener(_onControllerChanged);
    _ctrl.onOpenRecordingsRequested = null;
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _ctrl.onAppForegroundChanged(true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _ctrl.onAppForegroundChanged(false);
    }
  }

  void _onControllerChanged() {
    final toast = _ctrl.toastMessage;
    if (toast != null && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(toast)));
        _ctrl.consumeToast();
      });
    }
  }

  void _openSettings() {
    showDialog<void>(
      context: context,
      builder: (_) => SettingsDialog(controller: _ctrl),
    );
  }

  Future<void> _openCameraPicker() async {
    final chosen = await showDialog<List<int>>(
      context: context,
      builder: (_) => CameraPickerDialog(
        allChannels: _ctrl.config.channels,
        selectedChannels: _ctrl.settings.visibleChannels,
      ),
    );
    if (chosen != null && chosen.isNotEmpty) {
      await _ctrl.setVisibleChannels(chosen);
    }
  }

  void _openRecordingsDialog() {
    final ch = _ctrl.focusedChannel ??
        _ctrl.selectedGridChannel ??
        _ctrl.config.channels.first;
    showDialog<void>(
      context: context,
      builder: (_) => RecordingsDialog(controller: _ctrl, initialChannel: ch),
    );
  }

  void _openMobileEventsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => AnimatedBuilder(
        animation: _ctrl,
        builder: (context, _) => SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.65,
          child: EventsPanel(
            alertStatus: _ctrl.alertStatus,
            logs: _ctrl.logs,
            alertsEnabled: _ctrl.settings.eventsVisible,
            onAlertsEnabledChanged: (v) => _ctrl.setEventsVisible(v),
            autoSaveOnMotion: _ctrl.settings.autoSaveOnMotion,
            onAutoSaveChanged: (v) => _ctrl.setAutoSaveOnMotion(v),
            onClear: _ctrl.clearLogs,
            onClose: () => Navigator.of(context).pop(),
          ),
        ),
      ),
    );
  }

  Future<void> _handleRecordPress() async {
    if (_ctrl.isRecording || !_ctrl.config.isConfigured) {
      await _ctrl.toggleRecording();
      return;
    }
    if (_ctrl.focusedChannel != null || _ctrl.settings.visibleChannels.length == 1) {
      await _ctrl.toggleRecording(
        channel: _ctrl.focusedChannel ?? _ctrl.settings.visibleChannels.first,
      );
      return;
    }
    final chosen = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Choose Camera to Record'),
        children: [
          for (final ch in _ctrl.settings.visibleChannels)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(ch),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text('Camera $ch'),
              ),
            ),
        ],
      ),
    );
    if (chosen != null) {
      await _ctrl.toggleRecording(channel: chosen);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus?.context?.widget is EditableText) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.keyG) {
      _ctrl.focusChannel(null);
      return KeyEventResult.handled;
    }
    const digitKeys = [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ];
    final digitIdx = digitKeys.indexOf(key);
    if (digitIdx >= 0 && digitIdx < _ctrl.config.channels.length) {
      _ctrl.focusChannel(_ctrl.config.channels[digitIdx]);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _ctrl.handleNavigationAction('dpad_left', gridColumns: _lastGridColumns);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _ctrl.handleNavigationAction('dpad_right', gridColumns: _lastGridColumns);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _ctrl.handleNavigationAction('dpad_up', gridColumns: _lastGridColumns);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _ctrl.handleNavigationAction('dpad_down', gridColumns: _lastGridColumns);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp) {
      _ctrl.stepFocusedChannel(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown) {
      _ctrl.stepFocusedChannel(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      _ctrl.handleNavigationAction('activate', gridColumns: _lastGridColumns);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      _ctrl.togglePause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyS) {
      unawaited(_ctrl.saveSnapshot());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyR) {
      unawaited(_handleRecordPress());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP) {
      _openRecordingsDialog();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.f11) {
      unawaited(_ctrl.toggleFullscreen());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _ctrl.handleNavigationAction('back', gridColumns: _lastGridColumns);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final width = MediaQuery.sizeOf(context).width;
        final isWide = width >= 820;
        final immersiveMobile = !isWide && _ctrl.isFullscreen;

        return PopScope(
          canPop: _ctrl.focusedChannel == null && !_ctrl.isFullscreen,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (_ctrl.isFullscreen) {
              unawaited(_ctrl.exitFullscreenIfActive());
            } else if (_ctrl.focusedChannel != null) {
              _ctrl.focusChannel(null);
            }
          },
          child: Focus(
            focusNode: _keyboardFocusNode,
            autofocus: true,
            onKeyEvent: _handleKeyEvent,
            child: Scaffold(
              appBar: (isWide || immersiveMobile) ? null : _buildMobileAppBar(),
              body: SafeArea(
                top: !immersiveMobile,
                bottom: !immersiveMobile,
                child: Stack(
                  children: [
                    Column(
                      children: [
                        if (isWide)
                          _buildDesktopToolbar()
                        else if (!immersiveMobile)
                          _buildMobileQuickBar(),
                        Expanded(
                          child: Row(
                            children: [
                              Expanded(child: _buildCameraViewport(isWide: isWide)),
                              if (isWide && _ctrl.settings.eventsVisible) ...[
                                const VerticalDivider(width: 1),
                                SizedBox(
                                  width: 300,
                                  child: EventsPanel(
                                    alertStatus: _ctrl.alertStatus,
                                    logs: _ctrl.logs,
                                    autoSaveOnMotion:
                                        _ctrl.settings.autoSaveOnMotion,
                                    onAutoSaveChanged: (v) =>
                                        _ctrl.setAutoSaveOnMotion(v),
                                    onClear: _ctrl.clearLogs,
                                    onClose: () => _ctrl.setEventsVisible(false),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (isWide) _buildStatusBar(),
                      ],
                    ),
                    if (immersiveMobile)
                      Positioned(
                        right: 12,
                        bottom: 12,
                        child: FloatingActionButton.small(
                          heroTag: 'exit_fullscreen',
                          backgroundColor: const Color(0xCC12151C),
                          foregroundColor: HikColors.textPrimary,
                          tooltip: 'Exit Fullscreen',
                          onPressed: _ctrl.toggleFullscreen,
                          child: const Icon(Icons.fullscreen_exit),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _buildMobileAppBar() {
    final focused = _ctrl.focusedChannel;
    return AppBar(
      leading: focused != null
          ? IconButton(
              icon: const Icon(Icons.arrow_back),
              tooltip: 'Back to grid',
              onPressed: () => _ctrl.focusChannel(null),
            )
          : null,
      title: Text(
        focused != null ? 'Cam $focused' : 'HikLens',
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 17),
      ),
      actions: [
        IconButton(
          icon: Icon(_ctrl.paused ? Icons.play_arrow : Icons.pause),
          tooltip: _ctrl.paused ? 'Resume' : 'Pause',
          onPressed: _ctrl.togglePause,
        ),
        IconButton(
          icon: const Icon(Icons.camera_alt),
          tooltip: 'Save Snapshot',
          onPressed: () => _ctrl.saveSnapshot(),
        ),
        IconButton(
          icon: Icon(
            _ctrl.isRecording ? Icons.stop_circle : Icons.fiber_manual_record,
            color: HikColors.red,
          ),
          tooltip: _ctrl.isRecording ? 'Stop Recording' : 'Record MP4',
          onPressed: _handleRecordPress,
        ),
        IconButton(
          icon: const Icon(Icons.history, color: HikColors.sky),
          tooltip: 'DVR Recordings Playback',
          onPressed: _openRecordingsDialog,
        ),
        PopupMenuButton<String>(
          tooltip: 'More actions',
          onSelected: (action) {
            switch (action) {
              case 'cameras':
                unawaited(_openCameraPicker());
                break;
              case 'events':
                _openMobileEventsSheet();
                break;
              case 'fullscreen':
                unawaited(_ctrl.toggleFullscreen());
                break;
              case 'settings':
                _openSettings();
                break;
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: 'cameras',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.grid_view),
                title: Text('Select Cameras'),
              ),
            ),
            const PopupMenuItem(
              value: 'events',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.notifications),
                title: Text('Motion Events'),
              ),
            ),
            const PopupMenuItem(
              value: 'fullscreen',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.fullscreen),
                title: Text('Fullscreen'),
              ),
            ),
            const PopupMenuItem(
              value: 'settings',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.settings),
                title: Text('Settings'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMobileQuickBar() {
    final engines = VideoEngine.availableForCurrentPlatform();
    final settings = _ctrl.settings;
    return Container(
      width: double.infinity,
      color: HikColors.surface,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            FilterChip(
              selected: true,
              label: Text('Engine: ${settings.engine.shortLabel}'),
              onSelected: (_) {
                final nextIdx =
                    (engines.indexOf(settings.engine) + 1) % engines.length;
                _ctrl.setEngine(engines[nextIdx]);
              },
            ),
            const SizedBox(width: 8),
            FilterChip(
              selected: false,
              label: Text('Quality: ${settings.qualityMode.shortLabel}'),
              onSelected: (_) {
                const modes = QualityMode.values;
                final next =
                    modes[(modes.indexOf(settings.qualityMode) + 1) % modes.length];
                _ctrl.setQualityMode(next);
              },
            ),
            if (settings.engine != VideoEngine.rtsp) ...[
              const SizedBox(width: 8),
              FilterChip(
                selected: false,
                label: Text('${settings.targetFps} FPS'),
                onSelected: (_) {
                  const fpsList = [5, 10, 15, 30];
                  final nextIdx =
                      (fpsList.indexOf(settings.targetFps) + 1) % fpsList.length;
                  _ctrl.setTargetFps(fpsList[nextIdx]);
                },
              ),
            ],
            const SizedBox(width: 8),
            ActionChip(
              avatar: const Icon(Icons.notifications, size: 15, color: HikColors.sky),
              label: Text('Events (${_ctrl.logs.length})'),
              onPressed: _openMobileEventsSheet,
            ),
            if (_ctrl.focusedChannel != null && settings.visibleChannels.length > 1) ...[
              const SizedBox(width: 6),
              IconButton(
                icon: const Icon(Icons.chevron_left),
                onPressed: () => _ctrl.stepFocusedChannel(-1),
              ),
              IconButton(
                icon: const Icon(Icons.chevron_right),
                onPressed: () => _ctrl.stepFocusedChannel(1),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopToolbar() {
    final settings = _ctrl.settings;
    final engines = VideoEngine.availableForCurrentPlatform();
    final focused = _ctrl.focusedChannel;

    return Container(
      color: HikColors.surface,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            const Icon(Icons.videocam, color: HikColors.sky, size: 20),
            const SizedBox(width: 6),
            const Text(
              'HikLens',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 15,
                color: HikColors.textPrimary,
              ),
            ),
            const SizedBox(width: 12),
            _ToolbarDropdown<int?>(
              value: focused,
              tooltip: 'Camera View',
              items: [
                const DropdownMenuItem<int?>(value: null, child: Text('Grid View')),
                for (final ch in _ctrl.config.channels)
                  DropdownMenuItem<int?>(value: ch, child: Text('Cam $ch')),
              ],
              onChanged: (v) => _ctrl.focusChannel(v),
            ),
            const SizedBox(width: 6),
            OutlinedButton.icon(
              onPressed: _openCameraPicker,
              icon: const Icon(Icons.grid_view, size: 15),
              label: Text('Cameras (${settings.visibleChannels.length})'),
            ),
            const SizedBox(width: 8),
            _ToolbarDropdown<VideoEngine>(
              value: settings.engine,
              tooltip: 'Video Engine',
              items: [
                for (final engine in engines)
                  DropdownMenuItem(value: engine, child: Text(engine.label)),
              ],
              onChanged: (v) {
                if (v != null) _ctrl.setEngine(v);
              },
            ),
            const SizedBox(width: 6),
            _ToolbarDropdown<QualityMode>(
              value: settings.qualityMode,
              tooltip: 'Stream Quality',
              items: [
                for (final mode in QualityMode.values)
                  DropdownMenuItem(value: mode, child: Text(mode.shortLabel)),
              ],
              onChanged: (v) {
                if (v != null) _ctrl.setQualityMode(v);
              },
            ),
            if (settings.engine != VideoEngine.rtsp) ...[
              const SizedBox(width: 6),
              _ToolbarDropdown<int>(
                value: settings.targetFps,
                tooltip: 'Target FPS',
                items: const [5, 10, 15, 30]
                    .map((f) => DropdownMenuItem(value: f, child: Text('$f FPS')))
                    .toList(),
                onChanged: (v) {
                  if (v != null) _ctrl.setTargetFps(v);
                },
              ),
            ],
            const SizedBox(width: 10),
            IconButton(
              icon: Icon(_ctrl.paused ? Icons.play_arrow : Icons.pause),
              tooltip: _ctrl.paused ? 'Resume (Space)' : 'Pause (Space)',
              onPressed: _ctrl.togglePause,
            ),
            IconButton(
              icon: const Icon(Icons.camera_alt),
              tooltip: 'Snapshot (S)',
              onPressed: () => _ctrl.saveSnapshot(),
            ),
            IconButton(
              icon: Icon(
                _ctrl.isRecording ? Icons.stop_circle : Icons.fiber_manual_record,
                color: HikColors.red,
              ),
              tooltip: _ctrl.isRecording ? 'Stop Recording (R)' : 'Record MP4 (R)',
              onPressed: _handleRecordPress,
            ),
            IconButton(
              icon: const Icon(Icons.history, color: HikColors.sky),
              tooltip: 'DVR Recordings Playback (P)',
              onPressed: _openRecordingsDialog,
            ),
            IconButton(
              icon: Icon(
                Icons.notifications,
                color: settings.eventsVisible ? HikColors.sky : HikColors.textSecondary,
              ),
              tooltip: 'Toggle Activity & Motion Events',
              onPressed: () => _ctrl.setEventsVisible(!settings.eventsVisible),
            ),
            IconButton(
              icon: const Icon(Icons.settings),
              tooltip: 'Settings',
              onPressed: _openSettings,
            ),
            IconButton(
              icon: Icon(_ctrl.isFullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
              tooltip: 'Fullscreen (F / F11)',
              onPressed: _ctrl.toggleFullscreen,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCameraViewport({required bool isWide}) {
    if (!_ctrl.config.isConfigured) {
      return Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          margin: const EdgeInsets.all(24),
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: HikColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: HikColors.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.videocam, size: 42, color: HikColors.sky),
              const SizedBox(height: 12),
              const Text(
                'Configure your Hikvision DVR',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              const Text(
                'Enter your DVR IP address, credentials, and channels to start monitoring via hardware-decoded RTSP or HTTP Digest snapshots.',
                textAlign: TextAlign.center,
                style: TextStyle(color: HikColors.textMuted, fontSize: 13),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _openSettings,
                icon: const Icon(Icons.settings, size: 18),
                label: const Text('Open Settings'),
              ),
            ],
          ),
        ),
      );
    }

    final focused = _ctrl.focusedChannel;
    if (focused != null) {
      final tile = _ctrl.tiles[focused] ?? CameraTileState(channel: focused);
      return Padding(
        padding: const EdgeInsets.all(8),
        child: CameraTile(
          tile: tile,
          config: _ctrl.config,
          engine: _ctrl.settings.engine,
          qualityMode: _ctrl.settings.qualityMode,
          paused: _ctrl.effectivePaused,
          isFocused: true,
          isSelected: true,
          isRecordingThisChannel:
              _ctrl.isRecording && _ctrl.recordingChannel == focused,
          onTap: null,
          onDoubleTap: () => _ctrl.focusChannel(null),
          onRtspStatus: (status, online, w, h) => _ctrl.updateRtspTileStatus(
            focused,
            status: status,
            isOnline: online,
            width: w,
            height: h,
          ),
          onRtspScreenshotProvider: (provider) =>
              _ctrl.registerRtspScreenshotProvider(focused, provider),
        ),
      );
    }

    final visible = _ctrl.settings.visibleChannels;
    return LayoutBuilder(
      builder: (context, constraints) {
        final isLandscape = constraints.maxWidth >= constraints.maxHeight;
        final columns = cameraGridColumns(visible.length, isWide: isWide || isLandscape);
        _lastGridColumns = columns;

        if (isWide) {
          final rows = (visible.length / columns).ceil();
          final tileWidth = math.max(
            1.0,
            (constraints.maxWidth - 16 - (columns - 1) * 8) / columns,
          );
          final tileHeight = math.max(
            1.0,
            (constraints.maxHeight - 16 - (rows - 1) * 8) / rows,
          );
          final aspect = (tileWidth / tileHeight).clamp(0.8, 3.0);
          return GridView.builder(
            padding: const EdgeInsets.all(8),
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
              childAspectRatio: aspect,
            ),
            itemCount: visible.length,
            itemBuilder: (context, index) => _buildGridItem(visible[index], isWide: true),
          );
        }

        return GridView.builder(
          padding: const EdgeInsets.all(8),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
            childAspectRatio: 16 / 9,
          ),
          itemCount: visible.length,
          itemBuilder: (context, index) => _buildGridItem(visible[index], isWide: false),
        );
      },
    );
  }

  Widget _buildGridItem(int channel, {required bool isWide}) {
    final tile = _ctrl.tiles[channel] ?? CameraTileState(channel: channel);
    return CameraTile(
      tile: tile,
      config: _ctrl.config,
      engine: _ctrl.settings.engine,
      qualityMode: _ctrl.settings.qualityMode,
      paused: _ctrl.effectivePaused,
      isFocused: false,
      isSelected: _ctrl.selectedGridChannel == channel,
      isRecordingThisChannel:
          _ctrl.isRecording && _ctrl.recordingChannel == channel,
      onTap: isWide
          ? () => _ctrl.selectGridChannel(channel)
          : () => _ctrl.focusChannel(channel),
      onDoubleTap: () => _ctrl.focusChannel(channel),
      onRtspStatus: (status, online, w, h) => _ctrl.updateRtspTileStatus(
        channel,
        status: status,
        isOnline: online,
        width: w,
        height: h,
      ),
      onRtspScreenshotProvider: (provider) =>
          _ctrl.registerRtspScreenshotProvider(channel, provider),
    );
  }

  Widget _buildStatusBar() {
    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: const BoxDecoration(
        color: HikColors.surface,
        border: Border(top: BorderSide(color: HikColors.border)),
      ),
      child: Row(
        children: [
          Text(
            _ctrl.config.isConfigured
                ? 'DVR: ${_ctrl.config.ip} (${_ctrl.settings.engine.shortLabel})'
                : 'DVR not configured',
            style: const TextStyle(fontSize: 11, color: HikColors.textSecondary),
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Text(
              'Hotkeys: 0/G Grid • 1-9 Cam • Space Pause • S Snap • R Record • P Recordings • F Fullscreen • Esc Back',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: HikColors.textMuted),
            ),
          ),
        ],
      ),
    );
  }
}

class _ToolbarDropdown<T> extends StatelessWidget {
  const _ToolbarDropdown({
    required this.value,
    required this.items,
    required this.onChanged,
    required this.tooltip,
  });

  final T value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: HikColors.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: HikColors.border),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            items: items,
            onChanged: onChanged,
            isDense: true,
            dropdownColor: HikColors.surfaceElevated,
            style: const TextStyle(color: HikColors.textPrimary, fontSize: 12),
          ),
        ),
      ),
    );
  }
}
