// The full player: over its cover blurred on a desktop, where Esc closes
// it; in its cover's color on a phone, where the cover is swiped to skip
// and the lyrics or what is up next take its place.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/shell/cover_flight.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/widgets/art_image.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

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
  await tapChip(tester, 'Playlists');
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
  await tapChip(tester, 'Playlists');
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
    testWidgets('it is over its cover, blurred, with no bar and no tabs', (
      tester,
    ) async {
      await _playFavorites(tester, desktop);

      expect(_inPlayer(find.byType(ImageFiltered)), findsOneWidget);
      // The cover and the lyrics fill the window, with what is up next
      // only once asked for: the rest is in desktop_player_test.dart.
      expect(_inPlayer(find.byType(NowPlayingBar)), findsNothing);
      expect(_inPlayer(find.byType(QueueView)), findsNothing);
      expect(_inPlayer(find.byType(TabBar)), findsNothing);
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

    testWidgets('back, from the lyrics or what is up next, shows the cover '
        'again; from the cover, it closes the player', (tester) async {
      await _playFavorites(tester, phone);
      await tester.tap(_pill('Up next'));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(_inPlayer(find.byType(QueueView)), findsNothing);
      expect(_inPlayer(find.byType(SeekBar)), findsOneWidget);

      await tester.tap(_pill('Lyrics'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(_inPlayer(find.byType(LyricsView)), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('what is said in passing floats over the controls at the '
        'foot, not on them, folded or not', (tester) async {
      await _playFavorites(tester, phone);
      Future<Rect> say(String words) async {
        ScaffoldMessenger.of(tester.element(find.byType(FullPlayer)))
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(words)));
        await tester.pumpAndSettle();
        return tester.getRect(find.byType(SnackBar));
      }

      final seekBar = tester.getRect(_inPlayer(find.byType(SeekBar)));
      var said = await say('Added "Paranoid Android" to "Mix".');
      expect(said.bottom, lessThanOrEqualTo(seekBar.top));
      // Just over them, under the cover.
      expect(said.bottom, greaterThan(seekBar.top - 200));

      await tester.tap(_pill('Up next'));
      await tester.pumpAndSettle();
      final pause = tester.getRect(_inPlayer(find.byTooltip('Pause')));
      said = await say('Added "Night Drive" to "Mix".');
      expect(said.bottom, lessThanOrEqualTo(pause.top));
      expect(said.bottom, greaterThan(pause.top - 120));
    });

    for (final motion in [false, true]) {
      testWidgets('with nothing playing, it is thrown down and away as when '
          'something plays${motion ? ', moving' : ''}', (tester) async {
        await pumpApp(tester, phone, motion: motion);
        unawaited(showFullPlayer(tester.element(find.byType(Scaffold).first)));
        await _run(tester);
        expect(_inPlayer(find.text('Nothing playing')), findsOneWidget);

        await tester.fling(
          _inPlayer(find.text('Nothing playing')),
          const Offset(0, 300),
          1500,
        );
        await _run(tester);
        expect(find.byType(FullPlayer), findsNothing);
      });
    }

    testWidgets('going from controlling another device to this one with '
        'nothing playing, and back, the devices stay where they are: only '
        'what plays changes under them', (tester) async {
      final server = FakeServer();
      server.devices.setDevice(
        'pc',
        name: 'studio-pc',
        state: fakePlayerState(),
      );
      await pumpApp(tester, phone, server: server, motion: true);
      final container = _containerOf(tester);
      final sync = container.read(playbackSyncProvider);
      final pc = container.read(devicesProvider).devices['pc']!;
      await sync.control(pc);
      await _run(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);
      await tester.tap(_inPlayer(find.byType(DevicesButton)).first);
      await _run(tester);
      final list = _inPlayer(find.byType(DevicesList));
      final thisDevice = find.descendant(
        of: list,
        matching: find.text('studio-pc'),
      );
      final where = tester.getRect(list);
      final first = tester.getRect(thisDevice.first);
      final play = tester.getRect(_inPlayer(find.byTooltip('Pause')));

      sync.controlThisDevice();
      await _run(tester);
      expect(_inPlayer(find.text('Nothing playing')), findsOneWidget);
      expect(tester.getRect(list), where);
      expect(tester.getRect(thisDevice.first), first);
      // Play, with nothing to play, where pause was.
      expect(tester.getRect(_inPlayer(find.byTooltip('Play'))), play);

      await sync.control(pc);
      await _run(tester);
      expect(_inPlayer(find.text('Nothing playing')), findsNothing);
      expect(tester.getRect(list), where);
      expect(tester.getRect(thisDevice.first), first);
      expect(tester.takeException(), isNull);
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

      await tapChip(tester, 'Playlists');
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
