import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/hikvision_recording.dart';
import '../services/hikvision_sdk_service.dart';
import '../services/isapi_recordings_service.dart';
import '../services/snapshot_saver.dart';
import '../state/hiklens_controller.dart';
import '../theme/hiklens_theme.dart';

/// Unified cross-platform DVR Recordings Search & Playback dialog.
/// Uses ISAPI HTTP search + `media_kit` RTSP playback on Windows, Linux,
/// Android, and iOS, plus optional Linux HCNetSDK encrypted playback.
class RecordingsDialog extends StatefulWidget {
  const RecordingsDialog({
    super.key,
    required this.controller,
    required this.initialChannel,
  });

  final HikLensController controller;
  final int initialChannel;

  @override
  State<RecordingsDialog> createState() => _RecordingsDialogState();
}

class _RecordingsDialogState extends State<RecordingsDialog> {
  static final Map<double, int> _speedToSdkSteps = {
    0.25: -2,
    0.5: -1,
    1.0: 0,
    2.0: 1,
    4.0: 2,
  };

  late int _selectedChannel;
  late DateTime _startDate;
  late DateTime _endDate;
  RecordingSource _searchMode = RecordingSource.isapi;

  bool _searching = false;
  String _statusText = 'Choose channel & time range, then tap Search.';
  List<HikvisionRecording> _recordings = [];
  HikvisionRecording? _selectedRecording;

  // Cross-platform media_kit RTSP playback state
  Player? _rtspPlayer;
  VideoController? _rtspVideoController;
  final List<StreamSubscription<dynamic>> _rtspSubs = [];
  Duration _rtspPosition = Duration.zero;
  Duration _rtspDuration = Duration.zero;
  bool _rtspHasFrame = false;
  bool _isScrubbing = false;

  // Optional Linux HCNetSDK playback state
  HikvisionSdkStreamWorker? _sdkWorker;
  ui.Image? _sdkFrame;
  int _sdkProgressPercent = 0;
  String _osdTime = '';

  double _speed = 1.0;
  bool _paused = false;
  bool _disposed = false;

  bool get _isPlaying => _rtspPlayer != null || _sdkWorker != null;

  @override
  void initState() {
    super.initState();
    _selectedChannel = widget.initialChannel;
    final now = DateTime.now();
    _endDate = now;
    _startDate = now.subtract(const Duration(hours: 24));
    if (Platform.isLinux && widget.controller.config.sdkDirectory.isNotEmpty) {
      _searchMode = RecordingSource.sdk;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_disposeRtspPlayer());
    unawaited(_sdkWorker?.stop());
    _sdkFrame?.dispose();
    super.dispose();
  }

