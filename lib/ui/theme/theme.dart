import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

export 'tokens.dart';

/// Fonts of the approved mock, bundled in assets/fonts (SIL Open Font License 1.1).
/// Not downloaded at run time: the app only talks to the user's own router.
const sfDisplayFont = 'BricolageGrotesque';
const sfBodyFont = 'IBMPlexSans';
const sfMonoFont = 'IBMPlexMono';

/// Styles the mock uses that Material has no slot for.
class SfText {
  static const mono = TextStyle(fontFamily: sfMonoFont, fontWeight: FontWeight.w400, fontSize: 12.5, height: 17 / 12.5);
  static const big = TextStyle(fontFamily: sfDisplayFont, fontWeight: FontWeight.w700, fontSize: 24, height: 30 / 24);
  static const eyebrow = TextStyle(
      fontFamily: sfBodyFont, fontWeight: FontWeight.w600, fontSize: 11.5, height: 15 / 11.5, letterSpacing: 0.92);
  static const sub = TextStyle(fontFamily: sfBodyFont, fontWeight: FontWeight.w400, fontSize: 13.5, height: 19 / 13.5);
}

/// Mock sizes: h1 26, h2 17, body 15, sub 13.5, eyebrow 11.5, mono 12.5, big 24.
TextTheme sfTextTheme(Color ink) {
  TextStyle d(double size, double line, [double spacing = 0]) => TextStyle(
      fontFamily: sfDisplayFont, fontWeight: FontWeight.w700, fontSize: size, height: line / size, letterSpacing: spacing, color: ink);
  TextStyle b(double size, double line, FontWeight w, [double spacing = 0]) =>
      TextStyle(fontFamily: sfBodyFont, fontWeight: w, fontSize: size, height: line / size, letterSpacing: spacing, color: ink);
  return TextTheme(
    displayLarge: d(34, 40),
    displayMedium: d(30, 36),
    displaySmall: d(24, 30),
    headlineLarge: d(28, 34, -0.28),
    headlineMedium: d(26, 32, -0.26),
    headlineSmall: d(22, 28),
    titleLarge: d(20, 26),
    titleMedium: d(17, 22),
    titleSmall: b(15, 21, FontWeight.w600),
    bodyLarge: b(15, 21, FontWeight.w400),
    bodyMedium: b(13.5, 19, FontWeight.w400),
    bodySmall: b(12, 17, FontWeight.w400),
    labelLarge: b(15, 20, FontWeight.w600),
    labelMedium: b(12.5, 16, FontWeight.w500),
    labelSmall: b(11.5, 15, FontWeight.w600, 0.92),
  );
}

/// Maps the mock tokens onto every slot of the Material 3 colour scheme, so stock Material
/// components never fall back to the default palette.
ColorScheme sfColorScheme(SfColors c, bool dark) => ColorScheme(
      brightness: dark ? Brightness.dark : Brightness.light,
      primary: c.accent,
      onPrimary: c.accentInk,
      primaryContainer: c.accentSoft,
      onPrimaryContainer: c.accent,
      inversePrimary: c.accentSoft,
      secondary: c.accent,
      onSecondary: c.accentInk,
      secondaryContainer: c.accentSoft,
      onSecondaryContainer: c.accent,
      tertiary: c.warn,
      onTertiary: dark ? c.warnSoft : c.surface,
      tertiaryContainer: c.warnSoft,
      onTertiaryContainer: c.warn,
      surface: c.surface,
      onSurface: c.ink,
      onSurfaceVariant: c.muted,
      surfaceTint: c.surface,
      inverseSurface: c.ink,
      onInverseSurface: c.surface,
      error: c.bad,
      onError: dark ? c.badSoft : c.surface,
      errorContainer: c.badSoft,
      onErrorContainer: c.bad,
      outline: c.line,
      outlineVariant: c.line,
      surfaceBright: c.surface,
      surfaceDim: c.bg,
      surfaceContainer: c.surface,
      surfaceContainerHigh: c.surface,
      surfaceContainerHighest: c.surface,
      surfaceContainerLow: c.surface,
      surfaceContainerLowest: dark ? c.sunk : c.surface,
    );

/// Gives every screen access to the mock tokens: `SfTheme.of(context).accent`.
class SfTheme extends InheritedWidget {
  const SfTheme({super.key, required this.colors, required super.child});
  final SfColors colors;

  static SfColors of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SfTheme>()?.colors ?? SfTokens.light;

  @override
  bool updateShouldNotify(SfTheme oldWidget) => oldWidget.colors != colors;
}

ThemeData buildTheme(bool dark) {
  final c = dark ? SfTokens.dark : SfTokens.light;
  final scheme = sfColorScheme(c, dark);
  final text = sfTextTheme(c.ink);
  OutlineInputBorder border(Color color) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(13), borderSide: BorderSide(color: color));
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: c.bg,
    fontFamily: sfBodyFont,
    textTheme: text,
    dividerColor: c.line,
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      titleTextStyle: text.headlineSmall,
      contentTextStyle: SfText.sub.copyWith(color: c.ink),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: border(c.line),
      enabledBorder: border(c.line),
      focusedBorder: border(c.accent),
      labelStyle: TextStyle(color: c.muted),
      isDense: true,
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: c.accent)),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? c.accent : null),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: c.accent),
    snackBarTheme: SnackBarThemeData(backgroundColor: c.ink, contentTextStyle: TextStyle(color: c.surface)),
    popupMenuTheme: PopupMenuThemeData(color: c.surface),
  );
}
