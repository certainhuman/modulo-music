// Up next's deck: what plays as a card, what played stacked behind it,
// fanned out by a tap, lifted by a hold on a phone and spread for a mouse,
// played from, and carried out of into what is next.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    show Material, Rect, Scrollable, ScrollableState, ScrollPosition, Size;
import 'package:modulo/app.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/queue_deck.dart';
import 'package:modulo/widgets/art_image.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

String? _playing(WidgetTester tester) =>
    _container(tester).read(playbackProvider).current?.track.title;

Finder _inDeck(Finder finder) =>
    find.descendant(of: find.byType(QueueDeck), matching: finder);

/// Plays OK Computer from [title] in a window, with the Up next panel open
/// beside the page: where a mouse points, and the played songs are spread
/// over what plays as part of the list.
Future<void> _playInPanel(
  WidgetTester tester,
  String title, {
  Size window = desktop,
}) async {
  await pumpApp(
    tester,
    desktop,
    server: FakeServer()..streamingAvailable = true,
  );
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(title));
  await tester.pumpAndSettle();
  // The size asked for once it plays, before what is up next is opened:
  // in a short window the song may be off the page.
  if (window != desktop) {
    resize(tester, window);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byTooltip('Up next').first);
  await tester.pumpAndSettle();
}

/// The row of what is next that [title] is.
Finder _slot(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(UpNextSlot));

/// What is carried out of the deck, as it is drawn.
Finder _carriedRow(Finder finder) =>
    find.descendant(of: find.byType(DeckCarryLayer), matching: finder);

/// Plays OK Computer from [title] on a phone, with its player showing what
/// is up next: where a finger holds the stack rather than a mouse pointing.
Future<void> _playFrom(
  WidgetTester tester,
  String title, {
  Size window = phone,
}) async {
  await pumpApp(
    tester,
    window,
    server: FakeServer()..streamingAvailable = true,
  );
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    find.text(title),
    200,
    scrollable: find.byType(Scrollable).last,
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(title));
  await tester.pumpAndSettle();
  await tester.tap(find.byType(NowPlayingBar).first);
  await tester.pumpAndSettle();
  // Words where they fit, an icon where the test's wide letters do not.
  await tester.tap(orPlayerIcon('Up next', find.text('Up next')).last);
  await tester.pumpAndSettle();
}

/// Plays OK Computer from [title] in a wide window's player, the track
/// set large with what is up next beside it.
Future<void> _playInPlayer(
  WidgetTester tester,
  String title, {
  Size window = desktop,
}) async {
  await pumpApp(
    tester,
    desktop,
    server: FakeServer()..streamingAvailable = true,
  );
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(title));
  await tester.pumpAndSettle();
  // The size asked for once it plays, before what is up next is opened:
  // in a short window the song may be off the page.
  if (window != desktop) {
    resize(tester, window);
    await tester.pumpAndSettle();
  }
  await tester.tap(
    find.descendant(
      of: find.byType(NowPlayingBar).first,
      matching: find.byTooltip('Open the player'),
    ),
  );
  await tester.pumpAndSettle();
  if (_inPlayer(find.byType(QueueView)).evaluate().isEmpty) {
    await tester.tap(_inPlayer(find.byTooltip('Up next')).first);
    await tester.pumpAndSettle();
  }
}

Finder _inPlayer(Finder finder) =>
    find.descendant(of: find.byType(FullPlayer), matching: finder);