  String _formatDvrTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  String _formatDuration(Duration d) {
    final totalSec = d.inSeconds.clamp(0, 86400 * 7);
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  Future<void> _pickDateTime({required bool isStart}) async {
    final base = isStart ? _startDate : _endDate;
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: base,
      firstDate: DateTime(2015),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (pickedDate == null || !mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(base),
    );
    if (pickedTime == null || !mounted) return;
    final combined = DateTime(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
      pickedTime.hour,
      pickedTime.minute,
    );
    setState(() {
      if (isStart) {
        _startDate = combined;
      } else {
        _endDate = combined;
      }
    });
  }

  Future<void> _search() async {
    if (!widget.controller.config.isConfigured) {
      setState(() => _statusText = 'Configure your DVR in Settings first.');
      return;
    }
    if (!_startDate.isBefore(_endDate)) {
      setState(() => _statusText = 'Start time must be earlier than end time.');
      return;
    }
    setState(() {
      _searching = true;
      _statusText =
          'Searching Cam $_selectedChannel via ${_searchMode == RecordingSource.sdk ? 'Hikvision SDK' : 'ISAPI'}…';
    });
    try {
      final results = _searchMode == RecordingSource.sdk
          ? await HikvisionSdkService.listRecordings(
              config: widget.controller.config,
              channel: _selectedChannel,
              startTime: _formatDvrTime(_startDate),
              endTime: _formatDvrTime(_endDate),
            )
          : await IsapiRecordingsService.searchRecordings(
              config: widget.controller.config,
              channel: _selectedChannel,
              startTime: _startDate,
              endTime: _endDate,
            );
      if (!mounted) return;
      setState(() {
        _recordings = results;
        _selectedRecording = results.isNotEmpty ? results.first : null;
        _statusText = results.isEmpty
            ? 'No recordings found in this time range.'
            : 'Found ${results.length} recording segment${results.length == 1 ? '' : 's'}.';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() => _statusText = '$err');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _startPlayback({int sdkPositionPercent = 0}) async {
    await _stopPlayback();
    final rec = _selectedRecording;
    final useSdk = Platform.isLinux &&
        ((rec != null && rec.source == RecordingSource.sdk) ||
            (rec == null && _searchMode == RecordingSource.sdk));

    if (useSdk) {
      await _startSdkPlayback(rec: rec, positionPercent: sdkPositionPercent);
    } else {
      await _startRtspPlayback(rec: rec);
    }
  }

  Future<void> _startRtspPlayback({HikvisionRecording? rec}) async {
    final playbackUrl = (rec != null && rec.playbackUri.isNotEmpty)
        ? rec.playbackUri
        : IsapiRecordingsService.buildAuthenticatedPlaybackUrl(
            config: widget.controller.config,
            channel: rec?.channel ?? _selectedChannel,
            startTimeText:
                rec?.startTime ?? IsapiRecordingsService.formatIsapiUtcTime(_startDate),
            endTimeText:
                rec?.endTime ?? IsapiRecordingsService.formatIsapiUtcTime(_endDate),
          );

    setState(() {
      _paused = false;
      _rtspPosition = Duration.zero;
      _rtspDuration = Duration.zero;
      _rtspHasFrame = false;
      _osdTime = rec?.startTime ?? '';
      _statusText = 'Opening RTSP playback…';
    });

    try {
      final player = Player(
        configuration: const PlayerConfiguration(
          bufferSize: 8 * 1024 * 1024,
        ),
      );
      final platform = player.platform;
      if (platform is NativePlayer) {
        for (final entry in const {
          'rtsp-transport': 'tcp',
          'demuxer-lavf-o': 'rtsp_transport=tcp',
          'demuxer-lavf-analyzeduration': '1',
          'demuxer-lavf-probesize': '65536',
          'network-timeout': '15',
          'hwdec': 'auto-safe',
        }.entries) {
          try {
            await platform.setProperty(entry.key, entry.value);
          } catch (_) {}
        }
      }
      if (_disposed) {
        await player.dispose();
        return;
      }

      final controller = VideoController(player);
      _rtspPlayer = player;
      _rtspVideoController = controller;

      _rtspSubs.add(
        player.stream.position.listen((pos) {
          if (mounted && !_isScrubbing) setState(() => _rtspPosition = pos);
        }),
      );
      _rtspSubs.add(
        player.stream.duration.listen((dur) {
          if (mounted) setState(() => _rtspDuration = dur);
        }),
      );
      _rtspSubs.add(
        player.stream.width.listen((w) {
          if (mounted && w != null && w > 0 && !_rtspHasFrame) {
            setState(() => _rtspHasFrame = true);
          }
        }),
      );
      _rtspSubs.add(
        player.stream.error.listen((err) {
          if (mounted && err.isNotEmpty) {
            setState(() {
              _rtspHasFrame = false;
              _statusText = 'Playback error: $err';
            });
          }
        }),
      );
      _rtspSubs.add(
        player.stream.completed.listen((done) {
          if (mounted && done) {
            setState(() => _statusText = 'Playback finished.');
          }
        }),
      );

      await player.setRate(_speed);
      await player.open(Media(playbackUrl), play: true);
      if (_disposed) {
        await _disposeRtspPlayer();
        return;
      }
      if (mounted) {
        setState(() => _statusText = 'Playing (RTSP)');
      }
    } catch (err) {
      await _disposeRtspPlayer();
      if (mounted) setState(() => _statusText = 'Playback error: $err');
    }
  }

  Future<void> _startSdkPlayback({
    HikvisionRecording? rec,
    int positionPercent = 0,
  }) async {
    final worker = HikvisionSdkStreamWorker(
      channel: rec?.channel ?? _selectedChannel,
      config: widget.controller.config,
      playbackMode: true,
      recordingName: rec?.name ?? '',
      startTime: rec?.startTime ?? _formatDvrTime(_startDate),
      endTime: rec?.endTime ?? _formatDvrTime(_endDate),
      streamType: rec?.streamType ?? 0,
      playbackPositionPercent: positionPercent.clamp(0, 99),
      playbackSpeedSteps: _speedToSdkSteps[_speed] ?? 0,
      onFrame: (_, img, _, _) {
        if (!mounted) {
          img.dispose();
          return;
        }
        setState(() {
          _sdkFrame?.dispose();
          _sdkFrame = img;
        });
      },
      onStatus: (_, status, _) {
        if (mounted) setState(() => _statusText = status);
      },
      onFps: (_, _) {},
      onLog: widget.controller.appendLog,
      onPlaybackProgress: (pct) {
        if (mounted) setState(() => _sdkProgressPercent = pct);
      },
      onPlaybackOsdTime: (osd) {
        if (mounted) setState(() => _osdTime = osd);
      },
      onPlaybackFinished: (_, msg) {
        if (mounted) {
          setState(() {
            _statusText = msg;
            _sdkWorker = null;
          });
        }
      },
    )..targetFps = 30;

    setState(() {
      _sdkWorker = worker;
      _paused = false;
      _sdkProgressPercent = positionPercent;
      _osdTime = '';
    });
    worker.start();
  }

  Future<void> _disposeRtspPlayer() async {
    for (final sub in _rtspSubs) {
      await sub.cancel();
    }
    _rtspSubs.clear();
    final player = _rtspPlayer;
    _rtspPlayer = null;
    _rtspVideoController = null;
    if (player != null) {
      await player.dispose();
    }
  }

  Future<void> _stopPlayback() async {
    await _disposeRtspPlayer();
    final worker = _sdkWorker;
    _sdkWorker = null;
    if (worker != null) {
      await worker.stop();
    }
    if (mounted) {
      setState(() {
        _paused = false;
      });
    }
  }

  Future<void> _togglePause() async {
    if (_rtspPlayer != null) {
      setState(() => _paused = !_paused);
      if (_paused) {
        await _rtspPlayer!.pause();
      } else {
        await _rtspPlayer!.play();
      }
    } else if (_sdkWorker != null) {
      setState(() {
        _paused = !_paused;
        _sdkWorker?.paused = _paused;
      });
    }
  }

  Future<void> _setSpeed(double nextSpeed) async {
    setState(() => _speed = nextSpeed);
    if (_rtspPlayer != null) {
      await _rtspPlayer!.setRate(nextSpeed);
    } else if (_sdkWorker != null) {
      await _startPlayback(sdkPositionPercent: _sdkProgressPercent);
    }
  }

  Future<void> _savePlaybackSnapshot() async {
    try {
      if (_rtspPlayer != null) {
        final bytes = await _rtspPlayer!.screenshot(format: 'image/jpeg');
        if (bytes == null || bytes.isEmpty) {
          widget.controller.showToast('No playback frame available yet.');
          return;
        }
        final path = await SnapshotSaver.saveImageBytes(
          channel: _selectedChannel,
          bytes: bytes,
          extension: 'jpg',
          overrideDirectory: widget.controller.snapshotDirectoryOverride,
        );
        widget.controller.showToast('Saved playback snapshot: $path');
      } else if (_sdkFrame != null) {
        final bytes = await SnapshotSaver.encodeUiImageAsPng(_sdkFrame!);
        if (bytes == null) return;
        final path = await SnapshotSaver.saveImageBytes(
          channel: _selectedChannel,
          bytes: bytes,
          extension: 'png',
          width: _sdkFrame!.width,
          height: _sdkFrame!.height,
          overrideDirectory: widget.controller.snapshotDirectoryOverride,
        );
        widget.controller.showToast('Saved playback snapshot: $path');
      }
    } catch (err) {
      widget.controller.showToast('Snapshot failed: $err');
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dialogWidth = math.min(size.width * 0.94, 1080.0);
    final dialogHeight = math.min(size.height * 0.88, 760.0);
    final isNarrow = dialogWidth < 720;

    final double sliderValue;
    final double sliderMax;
    final String timelineLabel;
    if (_rtspPlayer != null && _rtspDuration.inSeconds > 0) {
      sliderMax = _rtspDuration.inSeconds.toDouble();
      sliderValue = _rtspPosition.inSeconds.toDouble().clamp(0, sliderMax);
      timelineLabel =
          '${_formatDuration(_rtspPosition)} / ${_formatDuration(_rtspDuration)}';
    } else if (_sdkWorker != null) {
      sliderMax = 100;
      sliderValue = _sdkProgressPercent.toDouble().clamp(0, 100);
      timelineLabel = '$_sdkProgressPercent%';
    } else {
      sliderMax = 100;
      sliderValue = 0;
      timelineLabel = '00:00';
    }

    final segmentList = Material(
      color: HikColors.background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: HikColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: _recordings.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Search to list recorded segments from the DVR.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: HikColors.textMuted, fontSize: 12),
                ),
              ),
            )
          : ListView.separated(
              itemCount: _recordings.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final rec = _recordings[index];
                final selected = _selectedRecording == rec;
                return GestureDetector(
                  onDoubleTap: () {
                    setState(() => _selectedRecording = rec);
                    unawaited(_startPlayback());
                  },
                  child: ListTile(
                    dense: true,
                    selected: selected,
                    selectedTileColor: HikColors.blue.withValues(alpha: 0.25),
                    title: Text(rec.startTime, style: const TextStyle(fontSize: 12)),
                    subtitle: Text(
                      '${rec.fileTypeLabel} • ${rec.formattedSize}',
                      style: const TextStyle(fontSize: 11, color: HikColors.textMuted),
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.play_arrow, size: 18, color: HikColors.sky),
                      tooltip: 'Play segment',
                      onPressed: () {
                        setState(() => _selectedRecording = rec);
                        unawaited(_startPlayback());
                      },
                    ),
                    onTap: () => setState(() => _selectedRecording = rec),
                  ),
                );
              },
            ),
    );

