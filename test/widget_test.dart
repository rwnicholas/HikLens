import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiklens/main.dart';
import 'package:hiklens/models/dvr_config.dart';
import 'package:hiklens/services/settings_repository.dart';
import 'package:hiklens/state/hiklens_controller.dart';
import 'package:hiklens/ui/recordings_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('mobile layout has full unified action parity (Snapshot, Record, Recordings, Events, Fullscreen, Settings)',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = HikLensController(SettingsRepository(prefs));
    addTearDown(controller.dispose);

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(HikLensApp(controller: controller));
    await tester.pump();

    expect(find.text('HikLens'), findsOneWidget);
    expect(find.byTooltip('Save Snapshot'), findsOneWidget);
    expect(find.byTooltip('Record MP4'), findsOneWidget);
    expect(find.byTooltip('DVR Recordings Playback'), findsOneWidget);

    // Open DVR Recordings dialog on mobile and verify zero overflow.
    await tester.tap(find.byTooltip('DVR Recordings Playback'));
    await tester.pumpAndSettle();
    expect(find.text('DVR Recordings Playback'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    // Open Settings and test validation error on empty IP.
    await tester.tap(find.text('Open Settings'));
    await tester.pumpAndSettle();
    expect(find.text('DVR & Stream Settings'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('DVR IP address is required.'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    // Scroll horizontally and open Mobile Events bottom sheet via quick bar chip.
    await tester.ensureVisible(find.text('Events (0)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Events (0)'));
    await tester.pumpAndSettle();
    expect(find.text('Activity & Motion'), findsOneWidget);
    expect(find.text('Motion AlertStream'), findsOneWidget);
    expect(find.text('Save on Motion'), findsOneWidget);
    await tester.tap(find.byTooltip('Hide Events Panel'));
    await tester.pumpAndSettle();

    // Toggle immersive fullscreen on mobile and verify exit-fullscreen button appears.
    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fullscreen'));
    await tester.pumpAndSettle();
    expect(controller.isFullscreen, isTrue);
    expect(find.byTooltip('Exit Fullscreen'), findsOneWidget);
    await tester.tap(find.byTooltip('Exit Fullscreen'));
    await tester.pumpAndSettle();
    expect(controller.isFullscreen, isFalse);
  });

  testWidgets('desktop wide layout: unified toolbar and keyboard shortcuts after clicking toolbar',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = SettingsRepository(prefs);
    await repo.saveViewerSettings(
      const ViewerSettings(
        engine: VideoEngine.httpFast,
        visibleChannels: [1, 2, 3, 4],
      ),
    );
    final controller = HikLensController(repo);
    addTearDown(controller.dispose);

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(HikLensApp(controller: controller));
    await tester.pump();

    expect(find.text('Activity & Motion'), findsOneWidget);
    expect(find.text('Cameras (4)'), findsOneWidget);
    expect(find.byTooltip('DVR Recordings Playback (P)'), findsOneWidget);

    await tester.tap(find.byTooltip('Pause (Space)'));
    await tester.pump();
    expect(controller.paused, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(controller.paused, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.pump();
    expect(controller.focusedChannel, 2);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(controller.focusedChannel, isNull);

    await tester.tap(find.text('Cameras (4)'));
    await tester.pumpAndSettle();
    expect(find.text('Grid Cameras'), findsOneWidget);
    await tester.tap(find.text('Camera 4'));
    await tester.pump();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('Cameras (3)'), findsOneWidget);
  });

  testWidgets('narrow desktop window & RecordingsDialog render with zero overflow',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = HikLensController(SettingsRepository(prefs));
    addTearDown(controller.dispose);

    tester.view.physicalSize = const Size(640, 480);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecordingsDialog(controller: controller, initialChannel: 1),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('DVR Recordings Playback'), findsOneWidget);
    expect(find.text('Search'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
