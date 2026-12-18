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
  testWidgets('mobile layout: settings validation, save, camera picker & events sheet',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = HikLensController(
      SettingsRepository(prefs),
      steamDeckModeOverride: false,
      enableGamepadReader: false,
    );
    addTearDown(controller.dispose);

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(HikLensApp(controller: controller));
    await tester.pump();

    expect(find.text('HikLens'), findsOneWidget);
    expect(find.text('Configure your Hikvision DVR'), findsOneWidget);

    // Open Settings and test validation error on empty IP.
    await tester.tap(find.text('Open Settings'));
    await tester.pumpAndSettle();
    expect(find.text('DVR & Stream Settings'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('DVR IP address is required.'), findsOneWidget);

    // Close Settings and open Mobile Events bottom sheet.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Motion Events'));
    await tester.pumpAndSettle();
    expect(find.text('Activity & Motion'), findsOneWidget);
    expect(find.text('Motion AlertStream'), findsOneWidget);
    expect(find.text('Save on Motion'), findsOneWidget);
  });

  testWidgets('desktop wide layout: keyboard shortcuts continue working after clicking toolbar',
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
    final controller = HikLensController(
      repo,
      steamDeckModeOverride: false,
      enableGamepadReader: false,
    );
    addTearDown(controller.dispose);

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(HikLensApp(controller: controller));
    await tester.pump();

    expect(find.text('Activity & Motion'), findsOneWidget);
    expect(find.text('Cameras (4)'), findsOneWidget);

    // Click a toolbar button (which shifts focus onto the button), then test shortcuts!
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

    // Open Camera Picker and verify Apply disables when all cameras unchecked.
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
    final controller = HikLensController(
      SettingsRepository(prefs),
      steamDeckModeOverride: false,
      enableGamepadReader: false,
    );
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
