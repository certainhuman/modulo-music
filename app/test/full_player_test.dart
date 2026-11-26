// The full player: over its cover blurred on a desktop, where Esc closes
// it; in its cover's color on a phone, where the cover is swiped to skip
// and the lyrics or what is up next take its place.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/widgets/art_image.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _inPlayer(Finder finder) =>
    find.descendant(of: find.byType(FullPlayer), matching: finder);

/// The button on a phone's player that shows [label] in the cover's place.
Finder _pill(String label) => orPlayerIcon(
  label,
  _inPlayer(
    find
        .ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (widget) => widget is ButtonStyleButton,
          ),
        )
        .first,
  ),
);

/// Plays Paranoid Android, then Night Drive, from favorites, and opens
/// the player.
Future<TestApp> _playFavorites(WidgetTester tester, Size size) async {
  final server = FakeServer()
    ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]);
  final app = await pumpApp(tester, size, server: server);
  await tester.tap(chip('Playlists'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Favorite songs'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  if (size == desktop) {
    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byTooltip('Open the player'),
      ),
    );
  } else {
    await tester.tap(find.byType(NowPlayingBar));
  }
  await tester.pumpAndSettle();
  return app;
}

void main() {
  group('on a desktop', () {
    testWidgets('it is over its cover, blurred, and says where it plays from', (
      tester,
    ) async {
      await _playFavorites(tester, desktop);

      expect(_inPlayer(find.byType(ImageFiltered)), findsOneWidget);
      expect(_inPlayer(find.text('PLAYING FROM ALBUM')), findsOneWidget);
      expect(_inPlayer(find.widgetWithText(Tab, 'Up next')), findsOneWidget);
      expect(_inPlayer(find.widgetWithText(Tab, 'Lyrics')), findsOneWidget);
    });

    testWidgets('Esc closes it', (tester) async {
      await _playFavorites(tester, desktop);
      expect(find.byType(FullPlayer), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
    });
  });

  group('on a phone', () {
    testWidgets('the cover is swiped to go on, and back', (tester) async {
      final app = await _playFavorites(tester, phone);
      final cover = _inPlayer(find.byType(ArtImage));

      await tester.fling(cover, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      expect(app.engine.calls, contains('next'));

      await tester.fling(cover, const Offset(300, 0), 1000);
      await tester.pumpAndSettle();
      expect(app.engine.calls, contains('previous'));
    });

    testWidgets('the lyrics take the cover\'s place, and the rest of the '
        'player folds under them', (tester) async {
      await _playFavorites(tester, phone);
      expect(_inPlayer(find.byType(LyricsView)), findsNothing);
      final room = tester.getSize(find.byType(AnimatedSwitcher).first).height;

      await tester.tap(_pill('Lyrics'));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
      // Folded: the names on a line, play and next, but no seek bar,
      // previous, shuffle or repeat, and the lyrics have the room.
      expect(_inPlayer(find.byTooltip('Pause')), findsOneWidget);
      expect(_inPlayer(find.byTooltip('Next')), findsOneWidget);
      expect(_inPlayer(find.byType(SeekBar)), findsNothing);
      expect(_inPlayer(find.byTooltip('Previous')), findsNothing);
      expect(_inPlayer(find.byTooltip('Shuffle up next')), findsNothing);
      expect(_inPlayer(find.text('Paranoid Android')), findsWidgets);
      expect(
        tester.getSize(find.byType(AnimatedSwitcher).first).height,
        greaterThan(room + 100),
      );
      // Its buttons at the foot are still there to go elsewhere.
      expect(_pill('Up next'), findsOneWidget);

      // Up next instead, then the cover again.
      await tester.tap(_pill('Up next'));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsOneWidget);
      await tester.tap(_pill('Up next'));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsNothing);
      expect(_inPlayer(find.text('PLAYING FROM ALBUM')), findsOneWidget);
      // Unfolded with the cover.
      expect(_inPlayer(find.byType(SeekBar)), findsOneWidget);
      expect(_inPlayer(find.byTooltip('Previous')), findsOneWidget);
    });

    testWidgets('it folds and unfolds in one smooth movement, the names '
        'gliding between their places', (tester) async {
      final server = FakeServer()
        ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]);
      await pumpApp(tester, phone, server: server, motion: true);
      Future<void> wait() async {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      }

      await tester.tap(chip('Playlists'));
      await wait();
      await tester.tap(find.text('Favorite songs'));
      await wait();
      await tester.tap(find.text('Paranoid Android'));
      await wait();
      await tester.tap(find.byType(NowPlayingBar));
      await wait();
      final fold = find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString() == '_Fold',
      );
      final full = tester.getSize(fold).height;

      // Folding: the height eases down, never jumping, and what leaves is
      // not pressed on the way.
      await tester.tap(_pill('Lyrics'));
      final heights = <double>[];
      for (var frame = 0; frame < 16; frame++) {
        await tester.pump(const Duration(milliseconds: 30));
        heights.add(tester.getSize(fold).height);
        if (frame == 6) {
          expect(
            _inPlayer(find.byTooltip('Previous')).hitTestable(),
            findsNothing,
          );
        }
      }
      final folded = heights.last;
      expect(folded, lessThan(full - 100));
      for (var frame = 1; frame < heights.length; frame++) {
        expect(heights[frame], lessThanOrEqualTo(heights[frame - 1]));
        expect(heights[frame - 1] - heights[frame], lessThan(40));
      }
      // At rest, only the folded layout is there.
      await wait();
      expect(_inPlayer(find.byType(SeekBar)), findsNothing);
      expect(_inPlayer(find.text('Paranoid Android')), findsOneWidget);

      // And back.
      await tester.tap(_pill('Lyrics'));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 200));
      final between = tester.getSize(fold).height;
      expect(between, greaterThan(folded));
      expect(between, lessThan(full));
      // Of the layout as high as it is coming to be, what is over its top
      // is cut off on the way; at rest, nothing is.
      PaintPattern cuts() =>
          paints..clipRect(rect: Offset.zero & tester.getSize(fold));
      expect(tester.renderObject(fold), cuts());
      await wait();
      expect(tester.getSize(fold).height, full);
      expect(tester.renderObject(fold), isNot(cuts()));
      expect(_inPlayer(find.byType(SeekBar)), findsOneWidget);
      expect(_inPlayer(find.text('Paranoid Android')), findsOneWidget);
    });
  });
}
