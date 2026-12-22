import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Colors from the Vision Link design (dark navy with a cyan accent).
abstract final class VL {
  static const background = Color(0xFF0B1020);
  static const surface = Color(0xFF151B2E);
  static const border = Color(0xFF243052);
  static const nav = Color(0xFF10162A);
  static const divider = Color(0xFF1E2742);
  static const text = Color(0xFFE8ECF7);
  static const muted = Color(0xFF8A94B0);
  static const accent = Color(0xFF3DD6F5);
  static const onAccent = Color(0xFF06222B);
  static const reply = Color(0xFF2A2340);
  static const replyBar = Color(0xFF1C1730);
  static const replyBorder = Color(0xFF3A2F5C);
  static const lavender = Color(0xFFC9B8FF);
  static const danger = Color(0xFFFF9AAE);
  static const dangerBorder = Color(0xFF5A2E3A);
  static const dangerSurface = Color(0xFF2A1520);
}

/// Space Grotesk, used for titles and the live caption.
TextStyle displayFont({
  double size = 20,
  FontWeight weight = FontWeight.w600,
  Color color = VL.text,
  double? height,
  double? letterSpacing,
}) =>
    GoogleFonts.spaceGrotesk(
      fontSize: size,
      fontWeight: weight,
      color: color,
      height: height,
      letterSpacing: letterSpacing,
    );

/// Inter, used for everything else.
TextStyle bodyFont({
  double size = 15,
  FontWeight weight = FontWeight.w400,
  Color color = VL.text,
  double? height,
  double? letterSpacing,
}) =>
    GoogleFonts.inter(
      fontSize: size,
      fontWeight: weight,
      color: color,
      height: height,
      letterSpacing: letterSpacing,
    );

ThemeData visionLinkTheme() {
  const scheme = ColorScheme.dark(
    primary: VL.accent,
    onPrimary: VL.onAccent,
    secondary: VL.lavender,
    onSecondary: VL.background,
    surface: VL.background,
    onSurface: VL.text,
    onSurfaceVariant: VL.muted,
    surfaceContainerLowest: VL.background,
    surfaceContainerLow: VL.surface,
    surfaceContainer: VL.surface,
    surfaceContainerHigh: VL.surface,
    surfaceContainerHighest: VL.border,
    outline: VL.border,
    outlineVariant: VL.divider,
    error: VL.danger,
    onError: VL.background,
    errorContainer: VL.dangerSurface,
    onErrorContainer: VL.danger,
  );
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);
  final buttonShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
  final buttonText = bodyFont(weight: FontWeight.w600);

  return base.copyWith(
    scaffoldBackgroundColor: VL.background,
    canvasColor: VL.surface,
    textTheme:
        GoogleFonts.interTextTheme(base.textTheme).apply(bodyColor: VL.text, displayColor: VL.text),
    appBarTheme: AppBarTheme(
      backgroundColor: VL.background,
      foregroundColor: VL.text,
      scrolledUnderElevation: 0,
      titleTextStyle: displayFont(size: 20),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: VL.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: const BorderSide(color: VL.border),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
        shape: buttonShape,
        backgroundColor: VL.accent,
        foregroundColor: VL.onAccent,
        disabledBackgroundColor: VL.border,
        disabledForegroundColor: VL.muted,
        textStyle: buttonText,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 48),
        shape: buttonShape,
        foregroundColor: VL.text,
        side: const BorderSide(color: VL.border),
        textStyle: buttonText,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: VL.accent, textStyle: buttonText),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: VL.surface,
      hintStyle: bodyFont(color: VL.muted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: VL.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: VL.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: VL.accent, width: 1.5),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? VL.onAccent : VL.muted),
      trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? VL.accent : VL.background),
      trackOutlineColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? VL.accent : VL.border),
    ),
    sliderTheme: const SliderThemeData(
      activeTrackColor: VL.accent,
      inactiveTrackColor: VL.border,
      thumbColor: VL.accent,
      padding: EdgeInsets.symmetric(vertical: 16),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: VL.accent,
      linearTrackColor: VL.border,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: VL.nav,
      surfaceTintColor: Colors.transparent,
      indicatorColor: Colors.transparent,
      elevation: 0,
      height: 64,
      labelTextStyle: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected)
          ? bodyFont(size: 11, weight: FontWeight.w600, color: VL.accent)
          : bodyFont(size: 11, weight: FontWeight.w500, color: VL.muted)),
      iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(
            size: 22,
            color: s.contains(WidgetState.selected) ? VL.accent : VL.muted,
          )),
    ),
    dividerTheme: const DividerThemeData(color: VL.divider, thickness: 1, space: 1),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: VL.surface,
      showDragHandle: true,
      dragHandleColor: VL.border,
    ),
    dialogTheme: const DialogThemeData(backgroundColor: VL.surface),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: VL.border,
      contentTextStyle: bodyFont(size: 14),
    ),
  );
}
