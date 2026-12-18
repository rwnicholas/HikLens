import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiklens/main.dart';
import 'package:hiklens/services/settings_repository.dart';
import 'package:hiklens/state/hiklens_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('renders mobile layout and opens Settings dialog', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = HikLensController(
      SettingsRepository(prefs),
      steamDeckModeOverride: false,
    );
    addTearDown(controller.dispose);

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(HikLensApp(controller: controller));
    await tester.pump();

    expect(find.text('HikLens'), findsOneWidget);
    expect(find.text('Configure your Hikvision DVR'), findsOneWidget);

    await tester.tap(find.text('Open Settings'));
    await tester.pumpAndSettle();

    expect(find.text('DVR & Stream Settings'), findsOneWidget);
    expect(find.text('DVR IP / Hostname'), findsOneWidget);
  });

  testWidgets('renders desktop wide layout with toolbar and docked events panel',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = HikLensController(
      SettingsRepository(prefs),
      steamDeckModeOverride: false,
    );
    addTearDown(controller.dispose);

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(HikLensApp(controller: controller));
    await tester.pump();

    expect(find.text('HikLens'), findsOneWidget);
    expect(find.text('Activity & Motion'), findsOneWidget);
    expect(find.text('Cameras (4)'), findsOneWidget);
  });
}
