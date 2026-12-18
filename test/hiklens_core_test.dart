import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiklens/models/dvr_config.dart';
import 'package:hiklens/models/hikvision_recording.dart';
import 'package:hiklens/services/alert_stream_client.dart';
import 'package:hiklens/services/digest_http_client.dart';
import 'package:hiklens/services/http_snapshot_worker.dart';
import 'package:hiklens/services/settings_repository.dart';
import 'package:hiklens/services/steam_deck_service.dart';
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
      expect(callCount, 2); // 401 challenge + authenticated retry

      final res2 = await client.get(uri);
      expect(res2.statusCode, 200);
      expect(callCount, 3); // preemptive auth, no second 401!
      client.close();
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
      // Minimal JPEG SOI + SOF0 marker with 1920x1080 dimensions
      final syntheticJpeg = Uint8List.fromList([
        0xFF, 0xD8, // SOI
        0xFF, 0xC0, // SOF0
        0x00, 0x11, // length = 17
        0x08, // precision
        0x04, 0x38, // height = 1080
        0x07, 0x80, // width = 1920
        0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01,
        0xFF, 0xD9, // EOI
      ]);
      expect(HttpSnapshotWorker.parseJpegDimensions(syntheticJpeg), (1920, 1080));
    });
  });

  group('SteamDeckService & Gamepad decoding', () {
    test('round-trips Steam binary shortcuts.vdf', () {
      final original = <Map<String, Object>>[
        {
          'appid': SteamDeckService.computeSteamShortcutAppId('"/usr/bin/hiklens"', 'HikLens'),
          'AppName': 'HikLens',
          'Exe': '"/usr/bin/hiklens"',
          'StartDir': '"/usr/bin"',
          'LaunchOptions': '--steam-deck',
          'IsHidden': 0,
          'tags': <String, Object>{'0': 'Security', '1': 'CCTV'},
        },
      ];
      final encoded = SteamDeckService.dumpShortcutsVdf(original);
      final decoded = SteamDeckService.parseShortcutsVdf(encoded);
      expect(decoded, hasLength(1));
      expect(decoded.first['AppName'], 'HikLens');
      expect(decoded.first['LaunchOptions'], '--steam-deck');
      expect((decoded.first['tags'] as Map)['0'], 'Security');
    });

    test('detects Steam Deck & Gaming Mode from environment overrides', () {
      expect(
        SteamDeckService.isSteamDeckHardware(env: {'SteamDeck': '1'}),
        isTrue,
      );
      expect(
        SteamDeckService.isSteamGamingMode(env: {'STEAM_GAMEPADUI': '1'}),
        isTrue,
      );
      expect(
        SteamDeckService.isSteamGamingMode(env: {'HIKVISION_STEAM_GAMING_MODE': '0'}),
        isFalse,
      );
    });

    test('decodes Linux js_event button and D-pad packets', () {
      final reader = LinuxGamepadReader(onAction: (_) {}, onConnected: (_) {});
      Uint8List makeEvent(int value, int type, int number) {
        final bd = ByteData(8)
          ..setUint32(0, 100, Endian.little)
          ..setInt16(4, value, Endian.little)
          ..setUint8(6, type)
          ..setUint8(7, number);
        return bd.buffer.asUint8List();
      }

      expect(reader.decodeEvent(makeEvent(1, 0x01, 0)), 'activate');
      expect(reader.decodeEvent(makeEvent(1, 0x01, 2)), 'snapshot');
      expect(reader.decodeEvent(makeEvent(-32767, 0x02, 6)), 'dpad_left');
      expect(reader.decodeEvent(makeEvent(0, 0x02, 6)), isNull);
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
    });
  });
}
