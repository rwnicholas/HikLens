import 'dart:math';

import 'package:http/http.dart' as http;

import '../models/dvr_config.dart';
import '../models/hikvision_recording.dart';
import 'digest_http_client.dart';

/// Cross-platform Hikvision ISAPI DVR recording search (`/ISAPI/ContentMgmt/search`).
/// Works identically on Windows, Linux, Android, and iOS with zero vendor SDKs.
class IsapiRecordingsService {
  static final RegExp _matchItemRegex = RegExp(
    r'<searchMatchItem\b[^>]*>([\s\S]*?)</searchMatchItem>',
    caseSensitive: false,
  );
  static final Random _random = Random.secure();

  static String _tagValue(String xml, String tag) {
    final re = RegExp(
      '<$tag\\b[^>]*>([\\s\\S]*?)</$tag>',
      caseSensitive: false,
    );
    final match = re.firstMatch(xml);
    return match?.group(1)?.trim() ?? '';
  }

  static String _unescapeXml(String value) {
    return value
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'");
  }

  /// Generates a valid RFC 4122 v4 UUID required by strict Hikvision ISAPI firmware.
  static String generateUuidV4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    String hex(int b) => b.toRadixString(16).padLeft(2, '0').toUpperCase();
    final h = bytes.map(hex).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-'
        '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}';
  }

  static String formatIsapiUtcTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)}T'
        '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}Z';
  }

  static String formatCompactTrackTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}${two(dt.month)}${two(dt.day)}T'
        '${two(dt.hour)}${two(dt.minute)}${two(dt.second)}Z';
  }

  static String buildSearchRequestXml({
    required int channel,
    required DateTime startTime,
    required DateTime endTime,
    String? searchId,
    int maxResults = 40,
    int searchResultPosition = 0,
    bool includeMetadataList = true,
  }) {
    final trackId = '${channel}01';
    final id = searchId ?? generateUuidV4();
    final metadataBlock = includeMetadataList
        ? '''
  <metadataList>
    <metadataDescriptor>//recordType.meta.std-cgi.com</metadataDescriptor>
  </metadataList>'''
        : '';
    return '''<?xml version="1.0" encoding="utf-8"?>
<CMSearchDescription>
  <searchID>$id</searchID>
  <trackIDList>
    <trackID>$trackId</trackID>
  </trackIDList>
  <timeSpanList>
    <timeSpan>
      <startTime>${formatIsapiUtcTime(startTime)}</startTime>
      <endTime>${formatIsapiUtcTime(endTime)}</endTime>
    </timeSpan>
  </timeSpanList>
  <maxResults>$maxResults</maxResults>
  <searchResultPosition>$searchResultPosition</searchResultPosition>$metadataBlock
</CMSearchDescription>''';
  }

  static List<HikvisionRecording> parseSearchResponseXml(
    String xml, {
    required DvrConfig config,
    required int channel,
  }) {
    final results = <HikvisionRecording>[];
    for (final match in _matchItemRegex.allMatches(xml)) {
      final item = match.group(1) ?? '';
      final rawStart = _tagValue(item, 'startTime');
      final rawEnd = _tagValue(item, 'endTime');
      final rawUri = _unescapeXml(_tagValue(item, 'playbackURI'));
      final rawMeta = _tagValue(item, 'metadataDescriptor').toLowerCase();

      int sizeBytes = 0;
      final sizeMatch = RegExp(r'[?&]size=(\d+)').firstMatch(rawUri);
      if (sizeMatch != null) {
        sizeBytes = int.tryParse(sizeMatch.group(1)!) ?? 0;
      }

      String name = '';
      final nameMatch = RegExp(r'[?&]name=([^&]+)').firstMatch(rawUri);
      if (nameMatch != null) {
        name = Uri.decodeComponent(nameMatch.group(1)!);
      }
      if (name.isEmpty) {
        name = 'ch${channel}_$rawStart';
      }

      final fileType = rawMeta.contains('motion')
          ? 1
          : rawMeta.contains('alarm')
              ? 2
              : rawMeta.contains('manual')
                  ? 6
                  : 0;

      final playbackRtsp = buildAuthenticatedPlaybackUrl(
        config: config,
        channel: channel,
        rawPlaybackUri: rawUri,
        startTimeText: rawStart,
        endTimeText: rawEnd,
      );

      results.add(
        HikvisionRecording(
          name: name,
          channel: channel,
          startTime: rawStart.replaceAll('T', ' ').replaceAll('Z', ''),
          endTime: rawEnd.replaceAll('T', ' ').replaceAll('Z', ''),
          sizeBytes: sizeBytes,
          fileType: fileType,
          playbackUri: playbackRtsp,
          source: RecordingSource.isapi,
        ),
      );
    }
    return results;
  }

  /// Injects DVR credentials and normalized host/port into the DVR's returned
  /// `playbackURI` (or synthesizes `/Streaming/tracks/{ch}01?starttime=...`).
  static String buildAuthenticatedPlaybackUrl({
    required DvrConfig config,
    required int channel,
    String rawPlaybackUri = '',
    String startTimeText = '',
    String endTimeText = '',
  }) {
    final creds = (config.username.isNotEmpty || config.password.isNotEmpty)
        ? '${Uri.encodeComponent(config.username)}:${Uri.encodeComponent(config.password)}@'
        : '';

    if (rawPlaybackUri.isNotEmpty) {
      final parsed = Uri.tryParse(rawPlaybackUri);
      if (parsed != null && parsed.scheme.toLowerCase() == 'rtsp') {
        final path = parsed.path.isEmpty ? '/Streaming/tracks/${channel}01' : parsed.path;
        final query = parsed.hasQuery ? '?${parsed.query}' : '';
        return 'rtsp://$creds${config.formattedHost}:${config.rtspPort}$path$query';
      }
    }

    String compact(String iso) =>
        iso.trim().replaceAll('-', '').replaceAll(':', '').replaceAll(' ', 'T');
    final start = compact(startTimeText);
    final end = compact(endTimeText);
    final query = (start.isNotEmpty && end.isNotEmpty)
        ? '?starttime=${start.endsWith('Z') ? start : '${start}Z'}&endtime=${end.endsWith('Z') ? end : '${end}Z'}'
        : '';
    return 'rtsp://$creds${config.formattedHost}:${config.rtspPort}/Streaming/tracks/${channel}01$query';
  }

  static Future<List<HikvisionRecording>> searchRecordings({
    required DvrConfig config,
    required int channel,
    required DateTime startTime,
    required DateTime endTime,
    int maxPages = 5,
    http.Client? innerClient,
  }) async {
    if (!startTime.isBefore(endTime)) {
      throw ArgumentError('Start time must be earlier than end time.');
    }

    final client = DigestHttpClient(
      username: config.username,
      password: config.password,
      innerClient: innerClient,
    );
    try {
      final uri = Uri.parse(
        'http://${config.formattedHost}:${config.httpPort}/ISAPI/ContentMgmt/search',
      );
      final searchId = generateUuidV4();
      final allResults = <HikvisionRecording>[];
      var position = 0;
      var includeMetadata = true;

      for (var page = 0; page < maxPages; page++) {
        var body = buildSearchRequestXml(
          channel: channel,
          startTime: startTime,
          endTime: endTime,
          searchId: searchId,
          searchResultPosition: position,
          includeMetadataList: includeMetadata,
        );
        var response = await client.post(
          uri,
          body: body,
          timeout: const Duration(seconds: 20),
        );

        // Retry once without <metadataList> for older firmware returning HTTP 400.
        if (response.statusCode == 400 && includeMetadata && page == 0) {
          includeMetadata = false;
          body = buildSearchRequestXml(
            channel: channel,
            startTime: startTime,
            endTime: endTime,
            searchId: searchId,
            searchResultPosition: position,
            includeMetadataList: false,
          );
          response = await client.post(
            uri,
            body: body,
            timeout: const Duration(seconds: 20),
          );
        }

        if (response.statusCode != 200) {
          throw Exception(
            'ISAPI recording search failed (HTTP ${response.statusCode}). '
            'Check DVR credentials and ISAPI permissions.',
          );
        }

        final pageItems = parseSearchResponseXml(
          response.body,
          config: config,
          channel: channel,
        );
        allResults.addAll(pageItems);

        final statusStr = _tagValue(response.body, 'responseStatusStrg').toUpperCase();
        final numMatches = int.tryParse(_tagValue(response.body, 'numOfMatches')) ??
            pageItems.length;
        if (statusStr != 'MORE' || pageItems.isEmpty || numMatches <= 0) {
          break;
        }
        position += numMatches;
      }

      return allResults;
    } finally {
      client.close();
    }
  }
}
