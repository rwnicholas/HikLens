import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiklens/models/dvr_config.dart';
import 'package:hiklens/services/settings_repository.dart';
import 'package:hiklens/state/hiklens_controller.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// Minimal valid JPEG with SOF0 dimensions 640x360 + EOI marker.
Uint8List _buildMinimalValidJpeg() {
  return Uint8List.fromList([
    0xFF, 0xD8, // SOI
    0xFF, 0xC0, // SOF0
    0x00, 0x11, // length = 17
    0x08, // precision
    0x01, 0x68, // height = 360
    0x02, 0x80, // width = 640
    0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01,
    0xFF, 0xD9, // EOI
  ]);
}

void main() {
  test('end-to-end HTTP Digest snapshots, nonce rotation, corrupt 200 rejection, AlertStream motion & auto-save',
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
      // Enforce Digest auth and rotate nonce on request #3 to verify stale retry.
      if (!auth.startsWith('Digest ') || !auth.contains('nonce="$activeNonce"')) {
        req.response.statusCode = HttpStatus.unauthorized;
        req.response.headers.set(
          HttpHeaders.wwwAuthenticateHeader,
          'Digest realm="MockHikvision", qop="auth", nonce="$activeNonce", stale="TRUE"',
        );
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
        // Return HTTP 200 HTML error page to verify worker rejects non-image data.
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
        // Keep open briefly so client processes the alert cleanly.
        await Future<void>.delayed(const Duration(seconds: 2));
        await req.response.close();
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = SettingsRepository(prefs);
    await repo.saveDvrConfig(
      DvrConfig(
        ip: '127.0.0.1',
        httpPort: server.port,
        rtspPort: 554,
        username: 'admin',
        password: 'secret',
        channels: const [1, 2],
      ),
    );
    await repo.saveViewerSettings(
      ViewerSettings(
        engine: VideoEngine.httpFast,
        qualityMode: QualityMode.auto,
        targetFps: 10,
        visibleChannels: const [1, 2],
        eventsVisible: true,
        autoSaveOnMotion: true,
        artifactDirectory: tempDir.path,
      ),
    );

    final controller = HikLensController(
      repo,
      steamDeckModeOverride: false,
      enableGamepadReader: false,
    );

    // Wait up to 4 seconds for frames, nonce rotation, motion alert & auto-save.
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
    expect(cam1.jpegBytes, isNotNull);
    expect(cam1.motionActive, isTrue);
    expect(snapshotRequests, greaterThanOrEqualTo(3));

    // Cam 2 returned HTML with HTTP 200 -> must be rejected cleanly.
    expect(cam2.isOnline, isFalse);
    expect(cam2.jpegBytes, isNull);
    expect(cam2.status, 'Invalid image');

    // Motion auto-save wrote a real JPEG file to artifactDirectory.
    final savedSnapshots = tempDir
        .listSync()
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('cam1_') && f.path.endsWith('.jpg'))
        .toList();
    expect(savedSnapshots, isNotEmpty);
    expect(savedSnapshots.first.readAsBytesSync(), jpegBytes);

    // Clean disposal should cancel all timers & sockets without errors.
    controller.dispose();
  });
}
