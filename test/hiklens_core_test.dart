import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiklens/models/dvr_config.dart';
import 'package:hiklens/models/hikvision_recording.dart';
import 'package:hiklens/services/alert_stream_client.dart';
import 'package:hiklens/services/cancellable_delay.dart';
import 'package:hiklens/services/digest_http_client.dart';
import 'package:hiklens/services/http_snapshot_worker.dart';
import 'package:hiklens/services/isapi_recordings_service.dart';
import 'package:hiklens/services/settings_repository.dart';
import 'package:hiklens/services/video_recorder.dart';
import 'package:hiklens/state/hiklens_controller.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('DvrConfig & Grid helpers', () {
    test('builds snapshot, RTSP, and alert URLs accurately', () {
      const cfg = DvrConfig(
        ip: '192.168.1.50',
        httpPort: 8080,
        rtspPort: 554,
        username: 'admin',
        password: 'p@ss:word/1',
        channels: [1, 2, 3, 4],
      );

      expect(cfg.isConfigured, isTrue);
      expect(
        cfg.snapshotUrl(2, maxResolution: true),
        'http://192.168.1.50:8080/ISAPI/Streaming/channels/201/picture?videoResolutionWidth=1920&videoResolutionHeight=1080',
      );
      expect(
        cfg.snapshotUrl(2, maxResolution: false),
        'http://192.168.1.50:8080/ISAPI/Streaming/channels/201/picture',
      );
      expect(
        cfg.rtspUrl(1, stream: 2),
        'rtsp://admin:p%40ss%3Aword%2F1@192.168.1.50:554/Streaming/Channels/102',
      );
      expect(
        cfg.alertUrl(),
        'http://192.168.1.50:8080/ISAPI/Event/notification/alertStream',
      );
    });

    test('validates channel list parsing', () {
      expect(DvrConfig.parseChannels('1, 2, 3, 4'), [1, 2, 3, 4]);
      expect(DvrConfig.parseChannels(''), isNull);
      expect(DvrConfig.parseChannels('1,2,2'), isNull);
      expect(DvrConfig.parseChannels('0,1'), isNull);
      expect(DvrConfig.parseChannels('a,b'), isNull);
    });

    test('computes effective resolution & stream indices', () {
      expect(effectiveMaxResolution(QualityMode.auto, isFocused: false), isFalse);
      expect(effectiveMaxResolution(QualityMode.auto, isFocused: true), isTrue);
      expect(effectiveRtspStream(QualityMode.auto, isFocused: false), 2);
      expect(effectiveRtspStream(QualityMode.auto, isFocused: true), 1);
      expect(effectiveSdkStreamType(QualityMode.max, isFocused: false), 0);
      expect(effectiveSdkStreamType(QualityMode.standard, isFocused: true), 1);
      expect(cameraGridColumns(4, isWide: true), 2);
      expect(cameraGridColumns(2, isWide: false), 1);
    });
  });

  group('DigestHttpClient (RFC 2617)', () {
    test('parses Digest challenge and generates valid MD5 auth header', () {
      const header =
          'Digest qop="auth", realm="IP Camera(12345)", nonce="abcdef123456", stale="FALSE", opaque="op123"';
      final challenge = DigestHttpClient.parseDigestChallenge(header);
      expect(challenge, isNotNull);
      expect(challenge!.realm, 'IP Camera(12345)');
      expect(challenge.nonce, 'abcdef123456');
      expect(challenge.qop, 'auth');
      expect(challenge.opaque, 'op123');

      final auth = DigestHttpClient.buildDigestHeader(
        challenge: challenge,
        username: 'admin',
        password: 'secret',
        method: 'GET',
        uri: '/ISAPI/Streaming/channels/101/picture',
        nc: 1,
        cnonce: '0a4f113b',
      );
      expect(auth, startsWith('Digest '));
      expect(auth, contains('username="admin"'));
      expect(auth, contains('realm="IP Camera(12345)"'));
      expect(auth, contains('qop=auth'));
      expect(auth, contains('nc=00000001'));
      expect(auth, contains('opaque="op123"'));

      // Non-ASCII UTF-8 passwords must not throw ArgumentError.
      final utf8Auth = DigestHttpClient.buildDigestHeader(
        challenge: challenge,
        username: 'admin',
        password: 'pásswörd🔒',
        method: 'GET',
        uri: '/ISAPI/Streaming/channels/101/picture',
        nc: 2,
        cnonce: '1b2c3d4e',
      );
      expect(utf8Auth, startsWith('Digest '));
    });

    test('caches Digest nonce preemptively across subsequent GET requests', () async {
      var callCount = 0;
      final mockClient = MockClient((request) async {
        callCount++;
        final auth = request.headers['Authorization'];
        if (auth == null || !auth.startsWith('Digest ')) {
          return http.Response(
            'Unauthorized',
            401,
            headers: {
              'www-authenticate':
                  'Digest realm="Hikvision", qop="auth", nonce="n12345"',
            },
          );
        }
        return http.Response('OK', 200);
      });

      final client = DigestHttpClient(
        username: 'admin',
        password: 'password',
        innerClient: mockClient,
      );
      final uri = Uri.parse('http://192.168.1.10/ISAPI/Streaming/channels/101/picture');
      final res1 = await client.get(uri);
      expect(res1.statusCode, 200);
      expect(callCount, 2);

      final res2 = await client.get(uri);
      expect(res2.statusCode, 200);
      expect(callCount, 3);
      client.close();
    });
  });

  group('IsapiRecordingsService (Cross-platform recordings)', () {
    test('builds CMSearchDescription XML and parses CMSearchResult playback URIs', () {
      const cfg = DvrConfig(
        ip: '192.168.1.99',
        httpPort: 80,
        rtspPort: 554,
        username: 'admin',
        password: 'p@ss',
      );
      final xmlReq = IsapiRecordingsService.buildSearchRequestXml(
        channel: 2,
        startTime: DateTime(2026, 12, 18, 8, 0, 0),
        endTime: DateTime(2026, 12, 18, 9, 0, 0),
      );
      expect(xmlReq, contains('<trackID>201</trackID>'));
      expect(xmlReq, contains('<startTime>2026-12-18T08:00:00Z</startTime>'));

      const xmlResp = '''<?xml version="1.0" encoding="UTF-8"?>
<CMSearchResult>
  <matchList>
    <searchMatchItem>
      <trackID>201</trackID>
      <timeSpan>
        <startTime>2026-12-18T08:15:00Z</startTime>
        <endTime>2026-12-18T08:45:00Z</endTime>
      </timeSpan>
      <mediaSegmentDescriptor>
        <playbackURI>rtsp://192.168.1.99/Streaming/tracks/201/?starttime=20261218T081500Z&amp;endtime=20261218T084500Z&amp;name=ch02_001&amp;size=52428800</playbackURI>
      </mediaSegmentDescriptor>
      <metadataMatches>
        <metadataDescriptor>recordType.meta.hikvision.com/motion</metadataDescriptor>
      </metadataMatches>
    </searchMatchItem>
  </matchList>
</CMSearchResult>''';

      final items = IsapiRecordingsService.parseSearchResponseXml(
        xmlResp,
        config: cfg,
        channel: 2,
      );
      expect(items, hasLength(1));
      final item = items.first;
      expect(item.name, 'ch02_001');
      expect(item.fileTypeLabel, 'Motion');
      expect(item.formattedSize, '50.0 MB');
      expect(item.source, RecordingSource.isapi);
      expect(
        item.playbackUri,
        'rtsp://admin:p%40ss@192.168.1.99:554/Streaming/tracks/201/?starttime=20261218T081500Z&endtime=20261218T084500Z&name=ch02_001&size=52428800',
      );
    });

    test('generates valid UUID v4 searchID, paginates MORE pages, and retries without metadataList on HTTP 400',
        () async {
      final uuid = IsapiRecordingsService.generateUuidV4();
      expect(
        RegExp(r'^[0-9A-F]{8}-[0-9A-F]{4}-4[0-9A-F]{3}-[89AB][0-9A-F]{3}-[0-9A-F]{12}$')
            .hasMatch(uuid),
        isTrue,
      );

      const cfg = DvrConfig(ip: '192.168.1.5', username: 'admin', password: 'pw');
      expect(
        () => IsapiRecordingsService.searchRecordings(
          config: cfg,
          channel: 1,
          startTime: DateTime(2026, 12, 18, 12, 0),
          endTime: DateTime(2026, 12, 18, 11, 0),
        ),
        throwsArgumentError,
      );

      var requestNum = 0;
      final mockClient = MockClient((req) async {
        requestNum++;
        if (requestNum == 1) {
          // Simulate older firmware rejecting <metadataList> with HTTP 400.
          expect(req.body, contains('<metadataList>'));
          return http.Response('Invalid XML', 400);
        }
        if (requestNum == 2) {
          expect(req.body, isNot(contains('<metadataList>')));
          expect(req.body, contains('<searchResultPosition>0</searchResultPosition>'));
          return http.Response('''<CMSearchResult>
  <responseStatusStrg>MORE</responseStatusStrg>
  <numOfMatches>1</numOfMatches>
  <matchList>
    <searchMatchItem>
      <timeSpan><startTime>2026-12-18T08:00:00Z</startTime><endTime>2026-12-18T08:10:00Z</endTime></timeSpan>
      <mediaSegmentDescriptor><playbackURI>rtsp://192.168.1.5/Streaming/tracks/101?name=clip1&amp;size=1000</playbackURI></mediaSegmentDescriptor>
    </searchMatchItem>
  </matchList>
</CMSearchResult>''', 200);
        }
        expect(req.body, contains('<searchResultPosition>1</searchResultPosition>'));
        return http.Response('''<CMSearchResult>
  <responseStatusStrg>OK</responseStatusStrg>
  <numOfMatches>1</numOfMatches>
  <matchList>
    <searchMatchItem>
      <timeSpan><startTime>2026-12-18T08:10:00Z</startTime><endTime>2026-12-18T08:20:00Z</endTime></timeSpan>
      <mediaSegmentDescriptor><playbackURI>rtsp://192.168.1.5/Streaming/tracks/101?name=clip2&amp;size=2000</playbackURI></mediaSegmentDescriptor>
    </searchMatchItem>
  </matchList>
</CMSearchResult>''', 200);
      });

      final all = await IsapiRecordingsService.searchRecordings(
        config: cfg,
        channel: 1,
        startTime: DateTime(2026, 12, 18, 8, 0),
        endTime: DateTime(2026, 12, 18, 9, 0),
        innerClient: mockClient,
      );
      expect(all.map((e) => e.name).toList(), ['clip1', 'clip2']);
    });
  });

  group('AlertStreamClient & JPEG dimensions', () {
    test('extracts motion channel from Hikvision ISAPI XML alerts', () {
      const xmlVmd = '''
<EventNotificationAlert>
  <channelID>3</channelID>
  <eventType>VMD</eventType>
</EventNotificationAlert>''';
      const xmlVideoloss = '''
<EventNotificationAlert>
  <channelID>2</channelID>
  <eventType>videoloss</eventType>
</EventNotificationAlert>''';

      expect(AlertStreamClient.parseMotionChannel(xmlVmd), 3);
      expect(AlertStreamClient.parseMotionChannel(xmlVideoloss), isNull);
    });

    test('parses SOF0 JPEG image dimensions without decoding pixels', () {
      final syntheticJpeg = Uint8List.fromList([
        0xFF, 0xD8,
        0xFF, 0xC0,
        0x00, 0x11,
        0x08,
        0x04, 0x38, // 1080
        0x07, 0x80, // 1920
        0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01,
        0xFF, 0xD9,
      ]);
      expect(HttpSnapshotWorker.parseJpegDimensions(syntheticJpeg), (1920, 1080));
    });
  });

  group('SettingsRepository & HikvisionRecording', () {
    test('persists and reloads DVR config and viewer settings', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repo = SettingsRepository(prefs);

      const cfg = DvrConfig(
        ip: '192.168.10.20',
        httpPort: 81,
        rtspPort: 555,
        sdkPort: 8001,
        username: 'viewer',
        password: 'pw',
        channels: [1, 2, 3, 4, 5, 6],
      );
      await repo.saveDvrConfig(cfg);

      const settings = ViewerSettings(
        engine: VideoEngine.httpFast,
        qualityMode: QualityMode.max,
        targetFps: 15,
        visibleChannels: [1, 3, 5],
        eventsVisible: false,
        autoSaveOnMotion: true,
      );
      await repo.saveViewerSettings(settings);

      final loadedCfg = repo.loadDvrConfig();
      final loadedSettings = repo.loadViewerSettings(loadedCfg.channels);

      expect(loadedCfg.ip, '192.168.10.20');
      expect(loadedCfg.httpPort, 81);
      expect(loadedCfg.channels, [1, 2, 3, 4, 5, 6]);
      expect(loadedSettings.engine, VideoEngine.httpFast);
      expect(loadedSettings.qualityMode, QualityMode.max);
      expect(loadedSettings.targetFps, 15);
      expect(loadedSettings.visibleChannels, [1, 3, 5]);
      expect(loadedSettings.eventsVisible, isFalse);
      expect(loadedSettings.autoSaveOnMotion, isTrue);
    });

    test('parses HikvisionRecording JSON metadata', () {
      final rec = HikvisionRecording.fromJson(
        {
          'name': 'ch01_0000000001',
          'channel': 1,
          'start_time': '2026-12-18 08:00:00',
          'end_time': '2026-12-18 08:30:00',
          'size_bytes': 10485760,
          'file_type': 1,
          'locked': true,
        },
        fallbackChannel: 1,
      );
      expect(rec.fileTypeLabel, 'Motion');
      expect(rec.formattedSize, '10.0 MB');
      expect(rec.locked, isTrue);
      expect(rec.source, RecordingSource.sdk);
    });
  });

  group('Hardening & Edge Cases', () {
    test('brackets bare IPv6 hosts in HTTP, RTSP, and AlertStream URLs', () {
      const cfg = DvrConfig(
        ip: 'fe80::1',
        httpPort: 80,
        rtspPort: 554,
        username: 'admin',
        password: 'pw',
      );
      expect(
        cfg.snapshotUrl(1, maxResolution: false),
        'http://[fe80::1]:80/ISAPI/Streaming/channels/101/picture',
      );
      expect(
        cfg.rtspUrl(1, stream: 1),
        'rtsp://admin:pw@[fe80::1]:554/Streaming/Channels/101',
      );
      expect(
        cfg.alertUrl(),
        'http://[fe80::1]:80/ISAPI/Event/notification/alertStream',
      );
    });

    test('validates JPEG and PNG image signatures and rejects HTML/truncated data', () {
      final validJpeg = Uint8List.fromList([0xFF, 0xD8, 0x01, 0x02, 0x03, 0x04, 0xFF, 0xD9]);
      final paddedJpeg = Uint8List.fromList([0xFF, 0xD8, 0x01, 0x02, 0xFF, 0xD9, 0x00, 0x00]);
      final truncatedJpeg = Uint8List.fromList([0xFF, 0xD8, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06]);
      final validPng = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]);
      final htmlPayload = Uint8List.fromList('<html>404</html>'.codeUnits);

      expect(HttpSnapshotWorker.isValidImagePayload(validJpeg), isTrue);
      expect(HttpSnapshotWorker.isValidImagePayload(paddedJpeg), isTrue);
      expect(HttpSnapshotWorker.isValidImagePayload(truncatedJpeg), isFalse);
      expect(HttpSnapshotWorker.isValidImagePayload(validPng), isTrue);
      expect(HttpSnapshotWorker.isValidImagePayload(htmlPayload), isFalse);
    });

    test('CancellableDelay unblocks immediately on cancel', () async {
      final delay = CancellableDelay();
      final sw = Stopwatch()..start();
      final future = delay.wait(const Duration(seconds: 30));
      delay.cancel();
      await future;
      expect(sw.elapsedMilliseconds, lessThan(500));
    });

    test('cleanHostLibraryEnvironment restores LD_LIBRARY_PATH_ORIG', () {
      final env = cleanHostLibraryEnvironment({
        'LD_LIBRARY_PATH': '/tmp/.mount_Hik/usr/lib/hiklens/lib:/usr/lib',
        'LD_LIBRARY_PATH_ORIG': '/custom/host/lib',
      });
      expect(env['LD_LIBRARY_PATH'], '/custom/host/lib');

      final stripped = cleanHostLibraryEnvironment({
        'LD_LIBRARY_PATH': '/app/extra/hiklens/usr/lib:/usr/local/lib',
      });
      expect(stripped['LD_LIBRARY_PATH'], '/usr/local/lib');
    });

    test('HikLensController navigation, pause, fullscreen, foregrounding, and safe post-dispose',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final ctrl = HikLensController(SettingsRepository(prefs));

      expect(ctrl.selectedGridChannel, 1);
      ctrl.moveGridSelection(0, 1, columns: 2);
      expect(ctrl.selectedGridChannel, 2);
      ctrl.moveGridSelection(1, 0, columns: 2);
      expect(ctrl.selectedGridChannel, 4);

      ctrl.handleNavigationAction('activate', gridColumns: 2);
      expect(ctrl.focusedChannel, 4);

      ctrl.stepFocusedChannel(1);
      expect(ctrl.focusedChannel, 1);

      ctrl.togglePause();
      expect(ctrl.paused, isTrue);
      expect(ctrl.effectivePaused, isTrue);

      ctrl.togglePause();
      expect(ctrl.paused, isFalse);
      ctrl.onAppForegroundChanged(false);
      expect(ctrl.effectivePaused, isTrue);
      ctrl.onAppForegroundChanged(true);
      expect(ctrl.effectivePaused, isFalse);

      await ctrl.toggleFullscreen();
      expect(ctrl.isFullscreen, isTrue);
      await ctrl.exitFullscreenIfActive();
      expect(ctrl.isFullscreen, isFalse);

      ctrl.handleNavigationAction('back', gridColumns: 2);
      expect(ctrl.focusedChannel, isNull);

      ctrl.dispose();
      ctrl.updateRtspTileStatus(1, status: 'Online', isOnline: true);
      ctrl.appendLog(1, 'info', 'ignored after dispose');
    });
  });
}
