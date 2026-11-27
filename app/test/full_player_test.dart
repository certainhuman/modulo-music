// The full player: over its cover blurred on a desktop, where Esc closes
// it; in its cover's color on a phone, where the cover is swiped to skip
// and the lyrics or what is up next take its place.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/cover_flight.dart';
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

/// Lets [time] pass a frame at a time, as music plays and things move.
Future<void> _run(
  WidgetTester tester, [
  Duration time = const Duration(seconds: 1),
]) async {
  const frame = Duration(milliseconds: 16);
  for (var passed = Duration.zero; passed < time; passed += frame) {
    await tester.pump(frame);
  }
}

/// Plays Paranoid Android from favorites on a desktop, as things move for
/// everyone else.
Future<TestApp> _playMoving(WidgetTester tester) async {
  final server = FakeServer()
    ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]);
  final app = await pumpApp(tester, desktop, server: server, motion: true);
  await tester.tap(chip('Playlists'));
  await _run(tester);
  await tester.tap(find.text('Favorite songs'));
  await _run(tester);
  await tester.tap(find.text('Paranoid Android'));
  await _run(tester);
  return app;
}

/// Where the player's cover is drawn: the largest picture in it, apart
/// from the one blurred behind it.
Rect _bigCover(WidgetTester tester) {
  final covers = _inPlayer(find.byType(ArtImage)).evaluate().where(
    (cover) => find
        .ancestor(
          of: find.byWidget(cover.widget),
          matching: find.byType(ImageFiltered),
        )
        .evaluate()
        .isEmpty,
  );
  final big = covers.reduce(
    (one, other) =>
        (one.widget as ArtImage).size >= (other.widget as ArtImage).size
        ? one
        : other,
  );
  return tester.getRect(find.byWidget(big.widget));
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

    testWidgets('its controls are under the cover, as wide as it, with play '
        'under its middle and the volume under them', (tester) async {
      final app = await _playFavorites(tester, desktop);
      final cover = _bigCover(tester);
      final seek = tester.getRect(_inPlayer(find.byType(SeekBar)));
      expect(seek.left, closeTo(cover.left, 0.5));
      expect(seek.right, closeTo(cover.right, 0.5));
      expect(seek.top, greaterThan(cover.bottom));

      final play = tester.getRect(_inPlayer(find.byTooltip('Pause')));
      expect(play.center.dx, closeTo(cover.center.dx, 0.5));
      expect(play.top, greaterThanOrEqualTo(seek.bottom));
      // Shuffle and repeat close by previous and next, either side alike.
      final shuffle = tester.getRect(_inPlayer(find.byTooltip('Shuffle')));
      final repeat = tester.getRect(_inPlayer(find.byTooltip('Repeat: off')));
      expect(shuffle.center.dy, closeTo(play.center.dy, 0.5));
      expect(
        play.center.dx - shuffle.center.dx,
        closeTo(repeat.center.dx - play.center.dx, 0.5),
      );
      expect(shuffle.left, greaterThan(cover.left));
      // Where the music is from, over the middle of the cover.
      expect(
        tester.getCenter(_inPlayer(find.text('PLAYING FROM ALBUM'))).dx,
        closeTo(cover.center.dx, 0.5),
      );

      // The volume, under them, as wide as they are: the player bar's is
      // under the player.
      final mute = tester.getRect(_inPlayer(find.byTooltip('Mute')));
      expect(mute.top, greaterThan(play.bottom));
      expect(mute.center.dx, closeTo(shuffle.center.dx, 0.5));
      final volume = _inPlayer(find.bySemanticsLabel('Volume'));
      expect(volume, findsOneWidget);
      final line = tester.getRect(_inPlayer(find.byType(Slider)).last);
      await tester.tapAt(Offset(line.left + line.width / 4, line.center.dy));
      await tester.pumpAndSettle();
      expect(app.engine.volume, closeTo(0.25, 0.02));
      await tester.tap(_inPlayer(find.byTooltip('Mute')));
      await tester.pumpAndSettle();
      expect(app.engine.volume, 0);
      expect(_inPlayer(find.byTooltip('Unmute')), findsOneWidget);
    });

    testWidgets('its seek bar and volume are thin lines, whose knobs come '
        'out while a pointer is over them', (tester) async {
      await _playFavorites(tester, desktop);
      final sliders = _inPlayer(find.byType(Slider));
      double knob(Finder slider) {
        final shape =
            SliderTheme.of(tester.element(slider)).thumbShape
                as RoundSliderThumbShape;
        return shape.enabledThumbRadius;
      }

      expect(knob(sliders.first), 0);
      expect(knob(sliders.last), 0);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(sliders.first));
      await tester.pumpAndSettle();
      expect(knob(sliders.first), greaterThan(0));
      expect(knob(sliders.last), 0);

      await mouse.moveTo(tester.getCenter(sliders.last));
      await tester.pumpAndSettle();
      expect(knob(sliders.first), 0);
      expect(knob(sliders.last), greaterThan(0));
    });

    testWidgets('moving: its cover comes out of the player bar\'s, which is '
        'not drawn on the way, and goes back into it', (tester) async {
      await _playMoving(tester);
      final origin = find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byType(PlayingCoverOrigin),
      );
      final small = tester.getRect(origin);

      await tester.tap(find.byTooltip('Full-screen player'));
      await _run(tester, const Duration(milliseconds: 160));
      final onTheWay = _bigCover(tester);
      expect(tester.renderObject(origin), paintsNothing);
      await _run(tester, const Duration(milliseconds: 400));
      final big = _bigCover(tester);
      expect(big.width, greaterThan(300));
      // Between the two, not yet the one size or the other.
      expect(onTheWay.width, inExclusiveRange(small.width, big.width));
      expect(onTheWay.left, inExclusiveRange(small.left - 1, big.left));
      expect(onTheWay.top, inExclusiveRange(big.top, small.top + 1));

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _run(tester, const Duration(milliseconds: 150));
      final goingBack = _bigCover(tester);
      expect(goingBack.width, inExclusiveRange(small.width, big.width));
      expect(tester.renderObject(origin), paintsNothing);
      await _run(tester, const Duration(milliseconds: 300));
      expect(find.byType(FullPlayer), findsNothing);
      expect(tester.renderObject(origin), isNot(paintsNothing));
    });

    testWidgets('moving: opened from the side panel\'s cover, it comes out of '
        'that one', (tester) async {
      await _playMoving(tester);
      await tester.tap(find.byTooltip('Now playing view'));
      await _run(tester, const Duration(milliseconds: 500));
      final pressed = find.byTooltip('Open the full-screen player');
      final panelCover = tester.getRect(
        find.descendant(of: pressed, matching: find.byType(PlayingCoverOrigin)),
      );

      await tester.tap(pressed);
      await _run(tester, const Duration(milliseconds: 32));
      final leaving = _bigCover(tester);
      // Near where it was pressed, at about its size, rather than at the
      // bar's small one.
      expect(leaving.width, greaterThan(panelCover.width * 0.8));
      expect(
        (leaving.center - panelCover.center).distance,
        lessThan(panelCover.width / 2),
      );
      await _run(tester, const Duration(milliseconds: 600));
      expect(find.byType(FullPlayer), findsOneWidget);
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
      expect(_inPlayer(find.byTooltip('Shuffle')), findsNothing);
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
