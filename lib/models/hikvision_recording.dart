class HikvisionRecording {
  const HikvisionRecording({
    required this.name,
    required this.channel,
    required this.startTime,
    required this.endTime,
    this.sizeBytes = 0,
    this.fileType = 0,
    this.locked = false,
    this.streamType = 0,
    this.playbackUri = '',
    this.source = RecordingSource.isapi,
  });

  final String name;
  final int channel;
  final String startTime;
  final String endTime;
  final int sizeBytes;
  final int fileType;
  final bool locked;
  final int streamType;
  final String playbackUri;
  final RecordingSource source;

  String get fileTypeLabel => recordingFileTypeLabel(fileType);

  String get formattedSize {
    if (sizeBytes <= 0) return '—';
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    }
    if (sizeBytes < 1024 * 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(sizeBytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  factory HikvisionRecording.fromJson(
    Map<String, dynamic> json, {
    required int fallbackChannel,
  }) {
    return HikvisionRecording(
      name: (json['name'] ?? '').toString(),
      channel: (json['channel'] as num?)?.toInt() ?? fallbackChannel,
      startTime: (json['start_time'] ?? '').toString(),
      endTime: (json['end_time'] ?? '').toString(),
      sizeBytes: mathMaxZero((json['size_bytes'] as num?)?.toInt() ?? 0),
      fileType: (json['file_type'] as num?)?.toInt() ?? 0,
      locked: json['locked'] == true,
      streamType: (json['stream_type'] as num?)?.toInt() ?? 0,
      source: RecordingSource.sdk,
    );
  }
}

enum RecordingSource {
  isapi,
  sdk,
}

int mathMaxZero(int value) => value < 0 ? 0 : value;

const Map<int, String> _recordingFileTypes = {
  0: 'Scheduled',
  1: 'Motion',
  2: 'Alarm',
  3: 'Motion | Alarm',
  4: 'Motion & Alarm',
  5: 'Command',
  6: 'Manual',
  7: 'VCA',
  9: 'VCA',
  10: 'PIR',
  11: 'Wireless',
  12: 'Emergency',
};

String recordingFileTypeLabel(int fileType) {
  return _recordingFileTypes[fileType] ?? 'Type $fileType';
}
