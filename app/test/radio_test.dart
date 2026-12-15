// "Start radio" from a song, an album, an artist and a playlist; what the
// player and the queue say while it plays; and the setting that keeps music
// going once the queue is done.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/queue_view.dart';
import 'package:modulo/widgets/track_row.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/menus.dart';

/// What plays, even with the full player over the shell.
PlaybackState _playback(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
).read(playbackProvider);

/// The menu button of the row showing [title].
Finder _rowMenu(String title) => find
    .descendant(
      of: find.ancestor(of: find.text(title), matching: find.byType(TrackRow)),
      matching: find.byTooltip('More'),
    )
    .first;

Future<void> _openOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String entry) async {
  await tester.tap(find.text(entry).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a song\'s menu starts radio from it', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openOkComputer(tester);

    await tester.tap(_rowMenu('Paranoid Android'));
    await tester.pumpAndSettle();
    await _choose(tester, 'Start radio');

    expect(app.server.radioRequests.single['seed'], {
      'kind': 'track',
      'id': paranoidAndroidTrackId,
    });
    final playback = _playback(tester);
    expect(playback.radio?.title, 'Paranoid Android');
    expect(playback.current?.track.title, 'Paranoid Android');
    expect(playback.upNext.map((item) => item.track.title), ['Night Drive']);
  });

  testWidgets('an album\'s menu starts radio from it', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openOkComputer(tester);

    await tester.tap(find.byTooltip('Album options'));
    await tester.pumpAndSettle();
    await _choose(tester, 'Start radio');

    expect(app.server.radioRequests.single['seed'], {
      'kind': 'album',
      'id': okComputerAlbumId,
    });
    expect(_playback(tester).radio?.title, 'OK Computer');
  });

  testWidgets('a playlist\'s menu starts radio from it', (tester) async {
    final server = FakeServer();
    final playlist = server.addPlaylist('Late', [nightDriveTrackId]).id;
    final app = await pumpApp(tester, desktop, server: server);
    await tapChip(tester, 'Playlists');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Late'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Playlist options'));
    await tester.pumpAndSettle();
    await _choose(tester, 'Start radio');

    expect(app.server.radioRequests.single['seed'], {
      'kind': 'playlist',
      'id': playlist,
    });
  });

  testWidgets('offline, there is no radio to start', (tester) async {
    await pumpApp(tester, desktop);
    await _openOkComputer(tester);
    ProviderScope.containerOf(tester.element(find.byType(AdaptiveShell)))
        .read(onlineProvider.notifier)
        .set(online: false);
    await tester.pumpAndSettle();

    await tester.tap(_rowMenu('Paranoid Android'));
    await tester.pumpAndSettle();
    expect(menuEntryEnabled(tester, 'Start radio'), isFalse);
  });

  testWidgets('radio that finds nothing says so', (tester) async {
    final server = FakeServer()..radioBroken = true;
    await pumpApp(tester, desktop, server: server);
    await _openOkComputer(tester);
    await tester.tap(find.byTooltip('Album options'));
    await tester.pumpAndSettle();
    await _choose(tester, 'Start radio');

    expect(find.textContaining('ListenBrainz'), findsOneWidget);
    expect(_playback(tester).radio, isNull);
  });

  testWidgets('what is up next in the player says it plays radio, and can '
      'stop it', (tester) async {
    await pumpApp(tester, desktop);
    await _openOkComputer(tester);
    await tester.tap(_rowMenu('Paranoid Android'));
    await tester.pumpAndSettle();
    await _choose(tester, 'Start radio');

    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byTooltip('Open the player'),
      ),
    );
    await tester.pumpAndSettle();
    final player = find.byType(FullPlayer);
    await tester.tap(
      find.descendant(of: player, matching: find.byTooltip('Up next')),
    );
    await tester.pumpAndSettle();
    // Beside the heading, said as radio, and what it is built around said
    // when it is pointed at.
    final toggle = find.descendant(
      of: player,
      matching: find.byType(AutoplayToggle),
    );
    expect(
      find.descendant(of: toggle, matching: find.text('Radio')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: toggle,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Tooltip &&
              widget.message == 'Radio based on Paranoid Android. Stop it',
        ),
      ),
      findsOneWidget,
    );

    // Pointing at the player's new menu keeps the accessibility tree whole.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(
      tester.getCenter(
        find.descendant(of: player, matching: find.byTooltip('More')),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await mouse.moveTo(const Offset(5, 400));
    await tester.pumpAndSettle();

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(_playback(tester).radio, isNull);
    // Its songs went with it, and what is beside the heading is autoplay.
    expect(_playback(tester).upNext.where((item) => item.fromRadio), isEmpty);
    expect(
      find.descendant(of: toggle, matching: find.text('Autoplay')),
      findsOneWidget,
    );
  });

  group('the line where what was queued ends', () {
    /// Plays OK Computer from No Surprises in a window, with Up next open
    /// beside the page: Lucky and The Tourist next, and autoplay after them.
    Future<ProviderContainer> playToward(WidgetTester tester) async {
      await pumpApp(
        tester,
        const Size(1280, 1000),
        server: FakeServer()..streamingAvailable = true,
        autoplay: true,
      );
      await _openOkComputer(tester);
      await scrollTo(tester, find.text('No Surprises'));
      await tester.tap(find.text('No Surprises'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Up next').first);
      await tester.pumpAndSettle();
      return ProviderScope.containerOf(
        tester.element(find.byType(AdaptiveShell)),
      );
    }

    Finder row(String title) => find.ancestor(
      of: find.descendant(
        of: find.byType(QueueView),
        matching: find.text(title),
      ),
      matching: find.byType(TrackRow),
    );

    testWidgets('it follows the last song, and once autoplay adds songs it '
        'is between those queued and those it added', (tester) async {
      final container = await playToward(tester);
      final line = find.byType(AutoplayToggle);
      expect(
        tester.getRect(line).top,
        greaterThan(tester.getRect(row('The Tourist')).bottom),
      );

      // On to the last, and two more queued by hand: they go before what
      // autoplay added, and the line with them.
      final controller = container.read(playbackProvider.notifier);
      controller.next();
      await tester.pumpAndSettle();
      controller.next();
      await tester.pumpAndSettle();
      expect(_playback(tester).radio?.autoplay, isTrue);
      final played = _playback(tester).queue;
      await controller.enqueue([
        for (final at in const [2, 4])
          QueueItem(
            track: played[at].track,
            albumTitle: played[at].albumTitle,
            albumId: played[at].albumId,
          ),
      ], next: false);
      await tester.pumpAndSettle();
      final next = _playback(tester).upNext;
      expect(next.take(2).map((item) => item.track.title), [
        'Subterranean Homesick Alien',
        'Let Down',
      ]);
      final first = next.firstWhere((item) => item.fromRadio).track.title;
      expect(
        tester.getRect(line).top,
        greaterThan(tester.getRect(row('Let Down')).bottom),
      );
      expect(
        tester.getRect(line).bottom,
        lessThanOrEqualTo(tester.getRect(row(first)).top),
      );
      // It is not one of the songs.
      expect(find.byTooltip('Drag to reorder'), findsNWidgets(next.length));
    });

    /// Drags [handle] down until the row of [past] has moved up out of its
    /// way, and lets go there.
    Future<void> dragPast(
      WidgetTester tester,
      Finder handle,
      String past,
    ) async {
      final was = tester.getRect(row(past)).top;
      final drag = await tester.startGesture(tester.getCenter(handle));
      for (var step = 0; step < 60; step++) {
        await drag.moveBy(const Offset(0, 8));
        await tester.pump(const Duration(milliseconds: 50));
        if (tester.getRect(row(past)).top < was - 20) break;
      }
      await tester.pumpAndSettle();
      await drag.up();
      await tester.pumpAndSettle();
    }

    testWidgets('a song dragged past it goes where it was let go, and it '
        'stays where what was added begins', (tester) async {
      final container = await playToward(tester);
      final controller = container.read(playbackProvider.notifier);
      controller.next();
      await tester.pumpAndSettle();
      controller.next();
      await tester.pumpAndSettle();
      final played = _playback(tester).queue;
      await controller.enqueue([
        QueueItem(
          track: played[2].track,
          albumTitle: played[2].albumTitle,
          albumId: played[2].albumId,
        ),
      ], next: false);
      await tester.pumpAndSettle();
      final added = [
        for (final item in _playback(tester).upNext)
          if (item.fromRadio) item.track.title,
      ];
      expect(added.length, greaterThanOrEqualTo(2));

      // The song queued by hand, dragged down past the first of autoplay's.
      final handle = find.descendant(
        of: row('Subterranean Homesick Alien'),
        matching: find.byTooltip('Drag to reorder'),
      );
      await dragPast(tester, handle, added.first);
      await tester.pumpAndSettle();
      expect(_playback(tester).upNext.take(2).map((item) => item.track.title), [
        added.first,
        'Subterranean Homesick Alien',
      ]);
      // Now over the first of autoplay's songs, which is first.
      expect(
        tester.getRect(find.byType(AutoplayToggle)).bottom,
        lessThanOrEqualTo(tester.getRect(row(added.first)).top),
      );

      // And the first of autoplay's dragged down a place: the line stays
      // over whatever of autoplay's is first.
      final second = find.descendant(
        of: row(added.first),
        matching: find.byTooltip('Drag to reorder'),
      );
      await dragPast(tester, second, 'Subterranean Homesick Alien');
      await tester.pumpAndSettle();
      expect(_playback(tester).upNext.take(2).map((item) => item.track.title), [
        'Subterranean Homesick Alien',
        added.first,
      ]);
      expect(
        tester.getRect(find.byType(AutoplayToggle)).top,
        greaterThan(tester.getRect(row('Subterranean Homesick Alien')).bottom),
      );
    });
  });

  testWidgets('Clear in Up next turns autoplay off with what is next, and '
      'Autoplay beside it turns it on again', (tester) async {
    final semantics = tester.ensureSemantics();
    final app = await pumpApp(
      tester,
      desktop,
      server: FakeServer()..streamingAvailable = true,
      autoplay: true,
    );
    await _openOkComputer(tester);
    await scrollTo(tester, find.text('Lucky'));
    await tester.tap(find.text('Lucky'));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AdaptiveShell)),
    );
    // On to the last: as it starts, autoplay follows.
    container.read(playbackProvider.notifier).next();
    await tester.pumpAndSettle();
    expect(_playback(tester).radio?.autoplay, isTrue);
    await tester.tap(find.byTooltip('Up next').first);
    await tester.pumpAndSettle();
    final toggle = find.byType(AutoplayToggle);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Autoplay')),
      isSemantics(label: 'Autoplay', isButton: true, isToggled: true),
    );

    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(_playback(tester).upNext, isEmpty);
    expect(_playback(tester).radio, isNull);
    expect(container.read(autoplayProvider), isFalse);
    expect(app.preferences.getBool('autoplay'), isFalse);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Autoplay')),
      isSemantics(label: 'Autoplay', isButton: true, isToggled: false),
    );
    expect(find.textContaining('Empty. Add songs'), findsOneWidget);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(container.read(autoplayProvider), isTrue);
    expect(_playback(tester).radio?.autoplay, isTrue);
    expect(_playback(tester).upNext, isNotEmpty);
    semantics.dispose();
  });

  testWidgets('autoplay is a setting, on until turned off', (tester) async {
    final app = await pumpApp(tester, desktop, autoplay: true);
    await openSettings(tester);
    final setting = find.widgetWithText(SwitchListTile, 'Autoplay');
    await scrollTo(tester, setting);
    expect(tester.widget<SwitchListTile>(setting).value, isTrue);

    await tester.tap(setting);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(setting).value, isFalse);
    expect(app.preferences.getBool('autoplay'), isFalse);
    expect(
      ProviderScope.containerOf(tester.element(find.byType(AdaptiveShell)))
          .read(autoplayProvider),
      isFalse,
    );
  });
}
