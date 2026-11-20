// Getting around with a finger: pages dragged back, the library's lists and
// the queue swiped through, the player dragged up and down; and what moves
// as they do. Each has a button that does the same, which the other tests
// press.
//
// Most of these run as the rest do, with as little motion as can be, where
// a gesture still does its job. Those marked "moving" run as the app does
// for everyone else, frame by frame, so that what is on the way from one
// place to another is seen, and checked for what it tells assistive
// technology.

import 'dart:ui' show SemanticsAction;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/widgets/art_flight.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _row(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(ListTile));

bool _chosen(WidgetTester tester, String label) =>
    tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label)).selected;

Future<void> _openOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  expect(find.text('Airbag'), findsOneWidget);
}

/// Lets [time] pass a frame at a time. With music playing and things
/// moving there is always something on the move, so nothing ever settles.
Future<void> _run(
  WidgetTester tester, [
  Duration time = const Duration(seconds: 1),
]) async {
  const frame = Duration(milliseconds: 16);
  for (var passed = Duration.zero; passed < time; passed += frame) {
    await tester.pump(frame);
  }
}

/// Plays Paranoid Android, then Night Drive, from favourites, and then
/// Karma Police if [three].
Future<TestApp> _playFavourites(
  WidgetTester tester, {
  bool motion = false,
  bool three = false,
}) async {
  final server = FakeServer()
    ..favourites.addAll([
      paranoidAndroidTrackId,
      nightDriveTrackId,
      if (three) karmaPoliceTrackId,
    ]);
  // Fetched since the recordings were made, so it has audio to queue.
  if (three) server.fetched.add(karmaPoliceTrackId);
  final app = await pumpApp(tester, phone, server: server, motion: motion);
  await tester.tap(chip('Playlists'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Favourite songs'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await _run(tester);
  return app;
}

/// What Android says of its back gesture, as the engine passes it on.
Future<void> _backGesture(
  WidgetTester tester,
  String says, {
  double? progress,
}) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
  'flutter/backgesture',
  const StandardMethodCodec().encodeMethodCall(
    MethodCall(
      says,
      progress == null
          ? null
          : {
              'touchOffset': [8.0, 400.0],
              'progress': progress,
              'swipeEdge': 0,
            },
    ),
  ),
  (_) {},
);

void main() {
  group('a page open over another', () {
    testWidgets('is dragged back by a finger', (tester) async {
      await pumpApp(tester, phone);
      await _openOkComputer(tester);

      await tester.drag(find.text('Airbag'), const Offset(300, 0));
      await tester.pumpAndSettle();

      expect(find.text('Fixtures'), findsOneWidget);
      expect(find.text('Airbag'), findsNothing);
      expect(find.byTooltip('Back'), findsNothing);
    });

    testWidgets('is flicked back', (tester) async {
      await pumpApp(tester, phone);
      await _openOkComputer(tester);

      await tester.fling(find.text('Airbag'), const Offset(90, 0), 1200);
      await tester.pumpAndSettle();

      expect(find.text('Fixtures'), findsOneWidget);
      expect(find.text('Airbag'), findsNothing);
    });

    testWidgets('stays for a short drag, a drag the other way, and a mouse', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await _openOkComputer(tester);

      await tester.drag(find.text('Airbag'), const Offset(90, 0));
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsOneWidget);

      await tester.drag(find.text('Airbag'), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsOneWidget);

      await tester.drag(
        find.text('Airbag'),
        const Offset(300, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsOneWidget);
      expect(find.text('Fixtures'), findsNothing);
    });

    testWidgets('in a wide window, is not dragged anywhere', (tester) async {
      await pumpApp(tester, desktop);
      await _openOkComputer(tester);

      await tester.drag(find.text('Airbag'), const Offset(700, 0));
      await tester.pumpAndSettle();

      expect(find.text('Airbag'), findsOneWidget);
    });

    testWidgets('is kept under the next, scrolled where it was', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await _openOkComputer(tester);
      // The last track is below the fold until the list is scrolled.
      expect(find.text('The Tourist'), findsNothing);
      await scrollTo(tester, _row('Lucky'));
      await tester.tap(
        find.descendant(of: _row('Lucky'), matching: find.byTooltip('More')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Go to artist'));
      await tester.pumpAndSettle();
      expect(find.text('Lucky'), findsNothing);

      await tester.fling(
        find.byTooltip('Back'),
        const Offset(120, 300),
        1200,
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();

      expect(find.text('Lucky'), findsOneWidget);
    });

    testWidgets('moving: slides in over the one before, and back off it', (
      tester,
    ) async {
      await pumpApp(tester, phone, motion: true);

      await tester.tap(find.text('OK Computer'));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 80));
      // On its way in from the right, the library still under it.
      final onTheWay = tester.getTopLeft(find.text('Airbag')).dx;
      expect(find.text('Fixtures'), findsOneWidget);
      await tester.pumpAndSettle();
      final atRest = tester.getTopLeft(find.text('Airbag')).dx;
      expect(onTheWay, greaterThan(atRest + 20));
      expect(find.text('Fixtures'), findsNothing);

      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 200));
      expect(
        tester.getTopLeft(find.text('Airbag')).dx,
        greaterThan(atRest + 20),
      );
      expect(find.text('Fixtures'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsNothing);
    });

    testWidgets('moving: follows the finger, over what is under it', (
      tester,
    ) async {
      await pumpApp(tester, phone, motion: true);
      await _openOkComputer(tester);
      final atRest = tester.getTopLeft(find.text('Airbag')).dx;

      final finger = await tester.startGesture(
        tester.getCenter(find.text('Airbag')),
      );
      await finger.moveBy(const Offset(40, 0));
      await tester.pump();
      await finger.moveBy(const Offset(100, 0));
      await tester.pump();
      // As far over as the finger has gone since the drag began.
      expect(
        tester.getTopLeft(find.text('Airbag')).dx,
        closeTo(atRest + 100, 25),
      );
      expect(find.text('Fixtures'), findsOneWidget);

      // Let go before half way, it goes back to where it was.
      await finger.up();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('Airbag')).dx, atRest);
      expect(find.text('Fixtures'), findsNothing);

      // Past half way, it goes.
      final again = await tester.startGesture(
        tester.getCenter(find.text('Airbag')),
      );
      await again.moveBy(const Offset(40, 0));
      await tester.pump();
      await again.moveBy(const Offset(230, 0));
      await tester.pump();
      await again.up();
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsNothing);
      expect(find.text('Fixtures'), findsOneWidget);
    });

    testWidgets('moving: Android\'s back gesture shows what is under it', (
      tester,
    ) async {
      await pumpApp(tester, phone, motion: true);
      await _openOkComputer(tester);
      final atRest = tester.getRect(find.text('Airbag'));

      await _backGesture(tester, 'startBackGesture', progress: 0);
      await _backGesture(tester, 'updateBackGestureProgress', progress: 0.8);
      await tester.pump();
      // Smaller, with the library showing around it.
      expect(tester.getRect(find.text('Airbag')).width, lessThan(atRest.width));
      expect(find.text('Fixtures'), findsOneWidget);

      // Thought better of: back where it was.
      await _backGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('Airbag')), atRest);
      expect(find.text('Fixtures'), findsNothing);

      // And gone through with.
      await _backGesture(tester, 'startBackGesture', progress: 0);
      await _backGesture(tester, 'updateBackGestureProgress', progress: 1);
      await tester.pump();
      await _backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsNothing);
      expect(find.text('Fixtures'), findsOneWidget);
    });

    testWidgets('leaves a drag from the edge of the screen to the system', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      // As where Android is got around by gestures, its own for going back
      // starting at either edge.
      tester.view.systemGestureInsets = const FakeViewPadding(
        left: 32,
        right: 32,
      );
      await tester.pump();
      await _openOkComputer(tester);

      await tester.dragFrom(const Offset(8, 500), const Offset(300, 0));
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsOneWidget);

      // From further in, the drag is the app's.
      await tester.dragFrom(const Offset(60, 500), const Offset(300, 0));
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsNothing);
    });

    testWidgets('moving: Android\'s back gesture takes over from a finger '
        'that had begun to drag', (tester) async {
      await pumpApp(tester, phone, motion: true);
      await _openOkComputer(tester);
      final atRest = tester.getRect(find.text('Airbag'));

      final finger = await tester.startGesture(
        tester.getCenter(find.text('Airbag')),
      );
      await finger.moveBy(const Offset(40, 0));
      await tester.pump();
      await finger.moveBy(const Offset(60, 0));
      await tester.pump();
      expect(
        tester.getRect(find.text('Airbag')).left,
        greaterThan(atRest.left),
      );

      await _backGesture(tester, 'startBackGesture', progress: 0);
      await _backGesture(tester, 'updateBackGestureProgress', progress: 0.8);
      await tester.pump();
      // Where the system's gesture has it now, not the finger.
      expect(tester.getRect(find.text('Airbag')).width, lessThan(atRest.width));
      await finger.moveBy(const Offset(100, 0));
      await tester.pump();
      expect(
        tester.getRect(find.text('Airbag')).left,
        lessThan(atRest.left + 60),
      );

      await finger.cancel();
      await _backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsNothing);
      expect(find.text('Fixtures'), findsOneWidget);
    });

    testWidgets('Android\'s back gesture goes back with nothing moving', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await _openOkComputer(tester);

      await _backGesture(tester, 'startBackGesture', progress: 0);
      await _backGesture(tester, 'updateBackGestureProgress', progress: 1);
      await _backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();

      expect(find.text('Airbag'), findsNothing);
      expect(find.text('Fixtures'), findsOneWidget);
    });
  });

  group('the library\'s lists', () {
    testWidgets('are swiped from one to the next, and back', (tester) async {
      await pumpApp(tester, phone);
      expect(_chosen(tester, 'Albums'), isTrue);

      await tester.fling(find.text('OK Computer'), const Offset(-200, 0), 1200);
      await tester.pumpAndSettle();
      expect(_chosen(tester, 'Artists'), isTrue);
      expect(find.text('Radiohead'), findsOneWidget);
      expect(find.text('OK Computer'), findsNothing);

      await tester.fling(find.text('Radiohead'), const Offset(200, 0), 1200);
      await tester.pumpAndSettle();
      expect(_chosen(tester, 'Albums'), isTrue);
      expect(find.text('OK Computer'), findsOneWidget);
    });

    testWidgets('are still chosen by their chips, any of them', (tester) async {
      await pumpApp(tester, phone);

      await tester.tap(chip('Playlists'));
      await tester.pumpAndSettle();
      expect(_chosen(tester, 'Playlists'), isTrue);
      expect(find.text('OK Computer'), findsNothing);

      // And swiped on from where a chip led.
      await tester.fling(pageList, const Offset(200, 0), 1200);
      await tester.pumpAndSettle();
      expect(_chosen(tester, 'Songs'), isTrue);
    });

    testWidgets('in a wide window, are not swiped', (tester) async {
      await pumpApp(tester, desktop);

      await tester.fling(find.text('OK Computer'), const Offset(-400, 0), 1200);
      await tester.pumpAndSettle();

      expect(_chosen(tester, 'Albums'), isTrue);
      expect(find.text('OK Computer'), findsOneWidget);
    });

    testWidgets('moving: the next comes in beside the one before', (
      tester,
    ) async {
      await pumpApp(tester, phone, motion: true);

      await tester.tap(chip('Artists'));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 80));
      // Both on screen, one leaving as the other arrives.
      expect(find.text('OK Computer'), findsOneWidget);
      expect(find.text('Radiohead'), findsWidgets);

      await tester.pumpAndSettle();
      expect(_chosen(tester, 'Artists'), isTrue);
      expect(find.text('OK Computer'), findsNothing);
    });
  });

  group('a section', () {
    testWidgets('is as it was left when come back to', (tester) async {
      await pumpApp(tester, phone);
      await _openOkComputer(tester);
      await scrollTo(tester, _row('Lucky'));

      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      expect(find.text('Lucky'), findsNothing);
      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();

      expect(find.text('Lucky'), findsOneWidget);
    });

    testWidgets('moving: fades out as the one gone to fades in', (
      tester,
    ) async {
      await pumpApp(tester, phone, motion: true);

      await tester.tap(inNavigation('Search'));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 60));
      expect(find.byType(LibraryPage), findsOneWidget);
      expect(find.byType(SearchPage), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.byType(LibraryPage), findsNothing);
      expect(find.byType(SearchPage), findsOneWidget);
    });
  });

  group('the player', () {
    testWidgets('comes up when the mini player is dragged up', (tester) async {
      await _playFavourites(tester);

      await tester.drag(find.byType(NowPlayingBar), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(find.byType(FullPlayer), findsOneWidget);
    });

    testWidgets('does not when it is dragged down, or by a mouse', (
      tester,
    ) async {
      await _playFavourites(tester);

      await tester.drag(find.byType(NowPlayingBar), const Offset(0, 60));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);

      await tester.drag(
        find.byType(NowPlayingBar),
        const Offset(0, -200),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('goes back down when dragged down', (tester) async {
      await _playFavourites(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();

      await tester.drag(find.text('PLAYING FROM ALBUM'), const Offset(0, 300));
      await tester.pumpAndSettle();

      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('stays when what is up next is scrolled', (tester) async {
      await _playFavourites(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Up next').last);
      await tester.pumpAndSettle();

      await tester.drag(find.byType(QueueView), const Offset(0, 300));
      await tester.pumpAndSettle();

      expect(find.byType(FullPlayer), findsOneWidget);
    });

    testWidgets('moving: comes up with the finger, and stays if let go high', (
      tester,
    ) async {
      await _playFavourites(tester, motion: true);

      final finger = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      await finger.moveBy(const Offset(0, -40));
      await tester.pump();
      await finger.moveBy(const Offset(0, -260));
      await _run(tester, const Duration(milliseconds: 100));
      // Part of the way up, where the finger has it.
      final top = tester.getTopLeft(find.byType(FullPlayer)).dy;
      expect(top, greaterThan(phone.height * 0.4));
      expect(top, lessThan(phone.height * 0.9));
      // Its cover is on the way up from the mini player's.
      expect(find.byType(NowPlayingBar), findsOneWidget);

      await finger.moveBy(const Offset(0, -260));
      await tester.pump();
      await finger.up();
      await _run(tester);
      expect(tester.getTopLeft(find.byType(FullPlayer)).dy, 0);
      expect(find.byType(NowPlayingBar), findsNothing);
    });

    testWidgets('moving: goes back down if let go low', (tester) async {
      await _playFavourites(tester, motion: true);

      final finger = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      await finger.moveBy(const Offset(0, -40));
      await tester.pump();
      await finger.moveBy(const Offset(0, -120));
      await _run(tester, const Duration(milliseconds: 100));
      expect(find.byType(FullPlayer), findsOneWidget);

      await finger.up();
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.byType(NowPlayingBar), findsOneWidget);
    });

    testWidgets('moving: a flick up opens it', (tester) async {
      await _playFavourites(tester, motion: true);

      await tester.fling(find.byType(NowPlayingBar), const Offset(0, -80), 900);
      await _run(tester);

      expect(tester.getTopLeft(find.byType(FullPlayer)).dy, 0);
    });

    testWidgets('moving: goes down with the finger, or springs back', (
      tester,
    ) async {
      await _playFavourites(tester, motion: true);
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);
      expect(tester.getTopLeft(find.byType(FullPlayer)).dy, 0);

      // A little way and let go: back up.
      final finger = await tester.startGesture(
        tester.getCenter(find.text('PLAYING FROM ALBUM')),
      );
      await finger.moveBy(const Offset(0, 40));
      await tester.pump();
      await finger.moveBy(const Offset(0, 150));
      await _run(tester, const Duration(milliseconds: 100));
      expect(tester.getTopLeft(find.byType(FullPlayer)).dy, closeTo(150, 45));
      await finger.up();
      await _run(tester);
      expect(tester.getTopLeft(find.byType(FullPlayer)).dy, 0);

      // Most of the way: gone.
      final again = await tester.startGesture(
        tester.getCenter(find.text('PLAYING FROM ALBUM')),
      );
      await again.moveBy(const Offset(0, 40));
      await tester.pump();
      await again.moveBy(const Offset(0, 500));
      await _run(tester, const Duration(milliseconds: 100));
      await again.up();
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.byType(NowPlayingBar), findsOneWidget);
    });

    testWidgets('moving: slides up from the foot when tapped open', (
      tester,
    ) async {
      await _playFavourites(tester, motion: true);

      await tester.tap(find.byType(NowPlayingBar));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 100));
      expect(tester.getTopLeft(find.byType(FullPlayer)).dy, greaterThan(50));
      await _run(tester);
      expect(tester.getTopLeft(find.byType(FullPlayer)).dy, 0);

      await tester.tap(find.byTooltip('Close the player'));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 200));
      expect(tester.getTopLeft(find.byType(FullPlayer)).dy, greaterThan(50));
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('Android\'s back gesture closes it before going back a page', (
      tester,
    ) async {
      await _playFavourites(tester, motion: true);
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);

      await _backGesture(tester, 'startBackGesture', progress: 0);
      await _backGesture(tester, 'updateBackGestureProgress', progress: 1);
      await _backGesture(tester, 'commitBackGesture');
      await _run(tester);

      expect(find.byType(FullPlayer), findsNothing);
      // Favourite songs is still open under where it was.
      expect(find.byTooltip('Back'), findsOneWidget);
    });
  });

  group('the mini player', () {
    testWidgets('is swiped on to the next track, and back', (tester) async {
      final app = await _playFavourites(tester);
      final playing = find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.text('Paranoid Android'),
      );

      await tester.fling(playing, const Offset(-200, 0), 1200);
      await tester.pumpAndSettle();
      expect(app.engine.calls, contains('next'));
      expect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.text('Night Drive'),
        ),
        findsOneWidget,
      );

      await tester.fling(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.text('Night Drive'),
        ),
        const Offset(200, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(app.engine.calls, contains('previous'));
      expect(playing, findsOneWidget);
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('follows the player on to the next track', (tester) async {
      final app = await _playFavourites(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Next').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Close the player'));
      await tester.pumpAndSettle();

      expect(app.engine.calls, contains('next'));
      expect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.text('Night Drive'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('moving: follows the player through the queue while out of '
        'sight under it', (tester) async {
      // Under the full player nothing it shows can move, and on the second
      // track it had to catch up all at once, which it took for a swipe
      // back to the first and played that again.
      final app = await _playFavourites(tester, motion: true, three: true);
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);

      app.engine.finishTrack();
      await _run(tester);
      app.engine.finishTrack();
      await _run(tester);

      expect(app.engine.calls, everyElement(isNot(startsWith('jump'))));
      expect(app.engine.current, 2);
      await tester.tap(find.byTooltip('Close the player'));
      await _run(tester);
      expect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.text('Karma Police'),
        ),
        findsOneWidget,
      );
      expect(app.engine.current, 2);
    });

    testWidgets('still says what is playing, as a button that opens it', (
      tester,
    ) async {
      await _playFavourites(tester);

      final card = find.semantics.byPredicate(
        (node) =>
            node.label.contains('Paranoid Android') &&
            node.label.contains('Radiohead') &&
            node.getSemanticsData().hasAction(SemanticsAction.tap),
      );
      expect(card, findsOneWidget);
    });
  });

  group('a cover', () {
    testWidgets('moving: goes from where it was tapped to the top of its '
        'page, and back', (tester) async {
      await pumpApp(tester, phone, motion: true);

      await tester.tap(find.text('OK Computer'));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 80));
      expect(find.byType(ArtInFlight), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byType(ArtInFlight), findsNothing);

      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 80));
      expect(find.byType(ArtInFlight), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byType(ArtInFlight), findsNothing);
    });

    testWidgets('moving: comes back with a finger dragging its page away', (
      tester,
    ) async {
      await pumpApp(tester, phone, motion: true);
      await _openOkComputer(tester);

      final finger = await tester.startGesture(
        tester.getCenter(find.text('Airbag')),
      );
      await finger.moveBy(const Offset(40, 0));
      await tester.pump();
      await finger.moveBy(const Offset(100, 0));
      await tester.pump();
      expect(find.byType(ArtInFlight), findsOneWidget);

      await finger.up();
      await tester.pumpAndSettle();
      expect(find.byType(ArtInFlight), findsNothing);
    });

    testWidgets('stays put with nothing moving, and in a wide window', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await tester.tap(find.text('OK Computer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(ArtInFlight), findsNothing);
      await tester.pumpAndSettle();

      await pumpApp(tester, desktop, motion: true);
      await tester.tap(find.text('OK Computer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(ArtInFlight), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsOneWidget);
    });
  });

  // Where the engine is strictest about what assistive technology is told:
  // every frame of each of these is checked for that.
  testWidgets('moving, in a wide window: pages, sections and the player fade '
      'in where they are', (tester) async {
    await pumpApp(tester, desktop, motion: true);

    await tester.tap(find.text('OK Computer'));
    await tester.pump();
    await _run(tester, const Duration(milliseconds: 80));
    final onTheWay = tester.getTopLeft(find.text('Airbag'));
    expect(find.text('Fixtures'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Airbag')), onTheWay);
    expect(find.text('Fixtures'), findsNothing);

    await tester.tap(find.text('Paranoid Android'));
    await _run(tester);
    await tester.tap(find.byTooltip('Full-screen player'));
    await tester.pump();
    await _run(tester, const Duration(milliseconds: 100));
    expect(tester.getTopLeft(find.byType(FullPlayer)), Offset.zero);
    await _run(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _run(tester);
    expect(find.byType(FullPlayer), findsNothing);

    await tester.tap(inNavigation('Home'));
    await _run(tester);
    expect(find.text('Airbag'), findsNothing);
    await tester.tap(inNavigation('Library'));
    await _run(tester);
    expect(find.text('Airbag'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await _run(tester);
    expect(find.text('Airbag'), findsNothing);
    expect(find.text('Fixtures'), findsOneWidget);
  });
}
