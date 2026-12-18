import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiklens/models/dvr_config.dart';
import 'package:hiklens/services/isapi_recordings_service.dart';
import 'package:hiklens/services/settings_repository.dart';
import 'package:hiklens/services/video_recorder.dart';
import 'package:hiklens/state/hiklens_controller.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _buildMinimalValidJpeg() {
  return Uint8List.fromList([
    0xFF, 0xD8,
    0xFF, 0xC0,
    0x00, 0x11,
    0x08,
    0x01, 0x68, // 360
    0x02, 0x80, // 640
    0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01,
    0xFF, 0xD9,
  ]);
}

void main() {
  test('end-to-end HTTP Digest snapshots, nonce rotation, ISAPI recording search, corrupt 200 rejection, AlertStream motion & auto-save',
      () async {
    final tempDir = await Directory.systemTemp.createTemp('hiklens_e2e_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final jpegBytes = _buildMinimalValidJpeg();
    var snapshotRequests = 0;
    var activeNonce = 'nonce_initial_1';

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((HttpRequest req) async {
      final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (!auth.startsWith('Digest ') || !auth.contains('nonce="$activeNonce"')) {
        req.response.statusCode = HttpStatus.unauthorized;
        req.response.headers.set(
          HttpHeaders.wwwAuthenticateHeader,
          'Digest realm="MockHikvision", qop="auth", nonce="$activeNonce", stale="TRUE"',
        );
        await req.response.close();
        return;
      }

      if (req.uri.path == '/ISAPI/ContentMgmt/search' && req.method == 'POST') {
        await req.drain<void>();
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType('application', 'xml');
        req.response.write('''<?xml version="1.0" encoding="UTF-8"?>
<CMSearchResult>
  <matchList>
    <searchMatchItem>
      <trackID>101</trackID>
      <timeSpan>
        <startTime>2026-12-18T10:00:00Z</startTime>
        <endTime>2026-12-18T10:30:00Z</endTime>
      </timeSpan>
      <mediaSegmentDescriptor>
        <playbackURI>rtsp://127.0.0.1/Streaming/tracks/101/?starttime=20261218T100000Z&amp;endtime=20261218T103000Z&amp;name=clip_01&amp;size=1048576</playbackURI>
      </mediaSegmentDescriptor>
      <metadataMatches>
        <metadataDescriptor>recordType.meta.hikvision.com/motion</metadataDescriptor>
      </metadataMatches>
    </searchMatchItem>
  </matchList>
</CMSearchResult>''');
        await req.response.close();
        return;
      }

      if (req.uri.path == '/ISAPI/Streaming/channels/101/picture') {
        snapshotRequests++;
        if (snapshotRequests == 2) {
          activeNonce = 'nonce_rotated_2';
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType('image', 'jpeg');
        req.response.add(jpegBytes);
        await req.response.close();
        return;
      }

      if (req.uri.path == '/ISAPI/Streaming/channels/201/picture') {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.html;
        req.response.write('<html><body>Camera Offline</body></html>');
        await req.response.close();
        return;
      }

      if (req.uri.path == '/ISAPI/Event/notification/alertStream') {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType('multipart', 'mixed');
        req.response.bufferOutput = false;
        req.response.add(
          utf8.encode(
            '--boundary\r\n'
            '<EventNotificationAlert>\n'
            '  <channelID>1</channelID>\n'
            '  <eventType>VMD</eventType>\n'
            '</EventNotificationAlert>\r\n',
          ),
        );
        await req.response.flush();
        await Future<void>.delayed(const Duration(seconds: 2));
        await req.response.close();
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });

    final dvrConfig = DvrConfig(
      ip: '127.0.0.1',
      httpPort: server.port,
      rtspPort: 554,
      username: 'admin',
      password: 'secret',
      channels: const [1, 2],
    );

    // 1. Verify cross-platform ISAPI recordings search over real Digest POST.
    final foundRecordings = await IsapiRecordingsService.searchRecordings(
      config: dvrConfig,
      channel: 1,
      startTime: DateTime(2026, 12, 18, 9, 0),
      endTime: DateTime(2026, 12, 18, 11, 0),
    );
    expect(foundRecordings, hasLength(1));
    expect(foundRecordings.first.name, 'clip_01');
    expect(foundRecordings.first.fileTypeLabel, 'Motion');
    expect(foundRecordings.first.playbackUri, contains('rtsp://admin:secret@127.0.0.1:554/Streaming/tracks/101/'));

    // 2. Verify live HTTP snapshots + AlertStream + auto-save via HikLensController.
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = SettingsRepository(prefs);
    await repo.saveDvrConfig(dvrConfig);
    await repo.saveViewerSettings(
      const ViewerSettings(
        engine: VideoEngine.httpFast,
        qualityMode: QualityMode.auto,
        targetFps: 10,
        visibleChannels: [1, 2],
        eventsVisible: true,
        autoSaveOnMotion: true,
      ),
    );

    final controller = HikLensController(
      repo,
      snapshotDirectoryOverride: tempDir.path,
    );

    final deadline = DateTime.now().add(const Duration(seconds: 4));
    while (DateTime.now().isBefore(deadline)) {
      final cam1 = controller.tiles[1];
      final cam2 = controller.tiles[2];
      final savedFiles = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => p.extension(f.path) == '.jpg')
          .toList();
      if (cam1 != null &&
          cam1.isOnline &&
          cam1.width == 640 &&
          cam1.height == 360 &&
          cam1.motionActive &&
          snapshotRequests >= 3 &&
          cam2 != null &&
          !cam2.isOnline &&
          cam2.status == 'Invalid image' &&
          savedFiles.isNotEmpty) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    final cam1 = controller.tiles[1]!;
    final cam2 = controller.tiles[2]!;
    expect(cam1.isOnline, isTrue);
    expect(cam1.width, 640);
    expect(cam1.height, 360);
    expect(cam1.motionActive, isTrue);
    expect(snapshotRequests, greaterThanOrEqualTo(3));

    expect(cam2.isOnline, isFalse);
    expect(cam2.jpegBytes, isNull);
    expect(cam2.status, 'Invalid image');

    final savedSnapshots = tempDir
        .listSync()
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('cam1_') && f.path.endsWith('.jpg'))
        .toList();
    expect(savedSnapshots, isNotEmpty);
    expect(savedSnapshots.first.readAsBytesSync(), jpegBytes);

    controller.dispose();
  });

  test('MediaKitVideoRecorder records a valid non-empty MP4 from H.264 + pcm_alaw stream',
      () async {
    if (!Platform.isLinux) return;
    // Only execute when both ffmpeg and libmpv are available on the test host.
    final ffmpegCheck = await Process.run('which', ['ffmpeg']);
    if (ffmpegCheck.exitCode != 0) return;
    final ldCheck = await Process.run('ldconfig', ['-p']);
    if (!ldCheck.stdout.toString().contains('libmpv.so.2')) return;

    final tempDir = await Directory.systemTemp.createTemp('hiklens_rec_e2e_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final srcStream = p.join(tempDir.path, 'hik_sim.ts');
    final gen = await Process.run('ffmpeg', [
      '-y',
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc=duration=4:size=640x360:rate=15',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:duration=4',
      '-c:v',
      'libx264',
      '-pix_fmt',
      'yuv420p',
      '-g',
      '15',
      '-c:a',
      'pcm_alaw',
      '-ar',
      '8000',
      '-ac',
      '1',
      '-f',
      'mpegts',
      srcStream,
    ]);
    expect(gen.exitCode, 0, reason: gen.stderr.toString());

    MediaKit.ensureInitialized();
    final recorder = MediaKitVideoRecorder();
    await recorder.startRtspRecording(
      channel: 1,
      rtspUrl: srcStream,
      overrideOutputDirectory: tempDir.path,
    );
    expect(recorder.isRecording, isTrue);

    await Future<void>.delayed(const Duration(seconds: 2));
    final savedPath = await recorder.stop();
    expect(recorder.isRecording, isFalse);
    expect(savedPath, isNotNull, reason: 'diag=${recorder.lastDiagnostic}');
    final mp4 = File(savedPath!);
    expect(mp4.existsSync(), isTrue);
    expect(mp4.lengthSync(), greaterThan(5000));
  });
}
