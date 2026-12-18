import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../models/hikvision_recording.dart';
import '../services/hikvision_sdk_service.dart';
import '../services/snapshot_saver.dart';
import '../state/hiklens_controller.dart';
import '../theme/hiklens_theme.dart';

/// DVR Recordings Search & Playback dialog (via optional Linux Hikvision SDK).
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
  static final Map<double, int> _speedToSteps = {
    0.25: -2,
    0.5: -1,
    1.0: 0,
    2.0: 1,
    4.0: 2,
  };

  late int _selectedChannel;
  late DateTime _startDate;
  late DateTime _endDate;

  bool _searching = false;
  String _statusText = 'Choose channel & time range, then click Search.';
  List<HikvisionRecording> _recordings = [];
  HikvisionRecording? _selectedRecording;

  HikvisionSdkStreamWorker? _playbackWorker;
  ui.Image? _currentFrame;
  int _progressPercent = 0;
  String _osdTime = '';
  double _speed = 1.0;
  bool _paused = false;

  @override
  void initState() {
    super.initState();
    _selectedChannel = widget.initialChannel;
    final now = DateTime.now();
    _endDate = now;
    _startDate = now.subtract(const Duration(hours: 24));
  }

  @override
  void dispose() {
    unawaited(_playbackWorker?.stop());
    _currentFrame?.dispose();
    super.dispose();
  }

  String _formatDvrTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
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
    setState(() {
      _searching = true;
      _statusText = 'Searching DVR recordings for Cam $_selectedChannel…';
    });
    try {
      final results = await HikvisionSdkService.listRecordings(
        config: widget.controller.config,
        channel: _selectedChannel,
        startTime: _formatDvrTime(_startDate),
        endTime: _formatDvrTime(_endDate),
      );
      if (!mounted) return;
      setState(() {
        _recordings = results;
        _selectedRecording = results.isNotEmpty ? results.first : null;
        _statusText = results.isEmpty
            ? 'No recordings found in this range.'
            : 'Found ${results.length} recording segment${results.length == 1 ? '' : 's'}.';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _statusText = '$err';
      });
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _startPlayback({int positionPercent = 0}) async {
    await _stopPlayback();
    final rec = _selectedRecording;
    final worker = HikvisionSdkStreamWorker(
      channel: rec?.channel ?? _selectedChannel,
      config: widget.controller.config,
      playbackMode: true,
      recordingName: rec?.name ?? '',
      startTime: rec?.startTime ?? _formatDvrTime(_startDate),
      endTime: rec?.endTime ?? _formatDvrTime(_endDate),
      streamType: rec?.streamType ?? 0,
      playbackPositionPercent: positionPercent.clamp(0, 99),
      playbackSpeedSteps: _speedToSteps[_speed] ?? 0,
      onFrame: (_, img, _, _) {
        if (!mounted) {
          img.dispose();
          return;
        }
        setState(() {
          _currentFrame?.dispose();
          _currentFrame = img;
        });
      },
      onStatus: (_, status, _) {
        if (mounted) setState(() => _statusText = status);
      },
      onFps: (_, _) {},
      onLog: widget.controller.appendLog,
      onPlaybackProgress: (pct) {
        if (mounted) setState(() => _progressPercent = pct);
      },
      onPlaybackOsdTime: (osd) {
        if (mounted) setState(() => _osdTime = osd);
      },
      onPlaybackFinished: (_, msg) {
        if (mounted) {
          setState(() {
            _statusText = msg;
            _playbackWorker = null;
          });
        }
      },
    )..targetFps = 30;

    setState(() {
      _playbackWorker = worker;
      _paused = false;
      _progressPercent = positionPercent;
      _osdTime = '';
    });
    worker.start();
  }

  Future<void> _stopPlayback() async {
    final worker = _playbackWorker;
    _playbackWorker = null;
    if (worker != null) {
      await worker.stop();
    }
    if (mounted) setState(() {});
  }

  Future<void> _savePlaybackSnapshot() async {
    final img = _currentFrame;
    if (img == null) return;
    final bytes = await SnapshotSaver.encodeUiImageAsPng(img);
    if (bytes == null) return;
    final path = await SnapshotSaver.saveImageBytes(
      channel: _selectedChannel,
      bytes: bytes,
      extension: 'png',
      width: img.width,
      height: img.height,
      configuredDirectory: widget.controller.settings.artifactDirectory,
    );
    widget.controller.showToast('Saved playback snapshot: $path');
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      child: SizedBox(
        width: (size.width * 0.85).clamp(480, 1080),
        height: (size.height * 0.82).clamp(460, 760),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.history, color: HikColors.sky),
                  const SizedBox(width: 8),
                  const Text(
                    'DVR Recordings Playback',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DropdownButton<int>(
                    value: _selectedChannel,
                    items: [
                      for (final ch in widget.controller.config.channels)
                        DropdownMenuItem(value: ch, child: Text('Cam $ch')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _selectedChannel = v);
                    },
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _pickDateTime(isStart: true),
                    icon: const Icon(Icons.calendar_today, size: 15),
                    label: Text('From: ${_formatDvrTime(_startDate)}'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _pickDateTime(isStart: false),
                    icon: const Icon(Icons.calendar_today, size: 15),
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
              const SizedBox(height: 10),
              Expanded(
                child: Row(
                  children: [
                    // Segment list
                    SizedBox(
                      width: 280,
                      child: Container(
                        decoration: BoxDecoration(
                          color: HikColors.background,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: HikColors.border),
                        ),
                        child: _recordings.isEmpty
                            ? const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(12),
                                  child: Text(
                                    'Search to list recorded segments from the DVR.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: HikColors.textMuted,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              )
                            : ListView.separated(
                                itemCount: _recordings.length,
                                separatorBuilder: (_, _) =>
                                    const Divider(height: 1),
                                itemBuilder: (context, index) {
                                  final rec = _recordings[index];
                                  final selected = _selectedRecording == rec;
                                  return ListTile(
                                    dense: true,
                                    selected: selected,
                                    selectedTileColor:
                                        HikColors.blue.withValues(alpha: 0.25),
                                    title: Text(
                                      rec.startTime,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    subtitle: Text(
                                      '${rec.fileTypeLabel} • ${rec.formattedSize}',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: HikColors.textMuted,
                                      ),
                                    ),
                                    onTap: () =>
                                        setState(() => _selectedRecording = rec),
                                    onLongPress: () {
                                      setState(() => _selectedRecording = rec);
                                      unawaited(_startPlayback());
                                    },
                                  );
                                },
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    // Playback viewport
                    Expanded(
                      child: Column(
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
                                  if (_currentFrame != null)
                                    RawImage(
                                      image: _currentFrame,
                                      fit: BoxFit.contain,
                                    )
                                  else
                                    Center(
                                      child: Text(
                                        _statusText,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          color: HikColors.textSecondary,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  if (_osdTime.isNotEmpty)
                                    Positioned(
                                      top: 8,
                                      left: 8,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0xC00B0E14),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          _osdTime,
                                          style: const TextStyle(
                                            fontSize: 12,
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
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Text(
                                '$_progressPercent%',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: HikColors.textSecondary,
                                ),
                              ),
                              Expanded(
                                child: Slider(
                                  value: _progressPercent.toDouble().clamp(0, 100),
                                  min: 0,
                                  max: 100,
                                  onChanged: (v) =>
                                      setState(() => _progressPercent = v.round()),
                                  onChangeEnd: (v) {
                                    if (_playbackWorker != null) {
                                      unawaited(
                                        _startPlayback(positionPercent: v.round()),
                                      );
                                    }
                                  },
                                ),
                              ),
                            ],
                          ),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilledButton.icon(
                                onPressed: () => _startPlayback(
                                  positionPercent: _progressPercent < 99
                                      ? _progressPercent
                                      : 0,
                                ),
                                icon: const Icon(Icons.play_arrow, size: 18),
                                label: const Text('Play'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _playbackWorker == null
                                    ? null
                                    : () {
                                        setState(() {
                                          _paused = !_paused;
                                          _playbackWorker?.paused = _paused;
                                        });
                                      },
                                icon: Icon(
                                  _paused ? Icons.play_arrow : Icons.pause,
                                  size: 18,
                                ),
                                label: Text(_paused ? 'Resume' : 'Pause'),
                              ),
                              OutlinedButton.icon(
                                onPressed:
                                    _playbackWorker == null ? null : _stopPlayback,
                                icon: const Icon(Icons.stop, size: 18),
                                label: const Text('Stop'),
                              ),
                              DropdownButton<double>(
                                value: _speed,
                                items: const [0.25, 0.5, 1.0, 2.0, 4.0]
                                    .map(
                                      (s) => DropdownMenuItem(
                                        value: s,
                                        child: Text('${s}x'),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (v) {
                                  if (v == null) return;
                                  setState(() => _speed = v);
                                  if (_playbackWorker != null) {
                                    unawaited(
                                      _startPlayback(
                                        positionPercent: _progressPercent,
                                      ),
                                    );
                                  }
                                },
                              ),
                              OutlinedButton.icon(
                                onPressed: _currentFrame == null
                                    ? null
                                    : _savePlaybackSnapshot,
                                icon: const Icon(Icons.camera_alt, size: 16),
                                label: const Text('Snapshot'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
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
