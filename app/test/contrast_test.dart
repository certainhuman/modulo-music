// Text is readable on everything it is set on, whatever colour a cover
// gives the page: at least 4.5 to 1, as WCAG asks of text at body size.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/shell/levels_backdrop.dart';
import 'package:modulo/theme/tokens.dart';

/// How far apart two colours are in lightness, from 1 (the same) to 21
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

  test('text is readable on the colour of any cover', () {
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
      // The playing row's title, on the page and over the colour.
      expect(colors.accent, readableOn(Palette.panel), reason: cover);
      expect(colors.accent, readableOn(colors.tint), reason: cover);
      // The play button's icon on the accent.
      expect(Palette.onAccent, readableOn(colors.accent), reason: cover);
    }
  });

  test('and on the bars behind the mini player, which can be seen', () {
    void check(Color card, String cover) {
      final bars = LevelsBackdrop.colorOn(card);
      expect(Palette.text, readableOn(bars), reason: cover);
      expect(Palette.textSecondary, readableOn(bars), reason: cover);
      // Not so close to the card as to be lost on it.
      expect(contrast(bars, card), greaterThan(1.25), reason: cover);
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
          check(colors.tint, 'hue $hue, chroma $chroma, tone $tone');
        }
      }
    }
    // A card with no cover.
    check(Palette.selected, 'no cover');
  });

  test('and on the colours of pages without a cover', () {
    for (final tint in [const Color(0xFF2E2E2E), const Color(0xFF5A2A1C)]) {
      expect(Palette.text, readableOn(tint));
      expect(Palette.textSecondary, readableOn(tint));
    }
  });
}
