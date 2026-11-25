// Names that open a page look like links when pointed at, wherever they
// are: a row, a page's header, the player.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/linked_text.dart';

/// The style of each part of the text, as drawn.
List<TextStyle?> _styles(WidgetTester tester) {
  final text = tester.widget<RichText>(find.byType(RichText)).text as TextSpan;
  final parts = (text.children!.single as TextSpan).children!;
  return [for (final part in parts) (part as TextSpan).style];
}

void main() {
  testWidgets('a name with a page is underlined while pointed at', (
    tester,
  ) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: LinkedText([
                LinkPart(
                  'Radiohead',
                  ArtistPlace(name: 'Radiohead', musicbrainzId: 'radiohead'),
                ),
                LinkPart(' · 1997'),
              ]),
            ),
          ),
        ),
      ),
    );
    expect(_styles(tester), [null, null]);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(700, 500));
    final start = tester.getTopLeft(find.byType(RichText));
    await mouse.moveTo(start + const Offset(10, 5));
    // Settles: pointing at a link does not redraw it over and over.
    await tester.pumpAndSettle();
    expect(_styles(tester).first?.decoration, TextDecoration.underline);
    expect(_styles(tester).last, isNull);

    // Over the words that lead nowhere, and away: as it was.
    await mouse.moveTo(
      tester.getTopRight(find.byType(RichText)) + const Offset(-5, 5),
    );
    // Settles: pointing at a link does not redraw it over and over.
    await tester.pumpAndSettle();
    expect(_styles(tester), [null, null]);
    await mouse.moveTo(const Offset(700, 500));
    // Settles: pointing at a link does not redraw it over and over.
    await tester.pumpAndSettle();
    expect(_styles(tester), [null, null]);
  });
}
