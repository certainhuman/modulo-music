import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/tokens.dart';

/// The typeface, bundled so it looks the same everywhere and offline.
const fontFamily = 'Figtree';

/// Figures that line up, for times and counts that change while shown.
const tabularFigures = [FontFeature.tabularFigures()];

/// Modulo's type scale. The display sizes are for the names at the top of
/// album, artist and playlist pages; the rest map onto Material's roles,
/// which every widget reads.
TextTheme moduloTextTheme() {
  TextStyle style(
    double size,
    FontWeight weight, {
    double height = 1.25,
    double letterSpacing = 0,
    Color color = Palette.text,
  }) => TextStyle(
    fontFamily: fontFamily,
    fontSize: size,
    fontWeight: weight,
    height: height,
    letterSpacing: letterSpacing,
    color: color,
  );

  return TextTheme(
    // The name at the top of a page, shrunk to fit when it is long.
    displayLarge: style(56, FontWeight.w800, height: 1.05, letterSpacing: -1.5),
    displayMedium: style(44, FontWeight.w800, height: 1.08, letterSpacing: -1),
    displaySmall: style(34, FontWeight.w800, height: 1.1, letterSpacing: -0.5),
    headlineLarge: style(32, FontWeight.w700, height: 1.15),
    headlineMedium: style(28, FontWeight.w700, height: 1.15),
    headlineSmall: style(24, FontWeight.w700, height: 1.2),
    // Section titles and shelf names.
    titleLarge: style(20, FontWeight.w700),
    titleMedium: style(16, FontWeight.w700),
    // Row titles.
    titleSmall: style(15, FontWeight.w500),
    bodyLarge: style(16, FontWeight.w400, height: 1.45),
    bodyMedium: style(14, FontWeight.w400, height: 1.4),
    bodySmall: style(13, FontWeight.w400, color: Palette.textSecondary),
    // Buttons and chips.
    labelLarge: style(14, FontWeight.w700),
    labelMedium: style(12, FontWeight.w600),
    labelSmall: style(11, FontWeight.w600, letterSpacing: 0.3),
  );
}