    final playbackPane = Column(
      children: [
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: HikColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (_rtspVideoController != null)
                  Video(
                    controller: _rtspVideoController!,
                    controls: NoVideoControls,
                    fit: BoxFit.contain,
                    fill: Colors.black,
                  )
                else if (_sdkFrame != null)
                  RawImage(image: _sdkFrame, fit: BoxFit.contain),
                if ((_rtspVideoController == null && _sdkFrame == null) ||
                    (_rtspVideoController != null && !_rtspHasFrame) ||
                    _statusText.startsWith('Playback error') ||
                    _statusText == 'Playback finished.')
                  Center(
                    child: Container(
                      margin: const EdgeInsets.all(16),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xCC0B0E14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _statusText,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: _statusText.startsWith('Playback error')
                              ? HikColors.red
                              : HikColors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
                if (_osdTime.isNotEmpty)
                  Positioned(
                    top: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xC00B0E14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        _osdTime,
                        style: const TextStyle(
                          fontSize: 11,
                          color: HikColors.sky,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text(
              timelineLabel,
              style: const TextStyle(
                fontSize: 11,
                color: HikColors.textSecondary,
                fontFamily: 'monospace',
              ),
            ),
            Expanded(
              child: Slider(
                value: sliderValue,
                min: 0,
                max: sliderMax,
                onChangeStart: _isPlaying
                    ? (_) => setState(() => _isScrubbing = true)
                    : null,
                onChanged: _isPlaying
                    ? (v) {
                        if (_sdkWorker != null) {
                          setState(() => _sdkProgressPercent = v.round());
                        } else if (_rtspPlayer != null) {
                          setState(() => _rtspPosition = Duration(seconds: v.round()));
                        }
                      }
                    : null,
                onChangeEnd: _isPlaying
                    ? (v) {
                        setState(() => _isScrubbing = false);
                        if (_rtspPlayer != null) {
                          unawaited(_rtspPlayer!.seek(Duration(seconds: v.round())));
                        } else if (_sdkWorker != null) {
                          unawaited(_startPlayback(sdkPositionPercent: v.round()));
                        }
                      }
                    : null,
              ),
            ),
          ],
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: () => _startPlayback(),
              icon: const Icon(Icons.play_arrow, size: 18),
              label: const Text('Play'),
            ),
            OutlinedButton.icon(
              onPressed: _isPlaying ? _togglePause : null,
              icon: Icon(_paused ? Icons.play_arrow : Icons.pause, size: 18),
              label: Text(_paused ? 'Resume' : 'Pause'),
            ),
            OutlinedButton.icon(
              onPressed: _isPlaying ? _stopPlayback : null,
              icon: const Icon(Icons.stop, size: 18),
              label: const Text('Stop'),
            ),
            Tooltip(
              message: 'Playback speed',
              child: DropdownButton<double>(
                value: _speed,
                isDense: true,
                items: const [0.25, 0.5, 1.0, 2.0, 4.0]
                    .map((s) => DropdownMenuItem(value: s, child: Text('${s}x')))
                    .toList(),
                onChanged: (v) {
                  if (v != null) unawaited(_setSpeed(v));
                },
              ),
            ),
            OutlinedButton.icon(
              onPressed: _isPlaying ? _savePlaybackSnapshot : null,
              icon: const Icon(Icons.camera_alt, size: 16),
              label: const Text('Snapshot'),
            ),
          ],
        ),
      ],
    );

    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.history, color: HikColors.sky),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'DVR Recordings Playback',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Close recordings',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DropdownButton<int>(
                    value: _selectedChannel,
                    isDense: true,
                    items: [
                      for (final ch in widget.controller.config.channels)
                        DropdownMenuItem(value: ch, child: Text('Cam $ch')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _selectedChannel = v);
                    },
                  ),
                  if (Platform.isLinux)
                    Tooltip(
                      message: 'Recording source',
                      child: DropdownButton<RecordingSource>(
                        value: _searchMode,
                        isDense: true,
                        items: const [
                          DropdownMenuItem(
                            value: RecordingSource.isapi,
                            child: Text('ISAPI / RTSP'),
                          ),
                          DropdownMenuItem(
                            value: RecordingSource.sdk,
                            child: Text('Hikvision SDK'),
                          ),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _searchMode = v);
                        },
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: () => _pickDateTime(isStart: true),
                    icon: const Icon(Icons.calendar_today, size: 14),
                    label: Text('From: ${_formatDvrTime(_startDate)}'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _pickDateTime(isStart: false),
                    icon: const Icon(Icons.calendar_today, size: 14),
                    label: Text('To: ${_formatDvrTime(_endDate)}'),
                  ),
                  FilledButton.icon(
                    onPressed: _searching ? null : _search,
                    icon: _searching
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.search, size: 16),
                    label: const Text('Search'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: isNarrow
                    ? LayoutBuilder(
                        builder: (context, constraints) {
                          if (constraints.maxHeight < 280) {
                            return SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  SizedBox(height: 90, child: segmentList),
                                  const SizedBox(height: 8),
                                  SizedBox(height: 240, child: playbackPane),
                                ],
                              ),
                            );
                          }
                          return Column(
                            children: [
                              SizedBox(height: 96, child: segmentList),
                              const SizedBox(height: 8),
                              Expanded(child: playbackPane),
                            ],
                          );
                        },
                      )
                    : Row(
                        children: [
                          SizedBox(width: 280, child: segmentList),
                          const SizedBox(width: 12),
                          Expanded(child: playbackPane),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
