import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'services/settings_repository.dart';
import 'services/steam_deck_service.dart';
import 'state/hiklens_controller.dart';
import 'theme/hiklens_theme.dart';
import 'ui/hiklens_shell.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // CLI helper flag for Non-Steam shortcut registration on Desktop/Steam Deck.
  if (args.contains('--add-to-steam')) {
    try {
      final files = SteamDeckService.registerSteamShortcut();
      stdout.writeln(
        'Registered HikLens in Steam shortcuts: ${files.map((f) => f.path).join(', ')}',
      );
      exit(0);
    } catch (err) {
      stderr.writeln('Could not add shortcut to Steam: $err');
      exit(1);
    }
  }

  MediaKit.ensureInitialized();

  final steamDeckMode = args.contains('--steam-deck') ||
      SteamDeckService.isSteamDeckHardware() ||
      SteamDeckService.isSteamGamingMode();

  if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
    await windowManager.ensureInitialized();
    final gamingMode = SteamDeckService.isSteamGamingMode();
    final windowOptions = WindowOptions(
      size: steamDeckMode
          ? const Size(
              SteamDeckService.steamDeckWidth,
              SteamDeckService.steamDeckHeight,
            )
          : const Size(1280, 780),
      minimumSize: const Size(640, 420),
      center: true,
      backgroundColor: HikColors.background,
      title: 'HikLens — Hikvision DVR & CCTV Viewer',
    );
    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.show();
      await windowManager.focus();
      if (gamingMode) {
        await windowManager.setFullScreen(true);
      }
    });
  }

  final prefs = await SharedPreferences.getInstance();
  final controller = HikLensController(
    SettingsRepository(prefs),
    steamDeckModeOverride: steamDeckMode,
  );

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
