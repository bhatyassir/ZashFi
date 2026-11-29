import 'package:material_ui/material_ui.dart';

/// Colour tokens of the approved mock, docs/design/router-app-mock.html (`:root` and
/// `:root[data-theme="dark"]`). Names follow the mock's CSS variables.
@immutable
class SfColors {
  const SfColors({
    required this.bg,
    required this.surface,
    required this.sunk,
    required this.ink,
    required this.muted,
    required this.line,
    required this.accent,
    required this.accentInk,
    required this.accentSoft,
    required this.warn,
    required this.warnSoft,
    required this.bad,
    required this.badSoft,
  });

  final Color bg, surface, sunk, ink, muted, line, accent, accentInk, accentSoft, warn, warnSoft, bad, badSoft;

  bool get isDark => bg.computeLuminance() < 0.3;
}

class SfTokens {
  static const light = SfColors(
    bg: Color(0xFFEDF2EE),
    surface: Color(0xFFFBFDFA),
    sunk: Color(0xFFEDF4EE),
    ink: Color(0xFF17271E),
    muted: Color(0xFF455E50),
    line: Color(0xFFCCD9CF),
    accent: Color(0xFF14623C),
    accentInk: Color(0xFFFFFFFF),
    accentSoft: Color(0xFFDCEEE1),
    warn: Color(0xFF825018),
    warnSoft: Color(0xFFF8EBD7),
    bad: Color(0xFF99382F),
    badSoft: Color(0xFFF9E6E2),
  );

  static const dark = SfColors(
    bg: Color(0xFF101513),
    surface: Color(0xFF171F1B),
    sunk: Color(0xFF121A16),
    ink: Color(0xFFEDF4EC),
    muted: Color(0xFFA1B0A6),
    line: Color(0xFF2A3830),
    accent: Color(0xFF83E3AD),
    accentInk: Color(0xFF0B2214),
    accentSoft: Color(0xFF20392B),
    warn: Color(0xFFF3C47A),
    warnSoft: Color(0xFF392D20),
    bad: Color(0xFFFF9E96),
    badSoft: Color(0xFF3D2826),
  );
}

/// The mock's four pill styles: `.pill`, `.pill.warn`, `.pill.bad`, `.pill.off`.
enum PillTone { ok, warn, bad, off }

/// (background, text) colours for a pill, as in the mock's CSS.
(Color, Color) pillColors(PillTone tone, SfColors c) => switch (tone) {
      PillTone.ok => (c.accentSoft, c.accent),
      PillTone.warn => (c.warnSoft, c.warn),
      PillTone.bad => (c.badSoft, c.bad),
      PillTone.off => (c.sunk, c.muted),
    };

/// A few extra colours used only for icon tiles and avatars (device kinds, feature groups,
/// ports), so screens are easier to scan. Each hue has a strong colour (icon, text) and a
/// soft one (tile background), for light and dark themes.
enum SfHue {
  green(0xFF14623C, 0xFFDCEEE1, 0xFF83E3AD, 0xFF20392B),
  blue(0xFF245C8C, 0xFFE3EDF9, 0xFF99C8F1, 0xFF223343),
  violet(0xFF634A9C, 0xFFEEE7F9, 0xFFC2B1EE, 0xFF302842),
  orange(0xFF825018, 0xFFF8EBD7, 0xFFF3C47A, 0xFF392D20),
  pink(0xFFB8336A, 0xFFF8DDE9, 0xFFF08AB4, 0xFF3A1A29),
  teal(0xFF0E7C86, 0xFFD5EEF0, 0xFF5CCBD4, 0xFF12313A),
  red(0xFF99382F, 0xFFF9E6E2, 0xFFFF9E96, 0xFF3D2826),
  slate(0xFF4B5B66, 0xFFE2E8EC, 0xFFA9B7C0, 0xFF222C31);

  const SfHue(this.lightFg, this.lightBg, this.darkFg, this.darkBg);
  final int lightFg, lightBg, darkFg, darkBg;

  /// (strong, soft) for the current theme.
  (Color, Color) colors(SfColors c) => c.isDark ? (Color(darkFg), Color(darkBg)) : (Color(lightFg), Color(lightBg));
}

/// App theme choice: follow the phone, or always light or dark.
enum ThemeChoice {
  system('Same as the phone'),
  light('Light'),
  dark('Dark');

  const ThemeChoice(this.label);
  final String label;

  bool isDark(bool systemDark) => switch (this) { system => systemDark, light => false, dark => true };

  static ThemeChoice parse(String? s) {
    for (final t in values) {
      if (t.name == s || t.name.toUpperCase() == s) return t;
    }
    return system;
  }
}
