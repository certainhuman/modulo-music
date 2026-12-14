// Text is readable on everything it is set on, whatever color a cover
// gives the page: at least 4.5 to 1, as WCAG asks of text at body size.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/shell/visualizer.dart';
import 'package:modulo/shell/visualizer_looks.dart';
import 'package:modulo/theme/tokens.dart';

/// How far apart two colors are in lightness, from 1 (the same) to 21
/// (black on white).
double contrast(Color a, Color b) {
  final (lighter, darker) = switch ((
    a.computeLuminance(),
    b.computeLuminance(),
  )) {
    (final x, final y) when x >= y => (x, y),
    (final x, final y) => (y, x),
  };
  return (lighter + 0.05) / (darker + 0.05);
}

Matcher readableOn(Color background) => predicate<Color>(
  (text) => contrast(text, background) >= 4.5,
  'at least 4.5:1 on $background',
);

void main() {
  test('text is readable on every surface', () {
    for (final surface in [
      Palette.canvas,
      Palette.panel,
      Palette.raised,
      Palette.hover,
      Palette.selected,
      Palette.menu,
    ]) {
      expect(Palette.text, readableOn(surface));
      expect(Palette.textSecondary, readableOn(surface));
      expect(Palette.accent, readableOn(surface));
    }
    expect(Palette.textMuted, readableOn(Palette.panel));
    expect(Palette.onAccent, readableOn(Palette.accent));
    expect(Palette.onDanger, readableOn(Palette.danger));
    expect(Palette.danger, readableOn(Palette.menu));
  });

  test('text is readable on the color of any cover', () {
    final tints = <String, ArtColors>{
      for (var hue = 0; hue < 360; hue += 15)
        for (final chroma in [0, 16, 40, 90])
          for (final tone in [20, 50, 85])
            'hue $hue, chroma $chroma, tone $tone': ArtColors.from(
              Hct.from(
                hue.toDouble(),
                chroma.toDouble(),
                tone.toDouble(),
              ).toInt(),
            ),
    };
    for (final MapEntry(key: cover, value: colors) in tints.entries) {
      expect(Palette.text, readableOn(colors.tint), reason: cover);
      expect(Palette.textSecondary, readableOn(colors.tint), reason: cover);
      // The playing row's title, on the page and over the color.
      expect(colors.accent, readableOn(Palette.panel), reason: cover);
      expect(colors.accent, readableOn(colors.tint), reason: cover);
      // The play button's icon on the accent.
      expect(Palette.onAccent, readableOn(colors.accent), reason: cover);
    }
  });

  test('and over what moves with the music behind the mini player and the '
      'bar, which can be seen', () {
    void check(Color card, String cover, {Color? accent}) {
      for (final (place, ground) in [
        (VisualizerPlace.card, card),
        (VisualizerPlace.bar, Palette.canvas),
      ]) {
        final colors = LookColors.of(accent ?? Palette.accent, ground);
        // From its faintest to its strongest.
        for (final depth in [0.0, 0.55, 0.7, 0.85, 1.0]) {
          final ink = Look.inkOf(colors, place, depth);
          final reason = '$cover, ${place.name}, depth $depth';
          expect(Palette.text, readableOn(ink), reason: reason);
          expect(Palette.textSecondary, readableOn(ink), reason: reason);
        }
        // At its strongest, not so close to what it is on as to be lost.
        expect(
          contrast(Look.inkOf(colors, place, 1), ground),
          greaterThan(1.25),
          reason: '$cover, ${place.name}',
        );
      }
    }

    for (var hue = 0; hue < 360; hue += 15) {
      for (final chroma in [0, 16, 40, 90]) {
        for (final tone in [20, 50, 85]) {
          final colors = ArtColors.from(
            Hct.from(
              hue.toDouble(),
              chroma.toDouble(),
              tone.toDouble(),
            ).toInt(),
          );
          check(
            colors.tint,
            'hue $hue, chroma $chroma, tone $tone',
            accent: colors.accent,
          );
        }
      }
    }
    // A card with no cover.
    check(Palette.selected, 'no cover');
  });

  test('and on the colors of pages without a cover', () {
    for (final tint in [const Color(0xFF2E2E2E), const Color(0xFF24316A)]) {
      expect(Palette.text, readableOn(tint));
      expect(Palette.textSecondary, readableOn(tint));
    }
  });
}
