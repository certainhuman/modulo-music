// The app's small moving marks: the shades they are drawn in, that each
// draws at every moment and size without a hitch, that what plays comes to
// rest when the music does, and that a list pulled down far enough loads
// again.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrades_status.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/shades.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/pull_to_refresh.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/widgets/song_line.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return ((x > y ? x : y) + 0.05) / ((x > y ? y : x) + 0.05);
}

Future<void> _show(WidgetTester tester, Widget child, {bool still = false}) =>
    tester.pumpWidget(
      MaterialApp(
        theme: moduloTheme(),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: still),
          child: Scaffold(body: Center(child: child)),
        ),
      ),
    );

void main() {
  group('shades', () {
    const colors = [
      Palette.accent,
      Color(0xFFF2B544),
      Color(0xFFE86A8D),
      Color(0xFF7BD88F),
      Color(0xFFB3B3B3),
      Palette.danger,
    ];

    test('run from deep to pale, with the color itself in the middle', () {
      for (final color in colors) {
        final shades = Shades.of(color);
        final run = [
          shades.deep,
          shades.dim,
          shades.base,
          shades.bright,
          shades.glow,
        ];
        expect(shades.base, color, reason: '$color');
        for (var i = 1; i < run.length; i++) {
          expect(
            run[i].computeLuminance(),
            greaterThan(run[i - 1].computeLuminance()),
            reason: '$color, shade $i',
          );
        }
        expect(shades.at(0), shades.deep);
        expect(shades.at(0.5), shades.base);
        expect(shades.at(1), shades.glow);
      }
    });

    test('have an ink that reads on the color and on what is paler', () {
      for (final color in colors) {
        final shades = Shades.of(color);
        for (final ground in [shades.base, shades.bright, shades.glow]) {
          expect(
            _contrast(shades.ink, ground),
            greaterThanOrEqualTo(4.5),
            reason: '$color on $ground',
          );
        }
      }
    });

    test('are worked out once for a color', () {
      expect(
        identical(Shades.of(Palette.accent), Shades.of(Palette.accent)),
        isTrue,
      );
    });
  });

  group('every mark draws', () {
    final marks = <String, Widget Function(double size)>{
      'the spinner': (size) => SmallSpinner(size: size),
      'the download, part way': (size) => SmallSpinner(size: size, value: 0.4),
      'the download, done': (size) => SmallSpinner(size: size, value: 1),
      'connecting': (size) => ConnectingMark(size: size),
      'waiting for an answer': (size) =>
          WaitingMark(color: Palette.accent, size: size),
      'music on the move': (size) => WaitingMark(
        color: Palette.accent,
        size: size,
        waitsFor: WaitsFor.move,
      ),
      'music on its way here': (size) => WaitingMark(
        color: Palette.text,
        size: size,
        waitsFor: WaitsFor.move,
        toHere: true,
      ),
      'what plays': (size) => PlayingMark(playing: true, size: size),
      'what is paused': (size) => PlayingMark(playing: false, size: size),
      'upgrades under way': (size) => SizedBox.square(
        dimension: size + 12,
        child: const UpgradesRing(parts: [0, 0.42, 1], color: Palette.accent),
      ),
      'many upgrades': (size) => SizedBox.square(
        dimension: size + 12,
        child: UpgradesRing(
          parts: [for (var i = 0; i < 20; i++) i / 20],
          color: Palette.accent,
        ),
      ),
      'how far along the song': (size) => SizedBox(
        width: size * 8,
        child: const SongLine(progress: 0.4, playing: true),
      ),
      'a page that loads': (size) => SizedBox(
        width: 320,
        height: 200,
        child: const SkeletonFill(child: SkeletonRows(count: 3)),
      ),
    };
    for (final MapEntry(key: name, value: build) in marks.entries) {
      testWidgets(name, (tester) async {
        for (final size in [9.6, 12.0, 16.0, 20.0, 28.0]) {
          await _show(tester, build(size));
          // Through more than one turn of whatever it does.
          for (var frame = 0; frame < 90; frame++) {
            await tester.pump(const Duration(milliseconds: 47));
          }
          expect(tester.takeException(), isNull);
        }
      });

      testWidgets('$name, still where little is to move', (tester) async {
        await _show(tester, build(16), still: true);
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
        // Nothing asks for another frame: it can be waited on to settle.
        expect(tester.binding.hasScheduledFrame, isFalse);
      });
    }
  });

  testWidgets('what plays comes to rest when the music pauses', (tester) async {
    await _show(tester, const PlayingMark(playing: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.binding.hasScheduledFrame, isTrue);

    await _show(tester, const PlayingMark(playing: false));
    // Its rays draw in, and then nothing moves.
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(find.bySemanticsLabel('Paused'), findsOneWidget);
  });

  group('pulling a list down', () {
    late int asked;
    late Completer<void> loaded;

    Future<void> list(WidgetTester tester, {bool still = false}) {
      asked = 0;
      loaded = Completer<void>();
      return _show(
        tester,
        PullToRefresh(
          onRefresh: () {
            asked++;
            return loaded.future;
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              for (var i = 0; i < 40; i++)
                SizedBox(height: 56, child: Text('Row $i')),
            ],
          ),
        ),
        still: still,
      );
    }

    testWidgets('far enough loads it again', (tester) async {
      await list(tester);
      final top = tester.getTopLeft(find.text('Row 0')).dy;

      await tester.drag(find.text('Row 3'), const Offset(0, 260));
      await tester.pump();
      expect(asked, 1);
      // While it loads the list waits lower down, under the string.
      await tester.pump(const Duration(seconds: 1));
      expect(tester.getTopLeft(find.text('Row 0')).dy, greaterThan(top + 20));
      expect(find.bySemanticsLabel('Refresh'), findsOneWidget);

      loaded.complete();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('Row 0')).dy, top);
      expect(asked, 1);

      // And again, once it is back.
      loaded = Completer<void>();
      await tester.drag(find.text('Row 3'), const Offset(0, 260));
      await tester.pump();
      expect(asked, 2);
      loaded.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('a little does not', (tester) async {
      await list(tester);
      final top = tester.getTopLeft(find.text('Row 0')).dy;
      await tester.drag(find.text('Row 3'), const Offset(0, 40));
      await tester.pumpAndSettle();
      expect(asked, 0);
      expect(tester.getTopLeft(find.text('Row 0')).dy, top);
    });

    testWidgets('nor does scrolling back up to the top', (tester) async {
      await list(tester);
      await tester.drag(find.text('Row 3'), const Offset(0, -600));
      await tester.pumpAndSettle();
      await tester.fling(find.byType(ListView), const Offset(0, 500), 3000);
      await tester.pumpAndSettle();
      expect(asked, 0);
    });

    testWidgets('and settles with little to move', (tester) async {
      await list(tester, still: true);
      await tester.drag(find.text('Row 3'), const Offset(0, 260));
      await tester.pump();
      expect(asked, 1);
      // Nothing keeps moving while it loads.
      await tester.pumpAndSettle();
      loaded.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
