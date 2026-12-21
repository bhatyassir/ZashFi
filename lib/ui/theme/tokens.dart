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

/// "Halo" palette: soft violet-leaning neutrals and a calm indigo brand, light first with a
/// matching dark theme. Green is kept only for "online / OK" status, never as the brand colour,
/// so ZashFi no longer reads as a sibling of mint-on-black router tools.
/// Source: concepts/zashfi-halo-identity.html (token table), with the brand toned down a step
/// to be easier on the eyes.
class SfTokens {
  static const light = SfColors(
    bg: Color(0xFFF3F2F7),
    surface: Color(0xFFFFFFFF),
    sunk: Color(0xFFEAE8F1),
    ink: Color(0xFF191830),
    muted: Color(0xFF5E5B75),
    line: Color(0xFFDDDAE8),
    accent: Color(0xFF4F4FC4),
    accentInk: Color(0xFFFFFFFF),
    accentSoft: Color(0xFFE6E5F8),
    warn: Color(0xFF9A5B00),
    warnSoft: Color(0xFFFAEEDB),
    bad: Color(0xFFB83838),
    badSoft: Color(0xFFF9E4E4),
  );

  static const dark = SfColors(
    bg: Color(0xFF121120),
    surface: Color(0xFF1C1A2E),
    sunk: Color(0xFF24223A),
    ink: Color(0xFFEEEDF7),
    muted: Color(0xFFA3A0BC),
    line: Color(0xFF2C2A44),
    accent: Color(0xFFA9ABF5),
    accentInk: Color(0xFF15142A),
    accentSoft: Color(0xFF2B2A52),
    warn: Color(0xFFF2C06A),
    warnSoft: Color(0xFF3A3020),
    bad: Color(0xFFFF9A9A),
    badSoft: Color(0xFF3D2430),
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
  // No green or mint anywhere in the app (it must not look like WrtPulse). "Good" is iris, the accent.
  iris(0xFF4F4FC4, 0xFFE6E5F8, 0xFFA9ABF5, 0xFF2B2A52),
  blue(0xFF2F64A8, 0xFFE2ECF8, 0xFF9CC3F0, 0xFF1F2B45),
  violet(0xFF6A4BB0, 0xFFEDE6FA, 0xFFC4B2F2, 0xFF2D2648),
  orange(0xFF9A5B00, 0xFFFAEEDB, 0xFFF2C06A, 0xFF3A3020),
  pink(0xFFB33C72, 0xFFF8E1EC, 0xFFF08DB8, 0xFF3A1F33),
  steel(0xFF3A6688, 0xFFE3EBF2, 0xFF9DBBD6, 0xFF1F2B3B),
  red(0xFFB83838, 0xFFF9E4E4, 0xFFFF9A9A, 0xFF3D2430),
  slate(0xFF55536E, 0xFFE9E8F0, 0xFFB1AECB, 0xFF26243A);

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
