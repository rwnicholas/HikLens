import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'services/settings_repository.dart';
import 'services/ui_automation_bridge.dart';
import 'state/hiklens_controller.dart';
import 'theme/hiklens_theme.dart';
import 'ui/hiklens_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
    await windowManager.ensureInitialized();
    const windowOptions = WindowOptions(
      size: Size(1280, 780),
      minimumSize: Size(640, 420),
      center: true,
      backgroundColor: HikColors.background,
      title: 'HikLens — Hikvision DVR & CCTV Viewer',
    );
    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }

  final prefs = await SharedPreferences.getInstance();
  final controller = HikLensController(SettingsRepository(prefs));
  await UiAutomationBridge.maybeStart(controller);

  runApp(HikLensApp(controller: controller));
}

class HikLensApp extends StatelessWidget {
  const HikLensApp({super.key, required this.controller});

  final HikLensController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'HikLens',
      debugShowCheckedModeBanner: false,
      theme: buildHikLensTheme(),
      home: HikLensShell(controller: controller),
    );
  }
}
