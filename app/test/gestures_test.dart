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
import 'package:flutter/rendering.dart' show ShaderMaskLayer;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/player_morph.dart';
import 'package:modulo/shell/queue_view.dart';
import 'package:modulo/widgets/art_flight.dart';
import 'package:modulo/widgets/art_image.dart';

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

/// Plays Paranoid Android, then Night Drive, from favorites, and then
/// Karma Police if [three].
Future<TestApp> _playFavorites(
  WidgetTester tester, {
  bool motion = false,
  bool three = false,
}) async {
  final server = FakeServer()
    ..favorites.addAll([
      paranoidAndroidTrackId,
      nightDriveTrackId,
      if (three) karmaPoliceTrackId,
    ]);
  // Fetched since the recordings were made, so it has audio to queue.
  if (three) server.fetched.add(karmaPoliceTrackId);
  final app = await pumpApp(tester, phone, server: server, motion: motion);
  await tapChip(tester, 'Playlists');
  await tester.pumpAndSettle();
  await tester.tap(find.text('Favorite songs'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await _run(tester);
  return app;
}

/// The mini player as assistive technology is told of it: a button that
/// says what is playing, its [title] and then its [artist]. The song's row
/// says as much, after "Playing", and its album after that.
SemanticsFinder _miniPlayerSaying(String title, String artist) =>
    find.semantics.byPredicate(
      (node) =>
          node.label.startsWith('$title\n$artist') &&
          node.getSemanticsData().hasAction(SemanticsAction.tap),
    );

/// How far out of the mini player the full player is: 0 for in it, 1 for
/// all the way up.
double _risen(WidgetTester tester) =>
    tester.widget<PlayerMorph>(find.byType(PlayerMorph)).progress.value;

/// Where the mini player's card is, which the full player grows out of.
Rect _card(WidgetTester tester) => tester.getRect(find.byKey(miniPlayerCard));

/// Where the full player's cover is drawn, and at what size.
Rect _cover(WidgetTester tester) => tester.getRect(
  find.descendant(of: find.byType(FullPlayer), matching: find.byType(ArtImage)),
);

/// Where [text] is drawn in the mini player.
Rect _inMiniPlayer(WidgetTester tester, String text) => tester.getRect(
  find.descendant(of: find.byType(NowPlayingBar), matching: find.text(text)),
);

/// [text] in the full player: where it stands in the player once up,
/// which is listed after the mini player's likeness of it.
Finder _inPlayer(String text) => find
    .descendant(of: find.byType(FullPlayer), matching: find.text(text))
    .last;

/// What of [finder]'s widget is drawn: its bounds on screen, less what
/// anything it is drawn in cuts off.
Rect _drawn(WidgetTester tester, Finder finder) {
  final object = tester.renderObject(finder);
  var drawn = MatrixUtils.transformRect(
    object.getTransformTo(null),
    object.paintBounds,
  );
  var child = object;
  for (var parent = child.parent; parent != null; parent = parent.parent) {
    final clip = parent.describeApproximatePaintClip(child);
    if (clip != null) {
      drawn = drawn.intersect(
        MatrixUtils.transformRect(parent.getTransformTo(null), clip),
      );
    }
    child = parent;
  }
  return drawn;
}

Matcher _near(Rect rect, [double within = 1]) => within == 0
    ? equals(rect)
    : isA<Rect>()
          .having((it) => it.left, 'left', closeTo(rect.left, within))
          .having((it) => it.top, 'top', closeTo(rect.top, within))
          .having((it) => it.width, 'width', closeTo(rect.width, within))
          .having((it) => it.height, 'height', closeTo(rect.height, within));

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
      // On a phone a row's menu opens when it is held.
      await tester.longPress(_row('Lucky'));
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

      await tapChip(tester, 'Playlists');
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

      await tapChip(tester, 'Artists');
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
      await _playFavorites(tester);

      await tester.drag(find.byType(NowPlayingBar), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(find.byType(FullPlayer), findsOneWidget);
    });

    testWidgets('does not when it is dragged down, or by a mouse', (
      tester,
    ) async {
      await _playFavorites(tester);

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
      await _playFavorites(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();

      await tester.drag(find.text('PLAYING FROM ALBUM'), const Offset(0, 300));
      await tester.pumpAndSettle();

      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('stays when what is up next is scrolled', (tester) async {
      await _playFavorites(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      await tester.tap(orPlayerIcon('Up next', find.text('Up next').last));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(QueueView), const Offset(0, 300));
      await tester.pumpAndSettle();

      expect(find.byType(FullPlayer), findsOneWidget);
    });

    testWidgets('moving: grows out of the mini player under the finger, and '
        'stays if let go high', (tester) async {
      await _playFavorites(tester, motion: true);
      final card = _card(tester);
      final smallCover = tester.getRect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byType(ArtImage),
        ),
      );
      final smallTitle = _inMiniPlayer(tester, 'Paranoid Android');

      final finger = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      // The first of it is what tells a drag from a tap.
      await finger.moveBy(const Offset(0, -40));
      await tester.pump();
      await finger.moveBy(const Offset(0, -260));
      await tester.pump();
      // Its top has come as far up as the finger has gone: the way from
      // the mini player's top to the screen's is the whole of it.
      final part = _risen(tester);
      expect(part * card.top, closeTo(260, 0.5));
      final cover = _cover(tester);
      // Nothing has slid up: the player is where it will be, drawn as far
      // out of the mini player as it has come, which is still under it.
      expect(tester.getTopLeft(find.byType(FullPlayer)), Offset.zero);
      expect(find.byType(NowPlayingBar), findsOneWidget);

      // It stays where the finger stops.
      await _run(tester, const Duration(milliseconds: 200));
      expect(_risen(tester), part);

      await finger.moveBy(const Offset(0, -260));
      await tester.pump();
      expect(_risen(tester) * card.top, closeTo(520, 0.5));
      await finger.up();
      await _run(tester);
      expect(_risen(tester), 1);
      expect(find.byType(NowPlayingBar), findsNothing);

      // On the way, the cover was the mini player's growing into the one
      // now up. The title is beside the cover in the mini player, and
      // under it in the player.
      final bigCover = _cover(tester);
      expect(bigCover.width, greaterThan(200));
      expect(cover, _near(Rect.lerp(smallCover, bigCover, part)!));
      final bigTitle = tester.getRect(_inPlayer('Paranoid Android'));
      expect(smallTitle.left, greaterThan(smallCover.right));
      expect(bigTitle.top, greaterThan(bigCover.bottom));
      expect(bigTitle.left, closeTo(bigCover.left, 1));
    });

    testWidgets('moving: the names stay beside the cover while it is small, '
        'going at its pace, and are under it once the controls show', (
      tester,
    ) async {
      await _playFavorites(tester, motion: true);
      final travel = _card(tester).top;
      final smallCover = tester.getRect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byType(ArtImage),
        ),
      );
      final smallTitle = _inMiniPlayer(tester, 'Paranoid Android');
      // How the mini player has the title: this far right of the cover,
      // and this far above its middle.
      final gap = smallTitle.left - smallCover.right;
      final above = smallCover.center.dy - smallTitle.center.dy;
      expect(gap, greaterThan(0));
      expect(above, greaterThan(0));

      final finger = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      await finger.moveBy(const Offset(0, -40));
      await tester.pump();
      Rect? before;
      var beside = 0;
      var under = 0;
      // A little at a time, from the mini player to the top of the screen.
      for (var gone = 0.0; gone < travel; gone += 12) {
        await finger.moveBy(const Offset(0, -12));
        await tester.pump();
        final part = _risen(tester);
        final cover = _cover(tester);
        final titles = find.descendant(
          of: find.byType(FullPlayer),
          matching: find.text('Paranoid Android'),
        );
        // The mini player's own, which is listed first, and the player's.
        final small = tester.getRect(titles.first);
        final large = tester.getRect(titles.last);
        final where = '$part of the way up, the cover at $cover';
        if (part <= MorphFlight.stillBeside) {
          beside++;
          // Beside the cover as in the mini player: to its right, and
          // about level with it. A little larger as the cover grows, or
          // a little smaller where a long title would not fit otherwise,
          // as in the letters these tests are set in.
          expect(
            small.left - cover.right,
            inInclusiveRange(gap * 0.8 - 0.5, gap * 1.5),
            reason: where,
          );
          expect(
            cover.center.dy - small.center.dy,
            inInclusiveRange(above * 0.8 - 0.5, above * 1.5),
            reason: where,
          );
          // Within the player's edge.
          expect(small.right, lessThanOrEqualTo(phone.width), reason: where);
          // And going only one way, as the cover does: never further out
          // than it is about to be, to come back.
          if (before != null) {
            expect(
              small.left,
              greaterThanOrEqualTo(before.left),
              reason: where,
            );
            expect(small.top, lessThanOrEqualTo(before.top), reason: where);
          }
          before = small;
        }
        if (part >= MorphFlight.under) {
          under++;
          // Under the cover, at its near corner, as in the player.
          expect(large.top, greaterThan(cover.bottom), reason: where);
          expect(large.left, closeTo(cover.left, 1.5), reason: where);
        }
      }
      expect(beside, greaterThan(10));
      expect(under, greaterThan(10));
      expect(_risen(tester), 1);
      await finger.up();
      await _run(tester);
    });

    test('fades in under the mini player, rather than growing down', () {
      // What is under the mini player's card comes and goes by fading,
      // over the first part of the way, with no edge moving through it.
      expect(MorphFrame.belowAt(0), 0);
      expect(MorphFrame.belowAt(MorphFrame.filled / 2), closeTo(0.5, 0.01));
      expect(MorphFrame.belowAt(MorphFrame.filled), 1);
      expect(MorphFrame.belowAt(1), 1);
    });

    test('keeps its fade into the dark until it is nearly the mini player', () {
      // All of it for most of the way, and the card's one color only at
      // the foot of the way.
      expect(MorphFrame.shadeAt(1), 1);
      expect(MorphFrame.shadeAt(0.5), 1);
      expect(MorphFrame.shadeAt(MorphFrame.shaded), 1);
      expect(MorphFrame.shadeAt(MorphFrame.shaded / 2), closeTo(0.5, 0.01));
      expect(MorphFrame.shadeAt(0), 0);
      expect(MorphFrame.shaded, lessThanOrEqualTo(0.25));
    });

    testWidgets('moving: at the foot of its way it is the mini player, to the '
        'pixel', (tester) async {
      await _playFavorites(tester, motion: true);
      final smallCover = tester.getRect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byType(ArtImage),
        ),
      );
      final smallTitle = _inMiniPlayer(tester, 'Paranoid Android');
      final smallArtist = _inMiniPlayer(tester, 'Radiohead');

      // Up, and all the way back down, with the finger still on it.
      final finger = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      await finger.moveBy(const Offset(0, -40));
      await tester.pump();
      await finger.moveBy(const Offset(0, -300));
      await tester.pump();
      await finger.moveBy(const Offset(0, 400));
      await tester.pump();

      // The player is drawn over the mini player as the mini player: its
      // cover and names just where the mini player has its own, so that
      // nothing jumps as one takes over from the other.
      expect(_risen(tester), 0);
      expect(_cover(tester), _near(smallCover, 0.01));
      // Listed before the player's own, which are drawn in the same
      // place, as small, and not yet shown.
      Rect likeness(String text) => tester.getRect(
        find
            .descendant(of: find.byType(FullPlayer), matching: find.text(text))
            .first,
      );
      expect(likeness('Paranoid Android'), _near(smallTitle, 0.01));
      expect(likeness('Radiohead'), _near(smallArtist, 0.01));

      await finger.up();
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('moving: goes back into the mini player if let go low', (
      tester,
    ) async {
      await _playFavorites(tester, motion: true);

      final finger = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      await finger.moveBy(const Offset(0, -40));
      await tester.pump();
      await finger.moveBy(const Offset(0, -120));
      await _run(tester, const Duration(milliseconds: 100));
      expect(find.byType(FullPlayer), findsOneWidget);
      final part = _risen(tester);
      expect(part, greaterThan(0.1));

      await finger.up();
      await _run(tester, const Duration(milliseconds: 80));
      // On its way back, not gone at once.
      expect(_risen(tester), inExclusiveRange(0, part));
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.byType(NowPlayingBar), findsOneWidget);
    });

    testWidgets('moving: dragged down, its controls go into the mini player '
        'whole, with nothing cut off on the way', (tester) async {
      await _playFavorites(tester, motion: true);
      // What has the names and the controls, unfolded or folded.
      final fold = find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString() == '_Fold',
      );
      final pause = find.descendant(
        of: fold,
        matching: find.byTooltip('Pause'),
      );

      Future<void> halfwayDown(String showing, {bool movesOut = true}) async {
        final finger = await tester.startGesture(
          tester.getCenter(_inPlayer('Paranoid Android')),
        );
        await finger.moveBy(const Offset(0, 40));
        await tester.pump();
        await finger.moveBy(const Offset(0, 260));
        await tester.pump();
        expect(_risen(tester), inExclusiveRange(0.2, 0.8), reason: showing);
        // Play is drawn on its way to the mini player, out of where it
        // stands, which is no edge to it. Folded, it stands nearer where
        // it goes, and is still where it stands halfway.
        final stands = tester.getRect(fold);
        final drawn = tester.getRect(pause);
        expect(
          drawn.bottom > stands.bottom || drawn.top < stands.top,
          movesOut,
          reason: '$showing: play at $drawn, standing in $stands',
        );
        expect(
          tester.renderObject(fold),
          isNot(paints..clipRect(rect: Offset.zero & tester.getSize(fold))),
          reason: showing,
        );
        // Back up.
        await finger.moveBy(const Offset(0, -400));
        await finger.up();
        await _run(tester);
        expect(_risen(tester), 1, reason: showing);
      }

      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);
      await halfwayDown('with the cover');

      // Folded under the lyrics, the same.
      await tester.tap(
        orPlayerIcon(
          'Lyrics',
          find.descendant(
            of: find.byType(FullPlayer),
            matching: find.text('Lyrics'),
          ),
        ),
      );
      await _run(tester);
      await halfwayDown('with the lyrics', movesOut: false);
    });

    testWidgets('moving: on its side, a cover swiped to the next track '
        'stays in its half, off the controls, fading out and in, and the '
        'track changes as it lands', (tester) async {
      await _playFavorites(tester, motion: true);
      resize(tester, const Size(800, 400));
      await _run(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);
      final pages = find.descendant(
        of: find.byType(FullPlayer),
        matching: find.byType(PageView),
      );
      final covers = find.descendant(
        of: pages,
        matching: find.byType(ArtImage),
      );
      final room = tester.getRect(pages);
      // The controls are at the right, beside the covers.
      expect(
        tester.getRect(_inPlayer('Paranoid Android')).left,
        greaterThanOrEqualTo(room.right),
      );

      // What is drawn through a mask, which the pages are while they move.
      int masks() => tester.layers.whereType<ShaderMaskLayer>().length;
      final masked = masks();
      Opacity shown(Element cover) => tester.widget<Opacity>(
        find
            .ancestor(
              of: find.byWidget(cover.widget),
              matching: find.byType(Opacity),
            )
            .first,
      );
      ImageFiltered blurred(Element cover) => tester.widget<ImageFiltered>(
        find
            .ancestor(
              of: find.byWidget(cover.widget),
              matching: find.byType(ImageFiltered),
            )
            .first,
      );

      final finger = await tester.startGesture(room.center);
      for (var step = 0; step < 12; step++) {
        await finger.moveBy(const Offset(-25, 0));
        await tester.pump(const Duration(milliseconds: 16));
        // The one going and the one coming, once a finger's first movement
        // has told it from a tap, are cut off at the edges of their room:
        // nothing of either is drawn over the controls.
        if (step > 0) expect(covers, findsNWidgets(2));
        for (final cover in covers.evaluate()) {
          final drawn = _drawn(tester, find.byWidget(cover.widget));
          if (drawn.isEmpty) continue;
          expect(drawn.left, greaterThanOrEqualTo(room.left - 0.5));
          expect(drawn.right, lessThanOrEqualTo(room.right + 0.5));
        }
        if (step == 6) {
          // Neither is drawn whole: the one going fades and blurs away,
          // and the one coming is still faint and soft, both melting into
          // nothing at the edges of their room rather than sliced there.
          for (final cover in covers.evaluate()) {
            expect(shown(cover).opacity, inExclusiveRange(0, 1));
            expect(blurred(cover).enabled, isTrue);
          }
          expect(masks(), masked + 1);
        }
      }
      await finger.up();
      // As the cover comes to rest, rather than well after.
      await _run(tester, const Duration(milliseconds: 450));
      expect(_inPlayer('Night Drive'), findsOneWidget);
      expect(covers, findsOneWidget);
      // At rest, drawn as it is.
      expect(shown(covers.evaluate().single).opacity, 1);
      expect(blurred(covers.evaluate().single).enabled, isFalse);
      expect(masks(), masked);

      // On the way down into the mini player, the cover is cut off by
      // nothing: it is drawn whole wherever it is on the way.
      final down = await tester.startGesture(
        tester.getCenter(_inPlayer('Night Drive')),
      );
      await down.moveBy(const Offset(0, 40));
      await tester.pump();
      await down.moveBy(const Offset(0, 100));
      await tester.pump();
      expect(_risen(tester), inExclusiveRange(0.2, 0.8));
      expect(_drawn(tester, covers), _near(_cover(tester)));
      await down.moveBy(const Offset(0, -300));
      await down.up();
      await _run(tester);
      expect(_risen(tester), 1);
    });

    testWidgets('moving: a flick up opens it, and a flick down closes it', (
      tester,
    ) async {
      await _playFavorites(tester, motion: true);

      // A short way, fast: nowhere near half way when let go.
      await tester.fling(find.byType(NowPlayingBar), const Offset(0, -80), 900);
      await tester.pump();
      expect(_risen(tester), lessThan(0.3));
      await _run(tester);
      expect(_risen(tester), 1);
      expect(find.byType(NowPlayingBar), findsNothing);

      await tester.fling(
        find.text('PLAYING FROM ALBUM'),
        const Offset(0, 80),
        900,
      );
      await tester.pump();
      expect(_risen(tester), greaterThan(0.7));
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.byType(NowPlayingBar), findsOneWidget);
    });

    testWidgets('moving: a flick carries on at the pace of the finger', (
      tester,
    ) async {
      await _playFavorites(tester, motion: true);
      final card = _card(tester);

      await tester.fling(
        find.byType(NowPlayingBar),
        const Offset(0, -120),
        1500,
      );
      await tester.pump();
      final letGo = _risen(tester);
      await tester.pump(const Duration(milliseconds: 4));
      // In the moment after the finger left, about as far as the finger
      // would have gone in it: neither starting again from rest, which
      // would be a third of that, nor leaping.
      final went = (_risen(tester) - letGo) * card.top;
      expect(went, inInclusiveRange(1500 * 0.004 * 0.8, 1500 * 0.004 * 1.6));
      await _run(tester);
      expect(_risen(tester), 1);
    });

    testWidgets('moving: goes down with the finger, or springs back', (
      tester,
    ) async {
      await _playFavorites(tester, motion: true);
      // How far the player has to go: under it, once it is up, the mini
      // player is out of sight.
      final travel = _card(tester).top;
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);
      expect(_risen(tester), 1);
      final bigCover = _cover(tester);

      // A little way and let go: back up. With nothing else there for a
      // finger to mean, it has the player from its first movement.
      final finger = await tester.startGesture(
        tester.getCenter(find.text('PLAYING FROM ALBUM')),
      );
      await finger.moveBy(const Offset(0, 40));
      await tester.pump();
      await finger.moveBy(const Offset(0, 150));
      await _run(tester, const Duration(milliseconds: 100));
      expect((1 - _risen(tester)) * travel, closeTo(190, 0.5));
      // The cover is on its way back to the mini player's, smaller and
      // lower, and the mini player is under it again.
      final cover = _cover(tester);
      expect(cover.width, lessThan(bigCover.width));
      expect(cover.top, greaterThan(bigCover.top));
      expect(find.byType(NowPlayingBar), findsOneWidget);
      expect(tester.getTopLeft(find.byType(FullPlayer)), Offset.zero);
      await finger.up();
      await _run(tester);
      expect(_risen(tester), 1);
      expect(_cover(tester), bigCover);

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

    testWidgets('moving: follows a finger that turns back, either way', (
      tester,
    ) async {
      await _playFavorites(tester, motion: true);
      final travel = _card(tester).top;

      // Up, back down, and up again, from the mini player.
      final finger = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      await finger.moveBy(const Offset(0, -40));
      await tester.pump();
      await finger.moveBy(const Offset(0, -400));
      await tester.pump();
      expect(_risen(tester) * travel, closeTo(400, 0.5));
      await finger.moveBy(const Offset(0, 300));
      await tester.pump();
      expect(_risen(tester) * travel, closeTo(100, 0.5));
      // All the way back down is the mini player again, still held.
      await finger.moveBy(const Offset(0, 200));
      await tester.pump();
      expect(_risen(tester), 0);
      await finger.moveBy(const Offset(0, -450));
      await tester.pump();
      expect(_risen(tester) * travel, closeTo(450, 0.5));
      await finger.up();
      await _run(tester);
      expect(_risen(tester), 1);

      // Down, and back up, from the player.
      final again = await tester.startGesture(
        tester.getCenter(find.text('PLAYING FROM ALBUM')),
      );
      await again.moveBy(const Offset(0, 40));
      await tester.pump();
      await again.moveBy(const Offset(0, 450));
      await tester.pump();
      expect((1 - _risen(tester)) * travel, closeTo(490, 0.5));
      await again.moveBy(const Offset(0, -400));
      await tester.pump();
      expect((1 - _risen(tester)) * travel, closeTo(90, 0.5));
      // A finger that starts upwards has it as soon as it is below where
      // it came down.
      await again.up();
      await _run(tester);
      final third = await tester.startGesture(
        tester.getCenter(find.text('PLAYING FROM ALBUM')),
      );
      await third.moveBy(const Offset(0, -30));
      await tester.pump();
      expect(_risen(tester), 1);
      await third.moveBy(const Offset(0, 130));
      await tester.pump();
      expect((1 - _risen(tester)) * travel, closeTo(100, 0.5));
      await third.up();
      await _run(tester);
      expect(_risen(tester), 1);
      expect(find.byType(FullPlayer), findsOneWidget);
    });

    testWidgets('moving: is caught by a finger on its way up, and on its way '
        'down', (tester) async {
      await _playFavorites(tester, motion: true);

      // Flicked open, and caught before it is up.
      await tester.fling(find.byType(NowPlayingBar), const Offset(0, -80), 900);
      await _run(tester, const Duration(milliseconds: 60));
      final finger = await tester.startGesture(const Offset(200, 300));
      await tester.pump();
      final caught = _risen(tester);
      expect(caught, inExclusiveRange(0, 1));
      await _run(tester, const Duration(milliseconds: 200));
      expect(_risen(tester), caught);
      // Let go without having moved it, it goes on up.
      await finger.up();
      await _run(tester);
      expect(_risen(tester), 1);

      // Flicked shut, caught, and taken back up.
      await tester.fling(
        find.text('PLAYING FROM ALBUM'),
        const Offset(0, 80),
        900,
      );
      await _run(tester, const Duration(milliseconds: 60));
      final again = await tester.startGesture(const Offset(200, 500));
      await tester.pump();
      final held = _risen(tester);
      expect(held, inExclusiveRange(0, 1));
      await _run(tester, const Duration(milliseconds: 200));
      expect(_risen(tester), held);
      await again.moveBy(const Offset(0, -40));
      await tester.pump();
      await again.moveBy(const Offset(0, -500));
      await tester.pump();
      expect(_risen(tester), greaterThan(held));
      await again.up();
      await _run(tester);
      expect(_risen(tester), 1);
      expect(find.byType(FullPlayer), findsOneWidget);

      // And one let go low, on its way back into the mini player.
      await tester.tap(find.byTooltip('Close the player'));
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
      final third = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      await third.moveBy(const Offset(0, -40));
      await tester.pump();
      await third.moveBy(const Offset(0, -250));
      await tester.pump();
      await third.up();
      await _run(tester, const Duration(milliseconds: 60));
      final low = _risen(tester);
      expect(low, inExclusiveRange(0, 0.5));
      final fourth = await tester.startGesture(const Offset(200, 600));
      await _run(tester, const Duration(milliseconds: 200));
      expect(_risen(tester), low);
      await fourth.moveBy(const Offset(0, -40));
      await tester.pump();
      await fourth.moveBy(const Offset(0, -500));
      await tester.pump();
      await fourth.up();
      await _run(tester);
      expect(_risen(tester), 1);
      expect(find.byType(FullPlayer), findsOneWidget);
    });

    testWidgets('moving: is not to be pressed until it is nearly up', (
      tester,
    ) async {
      final app = await _playFavorites(tester, motion: true);
      final calls = app.engine.calls.length;

      final finger = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      await finger.moveBy(const Offset(0, -40));
      await tester.pump();
      await finger.moveBy(const Offset(0, -300));
      await tester.pump();
      // Half way up, under a finger: what shows of it is to look at, and
      // so is what is under it.
      await tester.tapAt(
        tester.getCenter(find.byTooltip('Next').last),
        pointer: 7,
      );
      await tester.tapAt(tester.getCenter(find.byTooltip('Back')), pointer: 8);
      await tester.pump();
      expect(app.engine.calls.length, calls);
      expect(find.byTooltip('Back'), findsOneWidget);

      await finger.moveBy(const Offset(0, -300));
      await tester.pump();
      await finger.up();
      await _run(tester);
      await tester.tap(find.byTooltip('Next').last);
      await _run(tester);
      expect(app.engine.calls, contains('next'));
    });

    testWidgets('moving: grows out of the mini player when tapped open, and '
        'goes back into it', (tester) async {
      await _playFavorites(tester, motion: true);

      await tester.tap(find.byType(NowPlayingBar));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 100));
      final part = _risen(tester);
      expect(part, inExclusiveRange(0, 1));
      expect(tester.getTopLeft(find.byType(FullPlayer)), Offset.zero);
      final small = _cover(tester);
      await _run(tester);
      expect(_risen(tester), 1);
      expect(_cover(tester).width, greaterThan(small.width));
      expect(_cover(tester).top, lessThan(small.top));

      await tester.tap(find.byTooltip('Close the player'));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 200));
      expect(_risen(tester), inExclusiveRange(0, 1));
      expect(find.byType(NowPlayingBar), findsOneWidget);
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('with nothing to move, fades in briefly where it is, and out', (
      tester,
    ) async {
      await _playFavorites(tester);

      await tester.tap(find.byType(NowPlayingBar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(PlayerMorph), findsNothing);
      double shown() => tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.byType(FullPlayer),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      expect(shown(), inExclusiveRange(0, 1));
      expect(tester.getTopLeft(find.byType(FullPlayer)), Offset.zero);
      expect(_cover(tester).width, greaterThan(200));
      await tester.pump(const Duration(milliseconds: 100));
      expect(shown(), 1);

      await tester.tap(find.byTooltip('Close the player'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(shown(), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('moving: is told to assistive technology once it is up, '
        'where it is', (tester) async {
      await _playFavorites(tester, motion: true);
      final close = find.semantics.byPredicate(
        (node) =>
            node.tooltip == 'Close the player' &&
            node.getSemanticsData().hasAction(SemanticsAction.tap),
      );
      final miniPlayer = _miniPlayerSaying('Paranoid Android', 'Radiohead');

      // On its way up under a finger it is to look at: what is told is
      // still the mini player, whose button opens it.
      final finger = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      await finger.moveBy(const Offset(0, -40));
      await tester.pump();
      await finger.moveBy(const Offset(0, -300));
      await tester.pump();
      expect(close, findsNothing);
      expect(miniPlayer, findsOneWidget);

      await finger.moveBy(const Offset(0, -200));
      await tester.pump();
      await finger.up();
      await _run(tester);
      // Up, it is the page: its button for going back is told, at the top
      // where it is drawn, and so are its title and its controls.
      expect(close, findsOneWidget);
      final rect = tester.getRect(find.byTooltip('Close the player'));
      expect(rect.top, lessThan(60));
      expect(rect.left, lessThan(60));
      expect(miniPlayer, findsNothing);
      expect(
        find.semantics.byPredicate((node) => node.tooltip == 'Pause'),
        findsOneWidget,
      );
      expect(
        find.semantics.byPredicate(
          (node) => node.label.contains('Paranoid Android'),
        ),
        findsWidgets,
      );

      // The button takes it back, as a drag does.
      tester.semantics.tap(close);
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
      expect(miniPlayer, findsOneWidget);
    });

    testWidgets('moving: Android\'s back gesture shows it going back into the '
        'mini player', (tester) async {
      await _playFavorites(tester, motion: true);
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);

      // Begun, and thought better of: part of the way back, then up again.
      await _backGesture(tester, 'startBackGesture', progress: 0);
      await _backGesture(tester, 'updateBackGestureProgress', progress: 1);
      await tester.pump();
      expect(_risen(tester), inExclusiveRange(0.5, 1));
      expect(find.byType(NowPlayingBar), findsOneWidget);
      await _backGesture(tester, 'cancelBackGesture');
      await _run(tester);
      expect(_risen(tester), 1);

      // Let go: from there, all the way.
      await _backGesture(tester, 'startBackGesture', progress: 0);
      await _backGesture(tester, 'updateBackGestureProgress', progress: 0.5);
      await tester.pump();
      final part = _risen(tester);
      await _backGesture(tester, 'commitBackGesture');
      await _run(tester, const Duration(milliseconds: 60));
      expect(_risen(tester), inExclusiveRange(0, part));
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('moving: the system\'s back takes it back into the mini '
        'player, as its own button does', (tester) async {
      await _playFavorites(tester, motion: true);
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);
      final cover = _cover(tester).width;

      // As a back button does where there is no gesture to show first.
      await tester.binding.handlePopRoute();
      await _run(tester, const Duration(milliseconds: 100));
      expect(_risen(tester), inExclusiveRange(0, 1));
      expect(_cover(tester).width, lessThan(cover));
      expect(find.byType(NowPlayingBar), findsOneWidget);
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
      // Favorite songs is still open under where it was.
      expect(find.byTooltip('Back'), findsOneWidget);
    });

    testWidgets('moving: Android\'s back gesture, from what is up next in '
        'the cover\'s place, shows the cover again; from the cover, it '
        'closes the player', (tester) async {
      await _playFavorites(tester, motion: true);
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);
      // Words where they fit, an icon where the test's wide letters do not.
      await tester.tap(orPlayerIcon('Up next', find.text('Up next')).last);
      await _run(tester);
      expect(find.byType(QueueView), findsOneWidget);

      Future<void> back() async {
        await _backGesture(tester, 'startBackGesture', progress: 0);
        await _backGesture(tester, 'updateBackGestureProgress', progress: 1);
        await _backGesture(tester, 'commitBackGesture');
        await _run(tester);
      }

      await back();
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(_risen(tester), 1);
      expect(find.byType(QueueView), findsNothing);

      await back();
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('Android\'s back gesture closes it before going back a page', (
      tester,
    ) async {
      await _playFavorites(tester, motion: true);
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);

      await _backGesture(tester, 'startBackGesture', progress: 0);
      await _backGesture(tester, 'updateBackGestureProgress', progress: 1);
      await _backGesture(tester, 'commitBackGesture');
      await _run(tester);

      expect(find.byType(FullPlayer), findsNothing);
      // Favorite songs is still open under where it was.
      expect(find.byTooltip('Back'), findsOneWidget);
    });
  });

  group('the mini player', () {
    testWidgets('is swiped on to the next track, and back', (tester) async {
      final app = await _playFavorites(tester);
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
      final app = await _playFavorites(tester);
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
      final app = await _playFavorites(tester, motion: true, three: true);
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

    testWidgets('moving: is on the playing track as soon as the player over '
        'it starts back down', (tester) async {
      // Under the full player it cannot slide to a new track. It used to do
      // that sliding as the player went back into it, the track before
      // still on it at first.
      final app = await _playFavorites(tester, motion: true, three: true);
      final place = _inMiniPlayer(tester, 'Paranoid Android');
      await tester.tap(find.byType(NowPlayingBar));
      await _run(tester);
      app.engine.finishTrack();
      await _run(tester);

      await tester.tap(find.byTooltip('Close the player'));
      // A few frames in, the player still nearly all the way up.
      await _run(tester, const Duration(milliseconds: 50));
      expect(_risen(tester), greaterThan(0.5));
      expect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.text('Paranoid Android'),
          skipOffstage: false,
        ),
        findsNothing,
      );
      expect(_inMiniPlayer(tester, 'Night Drive').topLeft, place.topLeft);
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
      expect(_inMiniPlayer(tester, 'Night Drive').topLeft, place.topLeft);
      expect(app.engine.calls, everyElement(isNot(startsWith('jump'))));
      expect(app.engine.current, 1);
    });

    testWidgets('still says what is playing, as a button that opens it', (
      tester,
    ) async {
      await _playFavorites(tester);

      expect(
        _miniPlayerSaying('Paranoid Android', 'Radiohead'),
        findsOneWidget,
      );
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

    for (final rows in [false, true]) {
      testWidgets('moving: is the picture as its page has it, its corners and '
          'its shadow coming round on the way, from '
          '${rows ? 'a row' : 'a cover'}', (tester) async {
        await pumpApp(tester, phone, motion: true);
        if (rows) await useLibraryButton(tester, 'Show as a list');
        final tapped = tester.widget<ArtTakeoff>(
          find.descendant(
            of: find
                .ancestor(
                  of: find.text('OK Computer'),
                  matching: find.byType(InkWell),
                )
                .first,
            matching: find.byType(ArtTakeoff),
          ),
        );

        await tester.tap(find.text('OK Computer'));
        await tester.pump();
        await tester.pump();
        final flight = find.byType(ArtInFlight);
        expect(flight, findsOneWidget);
        final drawn = tester.widget<ArtImage>(
          find.descendant(of: flight, matching: find.byType(ArtImage)),
        );
        final landing = tester.widget<ArtImage>(
          find.descendant(
            of: find.byType(ArtLanding),
            matching: find.byType(ArtImage),
          ),
        );
        // As sharp as the page's own, which it turns into: the tile's only
        // stands in until that is ready.
        expect(drawn.size, closeTo(landing.size, 0.001));
        expect(drawn.standIn, tapped.size);
        final from = artCorner(tapped.size);
        final to = artCorner(landing.size);
        // A row's is less round than the page's; a cover in a grid, large
        // too, as round, and not the rounder for being drawn larger.
        expect(from, rows ? lessThan(to) : to);

        double corner() =>
            (tester
                        .widget<ClipRRect>(
                          find
                              .descendant(
                                of: flight,
                                matching: find.byType(ClipRRect),
                              )
                              .first,
                        )
                        .borderRadius
                    as BorderRadius)
                .topLeft
                .x;
        double shade() =>
            (tester
                        .widget<DecoratedBox>(
                          find
                              .descendant(
                                of: flight,
                                matching: find.byType(DecoratedBox),
                              )
                              .first,
                        )
                        .decoration
                    as BoxDecoration)
                .boxShadow!
                .single
                .color
                .a;

        // Each frame a little nearer the page's, never past it.
        final corners = [corner()];
        final shades = [shade()];
        while (tester.any(flight)) {
          await tester.pump(const Duration(milliseconds: 16));
          if (!tester.any(flight)) break;
          corners.add(corner());
          shades.add(shade());
        }
        expect(corners.first, closeTo(from, (to - from).abs() / 2));
        expect(corners.last, closeTo(to, 0.2));
        for (var i = 1; i < corners.length; i++) {
          expect(
            (corners[i] - to).abs(),
            lessThanOrEqualTo((corners[i - 1] - to).abs()),
          );
          expect(shades[i], greaterThanOrEqualTo(shades[i - 1]));
        }
        expect(shades.first, lessThan(0.3));
        expect(shades.last, closeTo(0.5, 0.02));
        // Landed, the page's own is where it was, as round.
        final page = tester.widget<ClipRRect>(
          find
              .descendant(
                of: find.byType(ArtLanding),
                matching: find.byType(ClipRRect),
              )
              .first,
        );
        expect((page.borderRadius as BorderRadius).topLeft.x, to);
      });
    }

    testWidgets('moving: goes back to where its album is now, after the '
        'library changed under its page', (tester) async {
      await pumpApp(tester, phone, motion: true);
      Rect tile() => tester.getRect(
        find
            .descendant(
              of: find.byKey(const ValueKey(okComputerAlbumId)),
              matching: find.byType(ArtTakeoff),
            )
            .first,
      );
      final before = tile();
      await _openOkComputer(tester);

      // Taken out and put back: the most recently added now, first.
      await tester.tap(find.byTooltip('Remove from your library'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Add to your library'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      final flight = find.byType(ArtInFlight);
      Rect drawn() => tester.getRect(
        find.descendant(of: flight, matching: find.byType(ClipRRect)).first,
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(flight, findsOneWidget);
      var last = drawn();
      while (tester.any(flight)) {
        last = drawn();
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      final now = tile();
      expect(now.left, lessThan(before.left - 50));
      // Where it lands is where the album is, with nothing to jump to.
      expect(last, _near(now, 4));
    });

    testWidgets('moving: stays on its page when its album is gone from under '
        'it', (tester) async {
      await pumpApp(tester, phone, motion: true);
      await _openOkComputer(tester);
      await tester.tap(find.byTooltip('Remove from your library'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 80));

      // Nowhere to go back to: the page's own goes off with the page.
      expect(find.byType(ArtInFlight), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('Airbag'), findsNothing);
      expect(tester.takeException(), isNull);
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
