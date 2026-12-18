import 'package:material_ui/material_ui.dart';

/// HikLens dark monitoring palette (shared across Desktop & Mobile).
abstract final class HikColors {
  static const background = Color(0xFF0B0E14);
  static const surface = Color(0xFF12151C);
  static const surfaceElevated = Color(0xFF1F2937);
  static const border = Color(0xFF2B3548);
  static const sky = Color(0xFF38BDF8);
  static const blue = Color(0xFF2563EB);
  static const textPrimary = Color(0xFFF8FAFC);
  static const textSecondary = Color(0xFFCBD5E1);
  static const textMuted = Color(0xFF6B7280);
  static const green = Color(0xFF4ADE80);
  static const amber = Color(0xFFFBBF24);
  static const red = Color(0xFFEF4444);
}

ThemeData buildHikLensTheme() {
  const colorScheme = ColorScheme.dark(
    primary: HikColors.sky,
    onPrimary: HikColors.background,
    secondary: HikColors.blue,
    onSecondary: Colors.white,
    surface: HikColors.surface,
    onSurface: HikColors.textPrimary,
    surfaceContainerHighest: HikColors.surfaceElevated,
    onSurfaceVariant: HikColors.textSecondary,
    error: HikColors.red,
    onError: Colors.white,
    outline: HikColors.border,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: HikColors.background,
    cardColor: HikColors.surface,
    dividerColor: HikColors.border,
    appBarTheme: const AppBarTheme(
      backgroundColor: HikColors.surface,
      foregroundColor: HikColors.textPrimary,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: HikColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: HikColors.border),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: HikColors.surface,
      surfaceTintColor: Colors.transparent,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: HikColors.surfaceElevated,
      selectedColor: HikColors.blue.withValues(alpha: 0.35),
      side: const BorderSide(color: HikColors.border),
      labelStyle: const TextStyle(color: HikColors.textPrimary, fontSize: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: HikColors.background,
      isDense: true,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: HikColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: HikColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: HikColors.sky, width: 1.5),
      ),
      labelStyle: const TextStyle(color: HikColors.textSecondary),
      hintStyle: const TextStyle(color: HikColors.textMuted),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: HikColors.surfaceElevated,
      contentTextStyle: TextStyle(color: HikColors.textPrimary),
      behavior: SnackBarBehavior.floating,
    ),
  );
}
