// The app's name, centered on its letters to sit beside the window's
// buttons: the middle of what its letters reach, from the baseline to the
// tops of the d and the l, is the middle of its box, to within the half
// pixel the baseline is rounded by and the little the round letters dip
// below it, at any size and text size. Drawn in Figtree, as the app draws
// it, and measured from the pixels, which differ a little from one
// system's font rendering to another's.

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/typography.dart';
import 'package:modulo/widgets/wordmark.dart';

/// The top and bottom of its letters, drawn [size] at text [scale] in a box
/// [box] tall, from the box's top, in logical pixels.
Future<(double, double)> _letters(
  WidgetTester tester, {
  required double size,
  required double box,
  double scale = 1,
}) async {
  final boundary = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      theme: moduloTheme(),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Center(
          child: RepaintBoundary(
            key: boundary,
            child: ColoredBox(
              color: const Color(0xFF000000),
              child: Wordmark(size: size, centeredIn: box),
            ),
          ),
        ),
      ),
    ),
  );
  const ratio = 4.0;
  final render =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final rows = (await tester.runAsync(() async {
    final image = await render.toImage(pixelRatio: ratio);
    final bytes = await image.toByteData();
    return [
      for (var y = 0; y < image.height; y++)
        if (Iterable<int>.generate(image.width).any(
          // Lit more than halfway: the letters, white on black.
          (x) => bytes!.getUint8((y * image.width + x) * 4) > 128,
        ))
          y,
    ];
  }))!;
  return (rows.first / ratio, (rows.last + 1) / ratio);
}

void main() {
  setUpAll(() async {
    await (FontLoader(
      fontFamily,
    )..addFont(rootBundle.load('assets/fonts/Figtree-Variable.ttf'))).load();
  });

  for (final (size, scale) in [
    (24.0, 1.0),
    (24.0, 1.3),
    (24.0, 2.0),
    (17.0, 1.0),
    (31.0, 1.0),
    (44.0, 1.0),
  ]) {
    testWidgets('at $size and text ×$scale, its letters are its middle', (
      tester,
    ) async {
      const box = 56.0;
      final (top, bottom) = await _letters(
        tester,
        size: size,
        box: box,
        scale: scale,
      );
      final drawn = size * scale;
      // The baseline is drawn on a whole pixel, and the o and the u dip a
      // little below it, the more the larger they are drawn.
      expect((top + bottom) / 2, closeTo(box / 2, 0.5 + 0.01 * drawn));
      // As high as it takes them to be.
      expect(
        bottom - top,
        closeTo(Wordmark.lettersHeight * drawn, 0.03 * drawn),
      );
    });
  }
}
