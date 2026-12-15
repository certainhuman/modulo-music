// The full player and its queue: opened from the player bar, with what is
// up next to reorder, take out, jump to and clear; and "Play next" and "Add
// to queue" in the menus of tracks and albums.

import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/queue_view.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/linked_text.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PlaybackState _playback(WidgetTester tester) =>
    _container(tester).read(playbackProvider);

List<String> _queued(WidgetTester tester) => [
  for (final item in _playback(tester).queue) item.track.title,
];

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile));

/// Plays "Paranoid Android", the one track of "OK Computer" with audio.
Future<void> _playOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
}

/// Picks [item] from the menu of the track row showing [title].
Future<void> _fromTrackMenu(
  WidgetTester tester,
  String title,
  String item,
) async {
  await scrollTo(tester, _row(title));
  await tester.tap(
    find.descendant(of: _row(title).first, matching: find.byTooltip('More')),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

/// Opens the full player from the cover in the bar.
Future<void> _openPlayer(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(NowPlayingBar),
      matching: find.byTooltip('Open the player'),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a track plays next, or at the end, from its menu', (
    tester,
  ) async {
    final server = FakeServer()..streamingAvailable = true;
    final app = await pumpApp(tester, desktop, server: server);
    await _playOkComputer(tester);
    expect(_playback(tester).current!.track.title, 'Paranoid Android');

    await _fromTrackMenu(tester, 'Airbag', 'Play next');
    expect(find.text('Playing "Airbag" next.'), findsOneWidget);
    await _fromTrackMenu(tester, 'Karma Police', 'Add to queue');
    expect(find.text('Added "Karma Police" to the queue.'), findsOneWidget);

    final queue = _queued(tester);
    expect(queue.lastIndexOf('Airbag'), _playback(tester).index + 1);
    expect(queue.last, 'Karma Police');
    expect(app.engine.queue, hasLength(queue.length));
  });

  testWidgets('an album plays next from its menu in the library', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await _playOkComputer(tester);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('Fixtures'),
          matching: find.byType(CoverTile),
        ),
        matching: find.byTooltip('Album options'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play next'));
    await tester.pumpAndSettle();

    expect(find.text('Playing "Fixtures" next.'), findsOneWidget);
    expect(_queued(tester), ['Paranoid Android', 'Night Drive']);
    expect(app.engine.calls, contains('insert 1'));
  });

  testWidgets('in the bar, the heart is right after what is playing', (
    tester,
  ) async {
    await pumpApp(tester, const Size(2400, 900));
    await _playOkComputer(tester);

    Finder inBar(Finder finder) =>
        find.descendant(of: find.byType(NowPlayingBar), matching: finder);
    final title = tester.getRect(inBar(find.text('Paranoid Android')));
    final byline = tester.getRect(inBar(find.byType(LinkedText)).first);
    final heart = tester.getRect(inBar(find.byType(FavoriteButton)));
    expect(
      heart.left - math.max(title.right, byline.right),
      inInclusiveRange(0, Space.lg),
    );
  });

  testWidgets('in the bar, the cover is as far from the left as the foot', (
    tester,
  ) async {
    await pumpApp(tester, const Size(2400, 900));
    await _playOkComputer(tester);

    final bar = tester.getRect(find.byType(NowPlayingBar));
    final cover = tester.getRect(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byType(ArtImage),
      ),
    );
    expect(cover.left - bar.left, greaterThan(Space.sm));
    expect(cover.left - bar.left, moreOrLessEquals(bar.bottom - cover.bottom));
  });

  testWidgets('offline, what is not on the device is not queued', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    await _playOkComputer(tester);
    _container(tester).read(onlineProvider.notifier).set(online: false);
    await tester.pumpAndSettle();

    await _fromTrackMenu(tester, 'Airbag', 'Play next');

    expect(
      find.text('Nothing in "Airbag" can be played right now.'),
      findsOneWidget,
    );
    expect(_queued(tester), ['Paranoid Android']);
  });

  group('the full player', () {
    Future<TestApp> withSomethingUpNext(WidgetTester tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final app = await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);
      for (final title in ['Airbag', 'Karma Police', 'Let Down']) {
        await _fromTrackMenu(tester, title, 'Add to queue');
      }
      // The messages that said so are gone in a few seconds.
      tester
          .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
          .clearSnackBars();
      await tester.pumpAndSettle();
      await _openPlayer(tester);
      // What is up next is beside the lyrics once it is asked for.
      await tester.tap(
        find.descendant(
          of: find.byType(FullPlayer),
          matching: find.byTooltip('Up next'),
        ),
      );
      await tester.pumpAndSettle();
      return app;
    }

    Finder inPlayer(Finder what) =>
        find.descendant(of: find.byType(FullPlayer), matching: what);

    testWidgets('shows what is playing and what is up next', (tester) async {
      await withSomethingUpNext(tester);

      expect(find.byType(FullPlayer), findsOneWidget);
      // What is playing, large; and what is up next beside it.
      expect(inPlayer(find.text('Paranoid Android')), findsOneWidget);
      expect(inPlayer(find.text('Up next')), findsOneWidget);
      expect(_playback(tester).current!.track.title, 'Paranoid Android');
      expect(_queued(tester).skip(_playback(tester).index + 1), [
        'Subterranean Homesick Alien',
        'Exit Music (for a Film)',
        'Let Down',
        'Karma Police',
        'Fitter Happier',
        'Electioneering',
        'Climbing Up the Walls',
        'No Surprises',
        'Lucky',
        'The Tourist',
        'Airbag',
        'Karma Police',
        'Let Down',
      ]);
      // In that order on screen.
      final next = tester.getTopLeft(
        inPlayer(find.text('Subterranean Homesick Alien')),
      );
      final after = tester.getTopLeft(
        inPlayer(find.text('Exit Music (for a Film)')),
      );
      expect(after.dy, greaterThan(next.dy));

      await tester.tap(find.byTooltip('Close the player'));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('takes a track out, jumps to one, and clears the rest', (
      tester,
    ) async {
      final app = await withSomethingUpNext(tester);
      final before = _queued(tester).length;

      await tester.tap(
        inPlayer(
          find.descendant(
            of: _row('Subterranean Homesick Alien'),
            matching: find.byTooltip('Remove from the queue'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_queued(tester), hasLength(before - 1));
      expect(_queued(tester), isNot(contains('Subterranean Homesick Alien')));
      expect(app.engine.queue, hasLength(before - 1));

      await tester.tap(inPlayer(find.text('Exit Music (for a Film)')));
      await tester.pumpAndSettle();
      expect(_playback(tester).current!.track.title, 'Exit Music (for a Film)');

      await tester.tap(inPlayer(find.text('Clear')));
      await tester.pumpAndSettle();
      expect(_playback(tester).upNext, isEmpty);
      expect(inPlayer(find.textContaining('Empty. Add songs')), findsOne);
    });

    testWidgets('shuffles what is up next and repeats', (tester) async {
      final app = await withSomethingUpNext(tester);
      final before = _queued(tester);

      await tester.tap(find.byTooltip('Shuffle'));
      await tester.pumpAndSettle();
      expect(_playback(tester).shuffled, isTrue);
      expect(_playback(tester).current!.track.title, 'Paranoid Android');
      expect(
        _queued(tester).take(_playback(tester).index + 1),
        before.take(_playback(tester).index + 1),
      );
      expect(_queued(tester)..sort(), [...before]..sort());
      expect(find.byTooltip('Turn off shuffle'), findsOneWidget);

      await tester.tap(find.byTooltip('Repeat: off'));
      await tester.pumpAndSettle();
      expect(app.engine.repeat, Repeat.all);
      await tester.tap(find.byTooltip('Repeat: all'));
      await tester.pumpAndSettle();
      expect(app.engine.repeat, Repeat.one);
      expect(find.byTooltip('Repeat: one'), findsOneWidget);
    });

    testWidgets('names in it lead to their pages, and it makes way', (
      tester,
    ) async {
      final app = await withSomethingUpNext(tester);

      await tester.tapOnText(
        find.textRange.ofSubstring(
          'Radiohead',
          descendentOf: inPlayer(find.byType(LinkedText)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(FullPlayer), findsNothing);
      expect(app.server.artistPages, [radioheadMusicbrainzId]);
    });

    testWidgets('on a phone, Clear is at the end of the Up next heading, as '
        'far right as the buttons on its rows', (tester) async {
      // Every song of it streams, so that what follows is up next.
      await pumpApp(
        tester,
        phone,
        server: FakeServer()..streamingAvailable = true,
      );
      await _playOkComputer(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      await tester.tap(orPlayerIcon('Up next', find.text('Up next')));
      await tester.pumpAndSettle();
      final clear = find.ancestor(
        of: find.text('Clear'),
        matching: find.byType(OutlinedButton),
      );
      final handle = find.byTooltip('Drag to reorder').first;
      expect(
        tester.getRect(clear).right,
        greaterThanOrEqualTo(tester.getRect(handle).right),
      );
    });

    testWidgets('on a phone, what is up next is a tab away', (tester) async {
      await pumpApp(tester, phone, autoplay: true);
      await _playOkComputer(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Shuffle'), findsOneWidget);

      await tester.tap(orPlayerIcon('Up next', find.text('Up next')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // Nothing is queued after it, and autoplay is on: Autoplay says so,
      // where what was queued ends, and nothing calls it empty.
      expect(find.byType(AutoplayToggle), findsOneWidget);
      expect(find.textContaining('Empty. Add songs'), findsNothing);
    });
  });
}
