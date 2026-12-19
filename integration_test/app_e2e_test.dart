import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiklens/main.dart';
import 'package:hiklens/services/settings_repository.dart';
import 'package:hiklens/state/hiklens_controller.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// Generates a real decodable 640x360 PNG test-card frame using Flutter's
/// native canvas so Impeller/Skia renders genuine camera pixels on every OS.
Future<Uint8List> _generateRealCameraFrame(int width, int height, Color bg) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = bg,
  );
  canvas.drawCircle(
    Offset(width / 2, height / 2),
    height / 4,
    Paint()..color = const Color(0xFF38BDF8),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return byteData!.buffer.asUint8List();
}

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
  expect(finder, findsWidgets);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Full real-UI E2E: Settings -> Live Digest Cameras -> Motion Alert -> Focus -> Snapshot -> Camera Picker -> ISAPI Recordings -> Fullscreen',
    (tester) async {
      MediaKit.ensureInitialized();

      final tempDir = await Directory.systemTemp.createTemp('hiklens_ui_e2e_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final frameBytes =
          await _generateRealCameraFrame(640, 360, const Color(0xFF1E293B));
      final alertConnected = Completer<void>();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
        if (!auth.startsWith('Digest ')) {
          req.response.statusCode = HttpStatus.unauthorized;
          req.response.headers.set(
            HttpHeaders.wwwAuthenticateHeader,
            'Digest realm="HikLensE2E", qop="auth", nonce="e2enonce001"',
          );
          await req.response.close();
          return;
        }

        if (req.uri.path.startsWith('/ISAPI/Streaming/channels/') &&
            req.uri.path.endsWith('/picture')) {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType('image', 'png');
          req.response.add(frameBytes);
          await req.response.close();
          return;
        }

        if (req.uri.path == '/ISAPI/Event/notification/alertStream') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType('multipart', 'mixed');
          req.response.bufferOutput = false;
          if (!alertConnected.isCompleted) alertConnected.complete();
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
          await Future<void>.delayed(const Duration(seconds: 6));
          await req.response.close();
          return;
        }

        if (req.uri.path == '/ISAPI/ContentMgmt/search' && req.method == 'POST') {
          await req.drain<void>();
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType('application', 'xml');
          req.response.write('''<?xml version="1.0" encoding="UTF-8"?>
<CMSearchResult>
  <responseStatusStrg>OK</responseStatusStrg>
  <numOfMatches>1</numOfMatches>
  <matchList>
    <searchMatchItem>
      <trackID>101</trackID>
      <timeSpan>
        <startTime>2026-12-18T10:00:00Z</startTime>
        <endTime>2026-12-18T10:15:00Z</endTime>
      </timeSpan>
      <mediaSegmentDescriptor>
        <playbackURI>rtsp://127.0.0.1/Streaming/tracks/101/?starttime=20261218T100000Z&amp;endtime=20261218T101500Z&amp;name=e2e_clip_01&amp;size=2097152</playbackURI>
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

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      // Reset real SharedPreferences so test always starts clean.
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();
      final controller = HikLensController(
        SettingsRepository(prefs),
        snapshotDirectoryOverride: tempDir.path,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(HikLensApp(controller: controller));
      await tester.pump(const Duration(milliseconds: 200));

      // 1. Unconfigured welcome screen -> Open Settings
      expect(find.text('Configure your Hikvision DVR'), findsOneWidget);
      await tester.tap(find.text('Open Settings'));
      await _pumpUntilFound(tester, find.text('DVR & Stream Settings'));

      // 2. Fill mock DVR details and switch engine to HTTP for deterministic live frame test
      Future<void> enterField(String label, String value) async {
        final field = find.widgetWithText(TextField, label);
        await tester.ensureVisible(field);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.enterText(field, value);
        await tester.pump(const Duration(milliseconds: 100));
      }

      await enterField('DVR IP / Hostname', '127.0.0.1');
      await enterField('HTTP Port', '${server.port}');
      await enterField('Username', 'admin');
      await enterField('Password', 'secret');

      // Dismiss mobile soft keyboard so dialog chips and Save button are unobstructed
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(milliseconds: 250));

      final httpChip = find.widgetWithText(ChoiceChip, 'HTTP');
      await tester.ensureVisible(httpChip);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(httpChip);
      await tester.pump(const Duration(milliseconds: 150));

      await tester.tap(find.text('Save'));
      await tester.pump(const Duration(milliseconds: 400));

      // 3. Verify real live tiles connect, decode 640x360 frames, and receive MOTION alert
      await _pumpUntilFound(tester, find.text('640x360'));
      await _pumpUntilFound(tester, find.text('MOTION'));
      expect(find.text('Cam 1'), findsOneWidget);
      // On narrow portrait phones GridView.builder lazily builds offscreen tiles,
      // so verify Cam 4 is online via controller state (all 4 workers run live).
      final onlineDeadline = DateTime.now().add(const Duration(seconds: 10));
      while (DateTime.now().isBefore(onlineDeadline) &&
          controller.tiles[4]?.isOnline != true) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(controller.tiles[4]?.isOnline, isTrue);

      // 4. Focus Cam 1, save a real snapshot to disk, and verify non-empty image file
      final isWide = tester.view.physicalSize.width / tester.view.devicePixelRatio >= 820;
      if (isWide) {
        await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      } else {
        await tester.tap(find.text('Cam 1'));
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.focusedChannel, 1);

      final snapBtn = isWide
          ? find.byTooltip('Snapshot (S)')
          : find.byTooltip('Save Snapshot');
      await tester.tap(snapBtn);
      await tester.pump(const Duration(milliseconds: 400));

      final snapshots = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('cam1_'))
          .toList();
      expect(snapshots, isNotEmpty);
      expect(snapshots.first.lengthSync(), greaterThan(100));

      // 5. Return to Grid View
      if (isWide) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await tester.tap(find.byTooltip('Back to grid'));
      }
      await tester.pump(const Duration(milliseconds: 250));
      expect(controller.focusedChannel, isNull);

      // 6. Camera Picker: hide Cam 4 -> verify 3 cameras active
      if (isWide) {
        await tester.tap(find.text('Cameras (4)'));
      } else {
        await tester.tap(find.byTooltip('More actions'));
        await _pumpUntilFound(tester, find.text('Select Cameras'));
        await tester.tap(find.text('Select Cameras'));
      }
      await _pumpUntilFound(tester, find.text('Grid Cameras'));
      await tester.tap(find.text('Camera 4'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Apply'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.settings.visibleChannels, [1, 2, 3]);

      // 7. Open DVR Recordings Playback and run a real live ISAPI search!
      final recordingsBtn = isWide
          ? find.byTooltip('DVR Recordings Playback (P)')
          : find.byTooltip('DVR Recordings Playback');
      await tester.tap(recordingsBtn);
      await _pumpUntilFound(tester, find.text('DVR Recordings Playback'));
      await tester.tap(find.text('Search'));
      await _pumpUntilFound(tester, find.text('2026-12-18 10:00:00'));
      expect(find.text('Motion • 2.0 MB'), findsOneWidget);
      await tester.tap(find.byTooltip('Close recordings'));
      await tester.pump(const Duration(milliseconds: 250));

      // 8. Pause / Resume
      final pauseBtn = isWide
          ? find.byTooltip('Pause (Space)')
          : find.byTooltip('Pause');
      await tester.tap(pauseBtn);
      await tester.pump(const Duration(milliseconds: 150));
      expect(controller.paused, isTrue);

      final resumeBtn = isWide
          ? find.byTooltip('Resume (Space)')
          : find.byTooltip('Resume');
      await tester.tap(resumeBtn);
      await tester.pump(const Duration(milliseconds: 150));
      expect(controller.paused, isFalse);

      // 9. Zero exceptions or layout overflows across the entire flow!
      expect(tester.takeException(), isNull);
    },
  );
}