/// The list a deck heads, as it is scrolled.
ScrollPosition _list(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .ancestor(
            of: find.byType(QueueDeck),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

/// Turns a mouse's wheel over [over], [dy] down.
Future<void> _wheel(WidgetTester tester, Finder over, double dy) async {
  await tester.sendEventToBinding(
    PointerScrollEvent(
      position: tester.getCenter(over),
      scrollDelta: Offset(0, dy),
    ),
  );
  await tester.pumpAndSettle();
}

List<String> _queue(WidgetTester tester) => [
  for (final item in _container(tester).read(playbackProvider).queue)
    item.track.title,
];

/// A few frames, where things move and never settle.
Future<void> _aWhile(WidgetTester tester, [int frames = 12]) async {
  for (var frame = 0; frame < frames; frame++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('what played is stacked behind what plays, the last three '
      'named and the rest counted', (tester) async {
    await _playFrom(tester, 'Karma Police');
    expect(find.bySemanticsLabel('5 played songs'), findsOneWidget);
    for (final title in [
      'Subterranean Homesick Alien',
      'Exit Music (for a Film)',
      'Let Down',
      'Karma Police',
    ]) {
      expect(_inDeck(find.text(title)), findsOneWidget);
    }
    expect(_inDeck(find.text('Airbag')), findsNothing);
    expect(_inDeck(find.text('+2')), findsOneWidget);
  });

  testWidgets('tapped, the deck fans out into every song played, and one '
      'tapped plays from there', (tester) async {
    await _playFrom(tester, 'Karma Police');
    await tester.tap(find.bySemanticsLabel('5 played songs'));
    await tester.pumpAndSettle();
    expect(_inDeck(find.text('Played')), findsOneWidget);
    expect(_inDeck(find.text('Airbag')), findsOneWidget);
    expect(_inDeck(find.text('Paranoid Android')), findsOneWidget);

    await tester.tap(_inDeck(find.text('Paranoid Android')));
    await tester.pumpAndSettle();
    expect(_playing(tester), 'Paranoid Android');
    // Stacked again, with one played.
    expect(find.bySemanticsLabel('1 played song'), findsOneWidget);
    expect(_inDeck(find.text('Played')), findsNothing);
  });

  testWidgets('pulled down far enough, the deck fans out; not far enough, '
      'it settles back', (tester) async {
    await _playFrom(tester, 'Karma Police');
    await tester.drag(find.byType(QueueDeck), const Offset(0, 30));
    await tester.pumpAndSettle();
    expect(_inDeck(find.text('Airbag')), findsNothing);
    await tester.drag(find.byType(QueueDeck), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(_inDeck(find.text('Played')), findsOneWidget);
    expect(_inDeck(find.text('Airbag')), findsOneWidget);
    // Nothing played from it: it only fanned out.
    expect(_playing(tester), 'Karma Police');
  });

  testWidgets('pulled, what plays follows the finger, down and back up, and '
      'the list does not scroll', (tester) async {
    await _playFrom(tester, 'Karma Police');
    final now = _inDeck(find.text('Karma Police'));
    final upNext = find.text('Fitter Happier').last;
    final pull = await tester.startGesture(
      tester.getCenter(find.byType(QueueDeck)),
    );
    // Past where a drag is told from a tap.
    await pull.moveBy(const Offset(0, 30));
    await tester.pump();
    final from = tester.getTopLeft(now).dy;
    final gap = tester.getTopLeft(upNext).dy - from;
    await pull.moveBy(const Offset(0, 40));
    await tester.pump();
    expect(tester.getTopLeft(now).dy, closeTo(from + 40, 0.5));
    // The list under it moves with it: the deck grew, nothing scrolled.
    expect(tester.getTopLeft(upNext).dy - tester.getTopLeft(now).dy, gap);
    // Every played song is coming out of the stack.
    expect(_inDeck(find.text('Airbag')), findsOneWidget);

    await pull.moveBy(const Offset(0, -40));
    await tester.pump();
    expect(tester.getTopLeft(now).dy, closeTo(from, 0.5));
    await pull.moveBy(const Offset(0, -12));
    await pull.up();
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('5 played songs'), findsOneWidget);
    expect(_inDeck(find.text('Airbag')), findsNothing);
  });

  testWidgets('flicked down a little, the deck opens all the same', (
    tester,
  ) async {
    await _playFrom(tester, 'Karma Police');
    // Too short to open it by how far it went: by how fast.
    await tester.fling(find.byType(QueueDeck), const Offset(0, 60), 1500);
    await tester.pumpAndSettle();
    expect(_inDeck(find.text('Played')), findsOneWidget);
    // Pulled again once open, it stays as it is.
    await tester.drag(_inDeck(find.text('Played')), const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(_inDeck(find.text('Played')), findsOneWidget);
    expect(_playing(tester), 'Karma Police');
  });

  testWidgets('open, dragged back up, the deck closes with the finger; '
      'dragged only a little, it springs open again', (tester) async {
    await _playFrom(tester, 'Karma Police');
    await tester.tap(find.bySemanticsLabel('5 played songs'));
    await tester.pumpAndSettle();
    final now = _inDeck(find.text('Karma Police'));
    final opened = tester.getTopLeft(now).dy;

    // A little: back where it was.
    await tester.drag(find.text('Up next').last, const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(now).dy, opened);
    expect(_inDeck(find.text('Played')), findsOneWidget);

    // Further: what plays comes up with the finger, and it closes.
    final drag = await tester.startGesture(
      tester.getCenter(find.text('Up next').last),
    );
    await drag.moveBy(const Offset(0, -30));
    await tester.pump();
    final from = tester.getTopLeft(now).dy;
    await drag.moveBy(const Offset(0, -70));
    await tester.pump();
    expect(tester.getTopLeft(now).dy, closeTo(from - 70, 0.5));
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('5 played songs'), findsOneWidget);
    expect(_inDeck(find.text('Played')), findsNothing);
    expect(_playing(tester), 'Karma Police');
  });

  testWidgets('open, a turn of the wheel down closes the deck', (tester) async {
    await _playFrom(tester, 'Karma Police');
    await tester.tap(find.bySemanticsLabel('5 played songs'));
    await tester.pumpAndSettle();
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    final over = tester.getCenter(find.text('Up next').last);
    await tester.sendEventToBinding(pointer.hover(over));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 80)));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('5 played songs'), findsOneWidget);
  });

  testWidgets('open, the deck shows what fits with what plays; asked for '
      'the rest, it is taller than the screen, and scrolls', (tester) async {
    await _playFrom(tester, 'The Tourist', window: const Size(400, 620));
    await tester.tap(find.bySemanticsLabel('11 played songs'));
    await tester.pumpAndSettle();
    // Only the last few, with what plays still on screen under them.
    expect(_inDeck(find.text('Airbag')), findsNothing);
    expect(_inDeck(find.text('Lucky')), findsOneWidget);
    final now = _inDeck(find.text('The Tourist'));
    expect(
      tester.getBottomLeft(now).dy,
      lessThan(tester.getRect(find.byType(QueueView)).bottom),
    );

    final earlier = _inDeck(find.textContaining(RegExp(r'^Show \d+ earlier$')));
    await tester.tap(earlier);
    await tester.pumpAndSettle();
    expect(_inDeck(find.text('Airbag')), findsOneWidget);
    // Dragged up now, it scrolls: still open.
    final played = tester.getTopLeft(_inDeck(find.text('Played'))).dy;
    await tester.drag(_inDeck(find.text('Airbag')), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(_inDeck(find.text('Played')), findsOneWidget);
    expect(
      tester.getTopLeft(_inDeck(find.text('Played'))).dy,
      lessThan(played),
    );
  });

  testWidgets('Stack gathers a fanned deck back', (tester) async {
    await _playFrom(tester, 'Karma Police');
    await tester.tap(find.bySemanticsLabel('5 played songs'));
    await tester.pumpAndSettle();
    await tester.tap(_inDeck(find.text('Stack')));
    await tester.pumpAndSettle();
    expect(_inDeck(find.text('Airbag')), findsNothing);
    expect(find.bySemanticsLabel('5 played songs'), findsOneWidget);
  });

  testWidgets('held, the deck lifts, and what the finger is let go on '
      'plays', (tester) async {
    await _playFrom(tester, 'Karma Police');
    final hold = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel('5 played songs')),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    await hold.moveTo(
      tester.getCenter(_inDeck(find.text('Exit Music (for a Film)'))),
    );
    await tester.pump();
    await hold.up();
    await tester.pumpAndSettle();
    expect(_playing(tester), 'Exit Music (for a Film)');
  });

  testWidgets('let go on nothing, a held deck settles back and nothing '
      'changes', (tester) async {
    await _playFrom(tester, 'Karma Police');
    final deck = find.bySemanticsLabel('5 played songs');
    final hold = await tester.startGesture(
      tester.getTopLeft(deck) + const Offset(20, 2),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    await hold.moveTo(tester.getCenter(_inDeck(find.text('Karma Police'))));
    await tester.pump();
    await hold.up();
    await tester.pumpAndSettle();
    expect(_playing(tester), 'Karma Police');
  });

  group('for a mouse, in a window', () {
    testWidgets('the played songs are spread over what plays, and nothing '
        'moves as they are pointed at; a click plays the one under the '
        'pointer', (tester) async {
      final semantics = tester.ensureSemantics();
      await _playInPanel(tester, 'Karma Police');
      final now = tester.getRect(_inDeck(find.text('Karma Police')));
      final next = tester.getRect(_slot('Fitter Happier'));
      final edge = tester.getRect(
        _inDeck(find.text('Exit Music (for a Film)')),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(10, 10));
      addTearDown(mouse.removePointer);
      for (final title in ['Subterranean Homesick Alien', 'Let Down']) {
        await mouse.moveTo(tester.getCenter(_inDeck(find.text(title))));
        await tester.pumpAndSettle();
        expect(tester.getRect(_inDeck(find.text('Karma Police'))), now);
        expect(tester.getRect(_slot('Fitter Happier')), next);
        expect(
          tester.getRect(_inDeck(find.text('Exit Music (for a Film)'))),
          edge,
        );
      }
      // Nothing to open: neither a count that does, nor a way back.
      expect(find.bySemanticsLabel(RegExp(r'played songs?$')), findsNothing);
      expect(_inDeck(find.text('Played')), findsNothing);
      expect(_inDeck(find.text('Stack')), findsNothing);

      // Each is a button of its own, as a row is.
      expect(find.bySemanticsLabel('Play Let Down'), findsOneWidget);
      final letDown = tester.getCenter(_inDeck(find.text('Let Down')));
      await mouse.moveTo(letDown);
      await tester.pumpAndSettle();
      await mouse.down(letDown);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(_playing(tester), 'Let Down');
      semantics.dispose();
    });

    testWidgets('a click with a little movement in it is still a click, not '
        'a card picked up', (tester) async {
      await _playInPanel(tester, 'Karma Police');
      final letDown = tester.getCenter(_inDeck(find.text('Let Down')));
      final mouse = await tester.startGesture(
        letDown,
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(2, 3));
      await tester.pump();
      expect(_carriedRow(find.text('Let Down')), findsNothing);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(_playing(tester), 'Let Down');
    });

    testWidgets('they are part of the list: it rests with the last three '
        'showing, and the wheel scrolls up to the rest as far as it is '
        'turned', (tester) async {
      // A window short enough that the list is longer than it.
      await _playInPanel(tester, 'Karma Police', window: const Size(1280, 520));
      _container(tester).read(playbackProvider.notifier).jumpTo(7);
      await tester.pumpAndSettle();
      expect(_playing(tester), 'Electioneering');
      final view = tester.getRect(find.byType(QueueView));
      double top(String title) => tester.getRect(_inDeck(find.text(title))).top;
      double bottom(String title) =>
          tester.getRect(_inDeck(find.text(title))).bottom;

      // At rest: the last three, and of the one before them only an edge.
      for (final title in ['Let Down', 'Karma Police', 'Fitter Happier']) {
        expect(top(title), greaterThan(view.top));
      }
      expect(bottom('Exit Music (for a Film)'), lessThanOrEqualTo(view.top));
      final rest = _list(tester).pixels;
      expect(rest, greaterThan(100));
      final now = top('Electioneering');

      // A turn of the wheel is that much of the list, and no more.
      await _wheel(tester, _slot('Climbing Up the Walls'), -60);
      expect(_list(tester).pixels, rest - 60);
      expect(top('Electioneering'), now + 60);
      expect(top('Exit Music (for a Film)'), greaterThan(view.top));
      expect(bottom('Paranoid Android'), lessThanOrEqualTo(view.top));
      expect(_inDeck(find.text('Played')), findsNothing);

      // On up to the first of them, and no further.
      await _wheel(tester, _inDeck(find.text('Let Down')), -400);
      expect(_list(tester).pixels, 0);
      expect(top('Airbag'), greaterThan(view.top));

      // And back down the same way, on into what is next: nothing closes.
      await _wheel(tester, _inDeck(find.text('Let Down')), rest);
      expect(_list(tester).pixels, rest);
      expect(top('Electioneering'), now);
      await _wheel(tester, _slot('Climbing Up the Walls'), 60);
      expect(_list(tester).pixels, rest + 60);
      expect(_inDeck(find.text('Airbag')), findsOneWidget);
    });

    testWidgets('a song that ends goes in over what plays, and one gone '
        'back to comes out, with the list where it was', (tester) async {
      await _playInPanel(
        tester,
        'Exit Music (for a Film)',
        window: const Size(1280, 520),
      );
      final controller = _container(tester).read(playbackProvider.notifier);
      // What plays, by the button on its card.
      Rect now() => tester.getRect(_inDeck(find.byTooltip('Song options')));
      final was = now();
      final offset = _list(tester).pixels;

      controller.next();
      await tester.pumpAndSettle();
      expect(_playing(tester), 'Let Down');
      expect(_inDeck(find.text('Exit Music (for a Film)')), findsOneWidget);
      expect(now(), was);
      expect(_list(tester).pixels, greaterThan(offset));
      final grown = _list(tester).pixels;

      controller.next();
      await tester.pumpAndSettle();
      expect(now(), was);
      expect(_list(tester).pixels - grown, grown - offset);

      controller.jumpTo(4);
      await tester.pumpAndSettle();
      expect(_playing(tester), 'Let Down');
      expect(now(), was);
      expect(_list(tester).pixels, grown);
    });

    testWidgets('as a song goes in over what plays, nothing under it moves', (
      tester,
    ) async {
      await pumpApp(
        tester,
        desktop,
        server: FakeServer()..streamingAvailable = true,
        motion: true,
      );
      await tester.tap(find.text('OK Computer'));
      await _aWhile(tester);
      await tester.tap(find.text('Exit Music (for a Film)'));
      await _aWhile(tester);
      resize(tester, const Size(1280, 520));
      await _aWhile(tester);
      await tester.tap(find.byTooltip('Up next').first);
      await _aWhile(tester, 20);
      // The heading over what is next, under what plays.
      double heading() => tester.getTopLeft(find.text('Up next').last).dy;
      final was = heading();
      _container(tester).read(playbackProvider.notifier).next();
      for (var frame = 0; frame < 40; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
        expect(heading(), closeTo(was, 0.5));
      }
      expect(_inDeck(find.text('Exit Music (for a Film)')), findsOneWidget);
    });
  });

  testWidgets('with nothing played there is no deck, only what plays', (
    tester,
  ) async {
    await _playFrom(tester, 'Airbag');
    expect(find.bySemanticsLabel(RegExp(r'played songs?$')), findsNothing);
    expect(_inDeck(find.text('Airbag')), findsOneWidget);
  });

  testWidgets('a song that played here says how long ago', (tester) async {
    await _playFrom(tester, 'Airbag');
    _container(tester).read(playbackProvider.notifier).jumpTo(5);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('5 played songs'));
    await tester.pumpAndSettle();
    // Airbag played here; the four after it were skipped past, and say who
    // made them instead.
    expect(
      find.bySemanticsLabel('Play Airbag, played just now'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Play Paranoid Android'), findsOneWidget);
  });

  group('a song going between what plays and the stack', () {
    Future<void> playWithMotion(WidgetTester tester) async {
      await pumpApp(
        tester,
        desktop,
        server: FakeServer()..streamingAvailable = true,
        motion: true,
      );
      await tester.tap(find.text('OK Computer'));
      await _aWhile(tester);
      await tester.tap(find.text('Karma Police'));
      await _aWhile(tester);
      await tester.tap(find.byTooltip('Up next').first);
      await _aWhile(tester);
    }

    testWidgets('ended, what played is seen going behind as the next rises '
        'to the front', (tester) async {
      await playWithMotion(tester);
      final front = tester.getTopLeft(_inDeck(find.text('Karma Police'))).dy;

      _container(tester).read(playbackProvider.notifier).next();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      // Still where it was as it starts, in the look it had playing, over
      // its card in the stack; the next not yet all there.
      final ghost = _inDeck(find.text('Karma Police'));
      expect(ghost, findsNWidgets(2));
      expect(tester.getTopLeft(ghost.last).dy, closeTo(front, 6));
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.takeException(), isNull);
      await _aWhile(tester);
      // Settled: an edge of the stack, over the one that plays now.
      final edge = _inDeck(find.text('Karma Police'));
      expect(edge, findsOneWidget);
      expect(
        tester.getTopLeft(edge).dy,
        lessThan(tester.getTopLeft(_inDeck(find.text('Fitter Happier'))).dy),
      );
      expect(_playing(tester), 'Fitter Happier');
    });

    testWidgets('gone back, the last of the stack comes forward, and what '
        'played goes down to what is next', (tester) async {
      await playWithMotion(tester);
      final edge = tester.getTopLeft(_inDeck(find.text('Let Down'))).dy;
      final front = tester.getTopLeft(_inDeck(find.text('Karma Police'))).dy;

      _container(tester).read(playbackProvider.notifier).jumpTo(4);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      // Coming forward from where its edge was.
      final coming = _inDeck(find.text('Let Down'));
      expect(tester.getTopLeft(coming.first).dy, closeTo(edge, 8));
      // What played is still in the deck, on its way down.
      expect(_inDeck(find.text('Karma Police')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _aWhile(tester);
      expect(_inDeck(find.text('Karma Police')), findsNothing);
      // At the front, where what played was: three edges still show.
      expect(
        tester.getTopLeft(_inDeck(find.text('Let Down'))).dy,
        closeTo(front, 1),
      );
      expect(_playing(tester), 'Let Down');
    });
  });

  group('carried out of the deck', () {
    const before = [
      'Airbag',
      'Paranoid Android',
      'Subterranean Homesick Alien',
      'Exit Music (for a Film)',
      'Let Down',
      'Karma Police',
      'Fitter Happier',
      'Electioneering',
    ];

    testWidgets('with a mouse, a card of the open deck is carried as a row '
        'of what is next, which the rows there part for', (tester) async {
      await _playFrom(tester, 'Exit Music (for a Film)');
      await tester.tap(find.bySemanticsLabel('3 played songs'));
      await tester.pumpAndSettle();
      final first = tester.getRect(_slot('Let Down'));
      final second = tester.getRect(_slot('Karma Police'));
      final third = tester.getTopLeft(find.text('Fitter Happier').last);

      final mouse = await tester.startGesture(
        tester.getCenter(_inDeck(find.text('Airbag'))),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(0, 6));
      await mouse.moveBy(const Offset(0, 6));
      await tester.pumpAndSettle();
      // Over the deck still: drawn as a row, and nothing has moved for it.
      expect(_carriedRow(find.text('Airbag')), findsOneWidget);
      expect(tester.getRect(_slot('Let Down')), first);
      expect(tester.getTopLeft(find.text('Fitter Happier').last), third);

      // Over the second row: it and those after it move down a row.
      await mouse.moveTo(second.center);
      await tester.pumpAndSettle();
      final carried = tester.getRect(_carriedRow(find.byType(Material)).first);
      expect(carried.center.dy, closeTo(second.center.dy, 1));
      expect(carried.width, second.width);
      expect(carried.height, second.height);
      expect(
        tester.getTopLeft(find.text('Fitter Happier').last).dy,
        closeTo(third.dy + second.height, 0.5),
      );
      expect(
        tester.getTopLeft(find.text('Karma Police').last).dy,
        greaterThan(second.bottom),
      );
      expect(
        tester.getTopLeft(find.text('Let Down').last).dy,
        lessThan(second.top),
      );

      await mouse.up();
      await tester.pumpAndSettle();
      expect(_queue(tester).take(7), [
        'Paranoid Android',
        'Subterranean Homesick Alien',
        'Exit Music (for a Film)',
        'Let Down',
        'Airbag',
        'Karma Police',
        'Fitter Happier',
      ]);
      expect(_playing(tester), 'Exit Music (for a Film)');
      // One of the rows now, and nothing carried.
      expect(_carriedRow(find.text('Airbag')), findsNothing);
      expect(_slot('Airbag'), findsOneWidget);
      expect(_inDeck(find.text('Airbag')), findsNothing);
    });

    testWidgets('let go, it goes down into the room made for it, and no row '
        'jumps as it becomes one of them', (tester) async {
      await pumpApp(
        tester,
        desktop,
        server: FakeServer()..streamingAvailable = true,
        motion: true,
      );
      await tester.tap(find.text('OK Computer'));
      await _aWhile(tester);
      await tester.tap(find.text('Exit Music (for a Film)'));
      await _aWhile(tester);
      await tester.tap(find.byTooltip('Up next').first);
      await _aWhile(tester, 20);
      final second = tester.getRect(_slot('Karma Police'));
      double top(String title) => tester.getTopLeft(find.text(title).last).dy;
      final was = top('Karma Police');

      final mouse = await tester.startGesture(
        tester.getCenter(_inDeck(find.text('Subterranean Homesick Alien'))),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(0, 6));
      await mouse.moveBy(const Offset(0, 6));
      await tester.pump();
      // Held a little under the middle of the second row.
      await mouse.moveTo(second.center + const Offset(0, 14));
      await _aWhile(tester);
      expect(top('Karma Police'), closeTo(was + second.height, 0.5));

      await mouse.up();
      var karma = top('Karma Police');
      var carried = top('Subterranean Homesick Alien');
      for (var frame = 0; frame < 40; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
        // What was carried goes to its place, and the rows glide: nothing
        // goes a row's height in a frame.
        expect((top('Karma Police') - karma).abs(), lessThan(24));
        expect(
          (top('Subterranean Homesick Alien') - carried).abs(),
          lessThan(24),
        );
        karma = top('Karma Police');
        carried = top('Subterranean Homesick Alien');
      }
      await _aWhile(tester);
      expect(_queue(tester).skip(2).take(4), [
        'Exit Music (for a Film)',
        'Let Down',
        'Subterranean Homesick Alien',
        'Karma Police',
      ]);
      expect(
        tester.getRect(_slot('Subterranean Homesick Alien')).bottom,
        closeTo(tester.getRect(_slot('Karma Police')).top, 0.5),
      );
      expect(
        _carriedRow(find.text('Subterranean Homesick Alien')),
        findsNothing,
      );
    });

    /// Picks [title] up out of the spread stack with the mouse.
    Future<TestGesture> pickUpFromStack(
      WidgetTester tester,
      String title,
    ) async {
      final mouse = await tester.startGesture(
        tester.getCenter(_inDeck(find.text(title))),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(0, 6));
      await mouse.moveBy(const Offset(0, 6));
      await tester.pump();
      return mouse;
    }

    testWidgets('past the last of what is next, it goes last', (tester) async {
      await _playInPanel(tester, 'Karma Police');
      _container(tester).read(playbackProvider.notifier).jumpTo(10);
      await tester.pumpAndSettle();
      expect(_playing(tester), 'Lucky');
      final last = tester.getRect(_slot('The Tourist'));
      final mouse = await pickUpFromStack(tester, 'Electioneering');
      expect(_carriedRow(find.text('Electioneering')), findsOneWidget);
      // Nothing moves for one of the stack being picked up.
      expect(tester.getRect(_slot('The Tourist')), last);
      await mouse.moveTo(Offset(last.center.dx, last.bottom + 20));
      await tester.pumpAndSettle();
      // Nothing after it to move.
      expect(tester.getRect(_slot('The Tourist')), last);
      await mouse.up();
      await tester.pumpAndSettle();
      final queue = _queue(tester);
      expect(queue.sublist(queue.length - 3), [
        'Lucky',
        'The Tourist',
        'Electioneering',
      ]);
      expect(_playing(tester), 'Lucky');
      expect(
        tester.getRect(_slot('Electioneering')).top,
        closeTo(tester.getRect(_slot('The Tourist')).bottom, 0.5),
      );
    });

    testWidgets('with nothing next, it is the first of it', (tester) async {
      await _playInPanel(tester, 'Karma Police');
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();
      final mouse = await pickUpFromStack(
        tester,
        'Subterranean Homesick Alien',
      );
      final empty = tester.getRect(find.textContaining('Empty.'));
      await mouse.moveTo(empty.center);
      await tester.pumpAndSettle();
      await mouse.up();
      await tester.pumpAndSettle();
      final queue = _queue(tester);
      expect(queue.sublist(queue.length - 2), [
        'Karma Police',
        'Subterranean Homesick Alien',
      ]);
      expect(_playing(tester), 'Karma Police');
      expect(find.textContaining('Empty.'), findsNothing);
      expect(_slot('Subterranean Homesick Alien'), findsOneWidget);
    });

    testWidgets('let go over the deck, it goes back where it was', (
      tester,
    ) async {
      await _playFrom(tester, 'Karma Police');
      await tester.tap(find.bySemanticsLabel('5 played songs'));
      await tester.pumpAndSettle();
      final mouse = await tester.startGesture(
        tester.getCenter(_inDeck(find.text('Airbag'))),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(0, 6));
      await mouse.moveBy(const Offset(0, 30));
      await tester.pump();
      await mouse.up();
      await tester.pumpAndSettle();
      expect(_queue(tester).take(8), before);
      expect(_playing(tester), 'Karma Police');
      expect(_carriedRow(find.text('Airbag')), findsNothing);
      expect(_inDeck(find.text('Airbag')), findsOneWidget);
    });

    testWidgets('taken well off to the side of the list, it goes nowhere, '
        'and the rows close up', (tester) async {
      await _playInPanel(tester, 'Karma Police');
      final first = tester.getRect(_slot('Fitter Happier'));
      final mouse = await pickUpFromStack(tester, 'Let Down');
      await mouse.moveTo(first.center);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Fitter Happier').last).dy,
        greaterThan(first.bottom),
      );
      // Over the page beside the panel.
      await mouse.moveTo(Offset(first.left - 200, first.center.dy));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Fitter Happier').last).dy,
        lessThan(first.bottom),
      );
      await mouse.up();
      await tester.pumpAndSettle();
      expect(_queue(tester).take(8), before);
      expect(_carriedRow(find.text('Let Down')), findsNothing);
    });

    testWidgets('by its handle, with a finger', (tester) async {
      await _playFrom(tester, 'Karma Police');
      await tester.tap(find.bySemanticsLabel('5 played songs'));
      await tester.pumpAndSettle();
      // The last card's handle: Let Down's.
      final handle = _inDeck(find.byTooltip('Drag into Up next')).last;
      final row = tester.getRect(
        find.ancestor(
          of: find.text('Fitter Happier').last,
          matching: find.byType(UpNextSlot),
        ),
      );
      final finger = await tester.startGesture(tester.getCenter(handle));
      await finger.moveBy(const Offset(0, 30));
      await tester.pump();
      // The upper half of the first row: before it.
      await finger.moveTo(Offset(row.center.dx, row.top + 6));
      await tester.pump();
      await finger.up();
      await tester.pumpAndSettle();
      expect(_queue(tester).take(7), [
        'Airbag',
        'Paranoid Android',
        'Subterranean Homesick Alien',
        'Exit Music (for a Film)',
        'Karma Police',
        'Let Down',
        'Fitter Happier',
      ]);
      expect(_playing(tester), 'Karma Police');
    });

    testWidgets('out of the held stack: slid on down past what plays, the '
        'card comes with the finger', (tester) async {
      await _playFrom(tester, 'Karma Police');
      final hold = await tester.startGesture(
        tester.getCenter(find.bySemanticsLabel('5 played songs')),
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
      await hold.moveTo(
        tester.getCenter(_inDeck(find.text('Exit Music (for a Film)'))),
      );
      await tester.pump();
      // Down over what plays: carried, but nowhere to go yet.
      await hold.moveTo(tester.getCenter(_inDeck(find.text('Karma Police'))));
      await tester.pump();
      final row = tester.getRect(
        find.ancestor(
          of: find.text('Electioneering').last,
          matching: find.byType(UpNextSlot),
        ),
      );
      await hold.moveTo(Offset(row.center.dx, row.top + 6));
      await tester.pump();
      await hold.up();
      await tester.pumpAndSettle();
      expect(_queue(tester).take(8), [
        'Airbag',
        'Paranoid Android',
        'Subterranean Homesick Alien',
        'Let Down',
        'Karma Police',
        'Fitter Happier',
        'Exit Music (for a Film)',
        'Electioneering',
      ]);
      // Carried, not played.
      expect(_playing(tester), 'Karma Police');
    });
  });

  group('beside the track set large, in a wide window\'s player', () {
    testWidgets('the played songs are over what is up next, with no card '
        'for what plays', (tester) async {
      await _playInPlayer(tester, 'Karma Police');
      for (final title in [
        'Subterranean Homesick Alien',
        'Exit Music (for a Film)',
        'Let Down',
      ]) {
        expect(_inDeck(find.text(title)), findsOneWidget);
      }
      // What plays is beside them already.
      expect(_inDeck(find.text('Karma Police')), findsNothing);
      final deck = tester.getRect(find.byType(QueueDeck));
      final heading = tester.getRect(_inPlayer(find.text('Up next')));
      expect(heading.top, greaterThanOrEqualTo(deck.bottom));
      expect(
        tester.getRect(_slot('Fitter Happier')).top,
        greaterThan(heading.bottom),
      );
      // The nearest of them is whole: nothing is in front of it.
      final nearest = tester.getRect(find.bySemanticsLabel('Play Let Down'));
      expect(nearest.bottom, closeTo(deck.bottom, 0.5));
    });

    testWidgets('with nothing played, only what is up next is there', (
      tester,
    ) async {
      await _playInPlayer(tester, 'Airbag');
      expect(find.bySemanticsLabel(RegExp(r'played songs?$')), findsNothing);
      expect(tester.getSize(find.byType(QueueDeck)).height, 0);
      expect(_inDeck(find.text('Airbag')), findsNothing);
    });

    testWidgets('one is clicked to play from it, and the wheel scrolls up '
        'to the ones before, with nothing to open', (tester) async {
      final semantics = tester.ensureSemantics();
      // A window short enough that the list is longer than its column.
      await _playInPlayer(
        tester,
        'Karma Police',
        window: const Size(1280, 640),
      );
      _container(tester).read(playbackProvider.notifier).jumpTo(6);
      await tester.pumpAndSettle();
      final next = tester.getRect(_slot('Electioneering'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(10, 10));
      addTearDown(mouse.removePointer);
      final card = tester.getCenter(_inDeck(find.text('Karma Police')));
      await mouse.moveTo(card);
      await tester.pumpAndSettle();
      // Nothing moves for being pointed at.
      expect(tester.getRect(_slot('Electioneering')), next);
      expect(find.bySemanticsLabel(RegExp(r'played songs?$')), findsNothing);

      // The wheel is that much of the list.
      final rest = _list(tester).pixels;
      expect(rest, greaterThan(60));
      await _wheel(tester, _slot('Electioneering'), -60);
      expect(_list(tester).pixels, rest - 60);
      expect(tester.getRect(_slot('Electioneering')).top, next.top + 60);
      expect(_inDeck(find.text('Played')), findsNothing);
      await _wheel(tester, _slot('Electioneering'), 60);
      expect(tester.getRect(_slot('Electioneering')), next);

      await mouse.down(card);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(_playing(tester), 'Karma Police');
      semantics.dispose();
    });

    testWidgets('one is dragged out into what is up next, whose rows part '
        'for it', (tester) async {
      await _playInPlayer(tester, 'Karma Police');
      final second = tester.getRect(_slot('Electioneering'));
      final mouse = await tester.startGesture(
        tester.getCenter(_inDeck(find.text('Exit Music (for a Film)'))),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(0, 6));
      await mouse.moveBy(const Offset(0, 6));
      await tester.pump();
      expect(_carriedRow(find.text('Exit Music (for a Film)')), findsOneWidget);
      await mouse.moveTo(second.center);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(_slot('Electioneering')).top,
        second.top,
        reason: 'what parts is inside the row, which keeps its place',
      );
      expect(
        tester.getTopLeft(_inPlayer(find.text('Electioneering'))).dy,
        greaterThan(second.bottom),
      );
      await mouse.up();
      await tester.pumpAndSettle();
      expect(_queue(tester).skip(3).take(5), [
        'Let Down',
        'Karma Police',
        'Fitter Happier',
        'Exit Music (for a Film)',
        'Electioneering',
      ]);
      expect(_playing(tester), 'Karma Police');
      expect(_inDeck(find.text('Exit Music (for a Film)')), findsNothing);
    });

    testWidgets('in a tall window, where everything is set larger, covers '
        'are whole: neither squeezed nor over one another', (tester) async {
      // As a window filling a large screen is.
      await _playInPlayer(
        tester,
        'Karma Police',
        window: const Size(3072, 1728),
      );
      Rect cover(Finder within) => tester.getRect(
        find.descendant(of: within, matching: find.byType(ArtImage)),
      );
      // What is up next: larger than a row of a list is let be.
      final first = cover(_slot('Fitter Happier'));
      final second = cover(_slot('Electioneering'));
      expect(first.width, greaterThan(70));
      expect(first.height, closeTo(first.width, 0.01));
      expect(second.top, greaterThan(first.bottom + 8));
      final row = tester.getRect(_slot('Fitter Happier'));
      expect(first.top, greaterThan(row.top));
      expect(first.bottom, lessThan(row.bottom));

      // The played songs' cards.
      for (final title in ['Exit Music (for a Film)', 'Let Down']) {
        final card = find.bySemanticsLabel(
          RegExp('^Play ${RegExp.escape(title)}'),
        );
        expect(cover(card).bottom, lessThan(tester.getRect(card).bottom));
      }
    });
  });
}
