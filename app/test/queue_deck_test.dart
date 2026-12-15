// Up next's deck: what plays as a card, what played stacked behind it,
// brought out as rows by scrolling back, a tap or a wheel, played from, and
// carried out of into what is next.

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    show Material, Rect, Scrollable, ScrollableState, ScrollPosition, Size;
import 'package:modulo/app.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/queue_deck.dart';
import 'package:modulo/shell/queue_view.dart';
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
/// beside the page: where a mouse points, and the cards of the stack show
/// their names.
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
/// is up next: where a finger touches the stack rather than a mouse pointing.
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

/// Turns a mouse's wheel over [over], [dy] down, and waits for the list to
/// come to rest.
Future<void> _wheel(WidgetTester tester, Finder over, double dy) async {
  await tester.sendEventToBinding(
    PointerScrollEvent(
      position: tester.getCenter(over),
      scrollDelta: Offset(0, dy),
    ),
  );
  // Left alone a moment, it settles on a whole song.
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pumpAndSettle();
}

/// The played songs that are out of the stack as rows, by their buttons.
Finder _row(String title) =>
    find.bySemanticsLabel(RegExp('^Play ${RegExp.escape(title)}(,|\$)'));

/// How tall a row out of the stack is, and how far it is to the next.
const _rowHeight = 58.0;
const _pitch = 64.0;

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
    // Edges of cards, not rows: none is pressed by itself.
    expect(_row('Let Down'), findsNothing);
  });

  testWidgets('dragged down at its top, the list goes on into the stack: a '
      'song comes out as a row, what plays goes down with the finger, and '
      'the stack stays where it is', (tester) async {
    await _playFrom(tester, 'Karma Police');
    final list = _list(tester);
    final rest = list.pixels;
    double top(String title) => tester.getTopLeft(_inDeck(find.text(title))).dy;
    final stack = top('Subterranean Homesick Alien');
    final drag = await tester.startGesture(
      tester.getCenter(find.text('Up next').last),
    );
    // Past where a drag is told from a tap.
    await drag.moveBy(const Offset(0, 30));
    await tester.pump();
    final now = top('Karma Police');
    final from = list.pixels;
    await drag.moveBy(const Offset(0, 40));
    await tester.pump();
    // The list scrolled, as any list does, and nothing else moved it.
    expect(list.pixels, closeTo(from - 40, 0.5));
    expect(top('Karma Police'), closeTo(now + 40, 0.5));
    // The stack is over it still, the next one back now on its last edge.
    expect(top('Paranoid Android'), closeTo(stack, 0.5));

    await drag.up();
    await tester.pumpAndSettle();
    // At rest with a whole song out.
    expect(list.pixels, rest - _pitch);
    expect(tester.getSize(_row('Let Down')).height, _rowHeight);
    expect(_row('Exit Music (for a Film)'), findsNothing);
    expect(top('Paranoid Android'), stack);
    expect(_inDeck(find.text('+1')), findsOneWidget);
    expect(_playing(tester), 'Karma Police');
  });

  testWidgets('thrown down, they keep coming, and the list comes to rest '
      'with a whole song out', (tester) async {
    await _playFrom(tester, 'Karma Police');
    final list = _list(tester);
    final rest = list.pixels;
    await tester.fling(find.text('Up next').last, const Offset(0, 90), 1400);
    await tester.pumpAndSettle();
    expect(list.pixels, lessThan(rest - _pitch));
    // Where each of the five leaves it whole: an edge less to go for each
    // of the last three, as the stack gets shorter.
    expect([0.0, 36.0, 80.0, 124.0, 188.0], contains(list.pixels));
    expect(_playing(tester), 'Karma Police');
  });

  testWidgets('thrown down, a flick brings a few out, not all of them', (
    tester,
  ) async {
    await _playFrom(tester, 'The Tourist');
    final list = _list(tester);
    final rest = list.pixels;
    await tester.fling(find.text('Up next').last, const Offset(0, 60), 800);
    await tester.pumpAndSettle();
    expect(list.pixels, lessThanOrEqualTo(rest - _pitch));
    expect(list.pixels, greaterThanOrEqualTo(rest - 4 * _pitch));
  });

  testWidgets('thrown down, the list glides on a while before it stops, '
      'rather than stopping dead', (tester) async {
    await _playFrom(tester, 'The Tourist');
    final list = _list(tester);
    await tester.fling(find.text('Up next').last, const Offset(0, 60), 2500);
    final at = <double>[];
    for (var frame = 0; frame < 50; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      at.add(list.pixels);
    }
    // Still on its way at a third of a second, and at rest by the end, on
    // a whole song.
    expect(at[18] - at[24], greaterThan(2));
    expect(at[48], at[49]);
    await tester.pumpAndSettle();
    expect(list.pixels, at.last);
  });

  testWidgets('thrown back from what is next, the list stops where it rests, '
      'the last three stacked over what plays', (tester) async {
    await _playFrom(tester, 'Paranoid Android');
    final list = _list(tester);
    final rest = list.pixels;
    final middle = tester.getCenter(find.byType(Scrollable).last);
    await tester.dragFrom(middle, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(list.pixels, greaterThan(rest + 200));

    await tester.flingFrom(middle, const Offset(0, 100), 3000);
    await tester.pumpAndSettle();
    expect(list.pixels, rest);
    expect(_row('Airbag'), findsNothing);
  });

  testWidgets('let go just under where it rests, the list comes to rest '
      'there; further down, it stays', (tester) async {
    await _playFrom(tester, 'Paranoid Android');
    final list = _list(tester);
    final rest = list.pixels;
    final middle = tester.getCenter(find.byType(Scrollable).last);
    Future<void> letGoAfter(double dy) async {
      final drag = await tester.startGesture(middle);
      // Past where a drag is told from a tap, then held still.
      await drag.moveBy(const Offset(0, -30));
      await tester.pump(const Duration(milliseconds: 16));
      await drag.moveBy(Offset(0, -dy));
      await tester.pump(const Duration(milliseconds: 300));
      await drag.up();
      await tester.pumpAndSettle();
    }

    await letGoAfter(20);
    expect(list.pixels, rest);

    await letGoAfter(120);
    expect(list.pixels, greaterThan(rest + 100));
  });

  testWidgets('thrown in from the played songs, the list stops where it '
      'rests, not on into what is next', (tester) async {
    await _playFrom(tester, 'Exit Music (for a Film)');
    final list = _list(tester);
    final rest = list.pixels;
    await tester.tap(find.bySemanticsLabel('3 played songs'));
    await tester.pumpAndSettle();
    expect(list.pixels, 0);

    await tester.flingFrom(
      tester.getCenter(find.byType(Scrollable).last),
      const Offset(0, -100),
      3000,
    );
    await tester.pumpAndSettle();
    expect(list.pixels, rest);
    expect(find.bySemanticsLabel('3 played songs'), findsOneWidget);
  });

  testWidgets('dragged back up, they go back into the stack before the list '
      'moves on', (tester) async {
    await _playFrom(tester, 'Subterranean Homesick Alien');
    final list = _list(tester);
    final rest = list.pixels;
    await tester.tap(find.bySemanticsLabel('2 played songs'));
    await tester.pumpAndSettle();
    expect(list.pixels, 0);
    expect(_row('Airbag'), findsOneWidget);

    await tester.drag(find.text('Up next').last, Offset(0, -rest - 80));
    await tester.pumpAndSettle();
    // Both back in it, and the list on down past where it rests.
    expect(find.bySemanticsLabel('2 played songs'), findsOneWidget);
    expect(_row('Airbag'), findsNothing);
    expect(list.pixels, greaterThan(rest + 20));
  });

  testWidgets('tapped, the stack brings five more out, and one tapped plays '
      'from there', (tester) async {
    await _playFrom(tester, 'The Tourist');
    final list = _list(tester);
    final rest = list.pixels;
    expect(_inDeck(find.text('+8')), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('11 played songs'));
    await tester.pumpAndSettle();
    expect(list.pixels, rest - 5 * _pitch);
    for (final title in [
      'Fitter Happier',
      'Electioneering',
      'Climbing Up the Walls',
      'No Surprises',
      'Lucky',
    ]) {
      expect(tester.getSize(_row(title)).height, _rowHeight);
    }
    // The rest are a stack still, over the rows, the next three named.
    expect(_inDeck(find.text('+3')), findsOneWidget);
    expect(_row('Karma Police'), findsNothing);
    expect(
      tester.getTopLeft(_inDeck(find.text('Karma Police'))).dy,
      lessThan(tester.getRect(_row('Fitter Happier')).top),
    );

    await tester.tap(_row('No Surprises'));
    await tester.pumpAndSettle();
    expect(_playing(tester), 'No Surprises');
    // Whole again around it: none out, and the list at rest.
    expect(find.bySemanticsLabel('9 played songs'), findsOneWidget);
    expect(_row('Climbing Up the Walls'), findsNothing);
    expect(list.pixels, rest - 2 * _pitch);
  });

  testWidgets('what plays, tapped with songs out over it, gathers them', (
    tester,
  ) async {
    await _playFrom(tester, 'Karma Police');
    final list = _list(tester);
    final rest = list.pixels;
    await tester.tap(find.bySemanticsLabel('5 played songs'));
    await tester.pumpAndSettle();
    expect(list.pixels, 0);
    expect(_row('Airbag'), findsOneWidget);
    // All of them out: no stack left to count.
    expect(find.bySemanticsLabel('5 played songs'), findsNothing);

    await tester.tap(_inDeck(find.text('Karma Police')));
    await tester.pumpAndSettle();
    expect(list.pixels, rest);
    expect(_row('Airbag'), findsNothing);
    expect(find.bySemanticsLabel('5 played songs'), findsOneWidget);
    expect(_playing(tester), 'Karma Police');
  });

  testWidgets('with so many out that what plays is off the foot of the '
      'list, there is a way back to it', (tester) async {
    await _playFrom(tester, 'The Tourist');
    final list = _list(tester);
    final rest = list.pixels;
    await tester.tap(find.bySemanticsLabel('11 played songs'));
    await tester.pumpAndSettle();
    expect(find.text('Now playing'), findsNothing);
    await tester.tap(find.bySemanticsLabel('11 played songs'));
    await tester.pumpAndSettle();
    expect(_inDeck(find.text('The Tourist')).hitTestable(), findsNothing);

    await tester.tap(find.text('Now playing'));
    await tester.pumpAndSettle();
    expect(list.pixels, rest);
    expect(find.text('Now playing'), findsNothing);
    expect(_inDeck(find.text('The Tourist')).hitTestable(), findsOneWidget);
  });

  testWidgets('with songs out, one that ends is the row over what plays, '
      'which stays where it is', (tester) async {
    await _playFrom(tester, 'Karma Police');
    final list = _list(tester);
    await tester.drag(find.text('Up next').last, const Offset(0, 150));
    await tester.pumpAndSettle();
    final out = list.pixels;
    expect(_row('Exit Music (for a Film)'), findsOneWidget);
    expect(_row('Subterranean Homesick Alien'), findsNothing);
    final now = tester.getRect(_inDeck(find.byTooltip('Song options')));

    _container(tester).read(playbackProvider.notifier).next();
    await tester.pumpAndSettle();
    expect(_playing(tester), 'Fitter Happier');
    expect(tester.getRect(_inDeck(find.byTooltip('Song options'))), now);
    // As many out as were: the one that ended, and one fewer of the others.
    expect(list.pixels, out + _pitch);
    expect(tester.getSize(_row('Karma Police')).height, _rowHeight);
    expect(_row('Let Down'), findsOneWidget);
    expect(_row('Exit Music (for a Film)'), findsNothing);
  });

  group('for a mouse, in a window', () {
    testWidgets('the cards of the stack show their names, and nothing moves '
        'as they are pointed at; a click plays the one under the pointer', (
      tester,
    ) async {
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
      // The stack is not one thing to press: its count is, for more.
      expect(
        find.bySemanticsLabel(RegExp(r'^\d+ played songs?$')),
        findsNothing,
      );
      expect(find.bySemanticsLabel('2 more played songs'), findsOneWidget);

      // Each card is a button of its own, as a row is.
      expect(_row('Let Down'), findsOneWidget);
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

    testWidgets('the wheel at the top of the list goes on into the stack, '
        'two songs a turn, gliding; and back out of it before the list '
        'moves on', (tester) async {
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
      // A window short enough that the list is longer than it.
      resize(tester, const Size(1280, 520));
      await _aWhile(tester);
      await tester.tap(find.byTooltip('Up next').first);
      await _aWhile(tester, 20);
      _container(tester).read(playbackProvider.notifier).jumpTo(7);
      await _aWhile(tester, 20);
      expect(_playing(tester), 'Electioneering');
      final list = _list(tester);
      final rest = list.pixels;
      double top(String title) => tester.getRect(_inDeck(find.text(title))).top;
      final now = top('Electioneering');
      final stack = top('Let Down');
      // Over the middle of the list, whatever is there.
      final over = tester.getCenter(find.byType(QueueView));
      Future<void> turn(double dy) async {
        await tester.sendEventToBinding(
          PointerScrollEvent(position: over, scrollDelta: Offset(0, dy)),
        );
      }

      await turn(-100);
      // Not there at once: it glides.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(list.pixels, lessThan(rest));
      expect(list.pixels, greaterThan(rest - 2 * _pitch));
      await _aWhile(tester, 20);
      expect(list.pixels, rest - 2 * _pitch);
      expect(top('Electioneering'), now + 2 * _pitch);
      expect(tester.getSize(_row('Fitter Happier')).height, _rowHeight);
      expect(tester.getSize(_row('Karma Police')).height, _rowHeight);
      // The stack is where it was, the next three on it.
      expect(top('Subterranean Homesick Alien'), stack);
      expect(tester.getSize(_row('Let Down')).height, greaterThan(_rowHeight));

      // On up to the first of them, and no further.
      await turn(-900);
      await _aWhile(tester, 30);
      expect(list.pixels, 0);
      expect(tester.getSize(_row('Airbag')).height, _rowHeight);

      // Back down: they go in first, and the list stops where it rests.
      await turn(900);
      await _aWhile(tester, 30);
      expect(list.pixels, rest);
      expect(top('Electioneering'), now);
      // The next turn is the list's own, as far as it is turned.
      await turn(60);
      await _aWhile(tester, 30);
      expect(list.pixels, rest + 60);
    });

    testWidgets('for someone who asks for less motion, the wheel moves it as '
        'far as it turns, and it comes to rest on a whole song', (
      tester,
    ) async {
      await _playInPanel(tester, 'Karma Police', window: const Size(1280, 520));
      final list = _list(tester);
      final rest = list.pixels;
      // Over what plays, which is on screen wherever the list is.
      final over = _inDeck(find.byTooltip('Song options'));
      await _wheel(tester, over, -50);
      expect(list.pixels, rest - _pitch);
      expect(tester.getSize(_row('Let Down')).height, _rowHeight);
      await _wheel(tester, over, 80);
      expect(list.pixels, rest + 16);
    });

    testWidgets('the count, clicked, brings five more out; pointed at, a '
        'handle says what it is while the list moves under it', (tester) async {
      final semantics = tester.ensureSemantics();
      await _playInPanel(tester, 'Karma Police', window: const Size(1280, 520));
      _container(tester).read(playbackProvider.notifier).jumpTo(7);
      await tester.pumpAndSettle();
      final list = _list(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(10, 10));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(
        tester.getCenter(_inDeck(find.byTooltip('Drag into Up next')).last),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Drag into Up next'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('4 more played songs'));
      await tester.pumpAndSettle();
      // Seven played: five rows, and two left in the stack with no count.
      expect(list.pixels, 2 * (_pitch - 40) - 8);
      expect(
        tester.getSize(_row('Subterranean Homesick Alien')).height,
        _rowHeight,
      );
      expect(
        tester.getSize(_row('Paranoid Android')).height,
        greaterThan(_rowHeight),
      );
      expect(find.bySemanticsLabel(RegExp('more played songs?')), findsNothing);
      semantics.dispose();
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

    testWidgets('the first song to end comes in over what plays, which goes '
        'down to make room for it a little at a time', (tester) async {
      await pumpApp(
        tester,
        desktop,
        server: FakeServer()..streamingAvailable = true,
        motion: true,
      );
      await tester.tap(find.text('OK Computer'));
      await _aWhile(tester);
      await tester.tap(find.text('Airbag'));
      await _aWhile(tester);
      await tester.tap(find.byTooltip('Up next').first);
      await _aWhile(tester, 20);
      double heading() => tester.getTopLeft(find.text('Up next').last).dy;
      final was = heading();
      var at = was;
      _container(tester).read(playbackProvider.notifier).next();
      for (var frame = 0; frame < 40; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
        // Down, never a card's edge in one frame.
        expect(heading() - at, inInclusiveRange(-0.01, 14));
        at = heading();
      }
      await _aWhile(tester);
      expect(heading(), greaterThan(was + 30));
      expect(_row('Airbag'), findsOneWidget);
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

    testWidgets('with a mouse, a row out of the stack is carried as a row of '
        'what is next, which the rows there part for', (tester) async {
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

    /// Picks [title] up out of the stack with the mouse.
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
      // The last row's handle: Let Down's.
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
      // The rows closed up over where it was: the four left, still out.
      expect(_row('Exit Music (for a Film)'), findsOneWidget);
      expect(_row('Let Down'), findsNothing);
    });

    testWidgets('by the handle of a card of the stack, with a mouse', (
      tester,
    ) async {
      await _playInPanel(tester, 'Karma Police');
      final handle = find.descendant(
        of: _row('Exit Music (for a Film)'),
        matching: find.byTooltip('Drag into Up next'),
      );
      final row = tester.getRect(_slot('Electioneering'));
      final mouse = await tester.startGesture(
        tester.getCenter(handle),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(0, 4));
      await tester.pump();
      expect(_carriedRow(find.text('Exit Music (for a Film)')), findsOneWidget);
      await mouse.moveTo(Offset(row.center.dx, row.top + 6));
      await tester.pumpAndSettle();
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
    });

    testWidgets('held at the foot of the list with songs out, the list goes '
        'on under it: they go back into the stack, its own card with them, '
        'and it is still let go among what is next', (tester) async {
      await _playFrom(tester, 'Lucky');
      final list = _list(tester);
      final rest = list.pixels;
      await tester.tap(find.bySemanticsLabel('10 played songs'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('10 played songs'));
      await tester.pumpAndSettle();
      expect(list.pixels, 0);
      // What is next is off the foot of the list.
      expect(_slot('The Tourist').hitTestable(), findsNothing);

      final handle = find.descendant(
        of: _row('Paranoid Android'),
        matching: find.byTooltip('Drag into Up next'),
      );
      final finger = await tester.startGesture(tester.getCenter(handle));
      await finger.moveBy(const Offset(0, 30));
      await tester.pump();
      final view = tester.getRect(find.byType(QueueView));
      await finger.moveTo(Offset(view.center.dx, view.bottom - 6));
      for (var frame = 0; frame < 160; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      // All back in the stack, the one carried with them.
      expect(list.pixels, rest);
      expect(_row('Paranoid Android'), findsNothing);
      expect(_carriedRow(find.text('Paranoid Android')), findsOneWidget);

      final slot = tester.getRect(_slot('The Tourist'));
      await finger.moveTo(Offset(slot.center.dx, slot.top + 6));
      await tester.pump();
      await finger.up();
      await tester.pumpAndSettle();
      final queue = _queue(tester);
      expect(queue.sublist(queue.length - 3), [
        'Lucky',
        'Paranoid Android',
        'The Tourist',
      ]);
      expect(_carriedRow(find.text('Paranoid Android')), findsNothing);
      expect(find.bySemanticsLabel('9 played songs'), findsOneWidget);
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

    testWidgets('one is clicked to play from it, and the wheel brings the '
        'ones before out from under the stack', (tester) async {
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

      // The wheel takes the list back into the stack: the nearest comes out
      // as a row, and what is next goes down by as much.
      final rest = _list(tester).pixels;
      final edge = tester.getSize(_row('Karma Police')).height;
      await _wheel(tester, _slot('Electioneering'), -40);
      final out = tester.getSize(_row('Karma Police')).height;
      expect(out, greaterThan(edge));
      expect(_list(tester).pixels, closeTo(rest - out - 6, 0.01));
      expect(
        tester.getRect(_slot('Electioneering')).top,
        closeTo(next.top + out + 6, 0.01),
      );
      await _wheel(tester, _slot('Electioneering'), 60);
      expect(tester.getRect(_slot('Electioneering')), next);
      expect(_list(tester).pixels, rest);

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
        final card = _row(title);
        expect(cover(card).bottom, lessThan(tester.getRect(card).bottom));
      }

      // The count of those further back has room for its words, set large
      // as they are, and is not cut off at the top of the list.
      final count = _inDeck(find.text('+2'));
      final words = tester.renderObject<RenderParagraph>(count);
      expect(words.textSize.height, lessThanOrEqualTo(words.size.height));
      final list = tester.getRect(
        find
            .ancestor(
              of: find.byType(QueueDeck),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(tester.getRect(count).top, greaterThanOrEqualTo(list.top));
    });
  });
}
