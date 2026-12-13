// Playback that carries on when the server cannot be reached: a song from
// the server that fails or is cut off is no failure of its own; what is on
// the device plays on, and with nothing there playback waits where it
// stopped, saying so, and goes on from there once the server is back. The
// queue keeps every song, grayed and passed over while it needs the server,
// and the queue kept between runs is never cut short.

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/app.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/kept_queue.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/track_row.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PlaybackState _playback(WidgetTester tester) =>
    _container(tester).read(playbackProvider);

PlaybackController _controller(WidgetTester tester) =>
    _container(tester).read(playbackProvider.notifier);

bool _online(WidgetTester tester) => _container(tester).read(onlineProvider);

/// The ID of song [n], from 1, of the album [album], as
/// [FakeServer.addLongAlbum] makes them: "Song 001" and on, three minutes
/// long.
String _song(String album, int n) => '$album-song-$n';

/// Has songs [songs], by number, of [album] downloaded to [app]'s device,
/// as downloading them would have left them.
Future<void> _downloaded(TestApp app, String album, List<int> songs) async {
  for (final n in songs) {
    await app.offline.saveAudio(
      _song(album, n),
      Stream.value(const [1, 2, 3]),
      extension: 'flac',
    );
  }
  await app.offline.writeDocument('downloads', {
    'albums': {
      album: [for (final n in songs) _song(album, n)],
    },
  });
}

/// Plays [album] from song [from].
Future<void> _play(WidgetTester tester, String album, {int from = 1}) async {
  final container = _container(tester);
  final detail = await container.read(libraryRepositoryProvider).album(album);
  await container
      .read(playbackProvider.notifier)
      .playAlbum(detail, startTrackId: _song(album, from));
  await tester.pumpAndSettle();
}

/// The server goes, and the app hears of it as it does from the player's
/// proxy when the server cannot be reached for a song.
Future<void> _serverGoes(WidgetTester tester, TestApp app) async {
  app.server.unreachable = true;
  await _container(tester)
      .read(onlineProvider.notifier)
      .unreachable(const ServerUnreachableException('Connection refused'));
  await tester.pumpAndSettle();
}

/// The server comes back, and the app finds it there.
Future<void> _serverComesBack(WidgetTester tester, TestApp app) async {
  app.server.unreachable = false;
  // However long it has been, the app looks again within a minute.
  await tester.pump(const Duration(seconds: 61));
  await tester.pumpAndSettle();
  expect(_online(tester), isTrue);
}

/// Ends the run of the app, and lets what it was waiting for give up.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await tester.pump(const Duration(minutes: 2));
}

/// The row of the song called [title] in the queue's list.
TrackRow _queued(WidgetTester tester, String title) => tester.widget<TrackRow>(
  find.descendant(
    of: find.byType(QueueView),
    matching: find.byWidgetPredicate(
      (widget) => widget is TrackRow && widget.title == title,
    ),
  ),
);

void main() {
  testWidgets('a kept queue comes back whole without the server, grayed '
      'where it needs it, and is kept as it was (E)', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 5);
    final first = await pumpApp(
      tester,
      desktop,
      server: server,
      prepare: (app) => _downloaded(app, album, [2, 4]),
    );
    await _play(tester, album);
    first.engine.reportPosition(const Duration(seconds: 42));
    await _controller(tester).pause();
    await tester.pump(KeptQueue.settle);
    await tester.pumpAndSettle();
    // As it was kept, through JSON as a file has it.
    final kept = jsonDecode(
      jsonEncode(first.offline.documents[KeptQueue.document]),
    ) as Json;
    expect((kept['state'] as Json)['queue'], hasLength(5));
    await _close(tester);

    final offline = FakeServer()..unreachable = true;
    offline.addLongAlbum(title: 'Tapes', count: 5);
    final again = await pumpApp(
      tester,
      desktop,
      server: offline,
      prepare: (app) async {
        await _downloaded(app, album, [2, 4]);
        await app.offline.writeDocument(KeptQueue.document, kept);
      },
    );
    await tester.pump(KeptQueue.settle);
    await tester.pumpAndSettle();

    final playback = _playback(tester);
    expect(playback.queue, hasLength(5));
    expect(playback.index, 0);
    expect(playback.playing, isFalse);
    expect(again.engine.queue, hasLength(5));
    // Where it was, waiting for the server rather than failing.
    expect(playback.error, isNull);
    expect(playback.waiting, isTrue);
    expect(find.text(PlaybackState.waitingNotice), findsWidgets);
    expect(find.textContaining('Could not play'), findsNothing);
    // Nothing shorter was kept in its place.
    expect(again.offline.documents[KeptQueue.document], kept);

    // Those that need the server are grayed in the queue, as on an album's
    // page offline; those on the device are not.
    _container(tester).read(rightPanelsProvider.notifier).show(RightPanel.queue);
    await tester.pumpAndSettle();
    // Not what plays, which heads the list as a card.
    for (final (title, here) in [
      ('Song 002', true),
      ('Song 003', false),
      ('Song 004', true),
      ('Song 005', false),
    ]) {
      final row = _queued(tester, title);
      expect(row.enabled, here, reason: title);
      expect(
        row.availability,
        here ? isNull : Availability.notDownloaded,
        reason: title,
      );
    }

    // Played, it goes on with the first song after it on the device.
    await _controller(tester).resume();
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 1);
    expect(_playback(tester).playing, isTrue);
    expect(_playback(tester).waiting, isFalse);
    expect(find.text(PlaybackState.waitingNotice), findsNothing);

    // Next and previous pass over what needs the server.
    await _controller(tester).next();
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 3);
    expect(again.engine.calls, contains('jump 3'));
    await _controller(tester).previous();
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 1);
    // From the last on the device there is nowhere to go.
    await _controller(tester).next();
    await tester.pumpAndSettle();
    await _controller(tester).next();
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 3);

    // Nothing was ever taken out.
    expect(_playback(tester).queue, hasLength(5));
    await _close(tester);
  });

  testWidgets('a song from the server that fails once it is gone waits '
      'where it stopped, and plays on from there once it is back (F)', (
    tester,
  ) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    final app = await pumpApp(tester, desktop, server: server);
    await _play(tester, album);
    app.engine
      ..reportDuration(const Duration(minutes: 3))
      ..reportPosition(const Duration(seconds: 61));
    await tester.pumpAndSettle();

    server.unreachable = true;
    app.engine.reportError('Failed to open ${app.engine.queue.first}.');
    await tester.pumpAndSettle();

    // The app is offline at once, as for any request.
    expect(_online(tester), isFalse);
    var playback = _playback(tester);
    expect(playback.error, isNull);
    expect(playback.waiting, isTrue);
    expect(playback.index, 0);
    expect(playback.playing, isFalse);
    expect(find.text(PlaybackState.waitingNotice), findsWidgets);
    expect(find.textContaining('Could not play'), findsNothing);
    expect(
      _container(tester).read(playbackPositionProvider).value,
      const Duration(seconds: 61),
    );

    // Still so, minutes later.
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(_playback(tester).waiting, isTrue);
    expect(find.textContaining('Could not play'), findsNothing);

    await _serverComesBack(tester, app);
    playback = _playback(tester);
    expect(playback.waiting, isFalse);
    expect(playback.error, isNull);
    expect(playback.index, 0);
    expect(playback.playing, isTrue);
    expect(app.engine.current, 0);
    expect(app.engine.openedAt, const Duration(seconds: 61));
    expect(find.text(PlaybackState.waitingNotice), findsNothing);
    expect(find.textContaining('Could not play'), findsNothing);
    await _close(tester);
  });

  testWidgets('a song from the server plays out what the engine has of it, '
      'then the next song on the device plays', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 4);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      prepare: (app) => _downloaded(app, album, [3]),
    );
    await _play(tester, album);
    app.engine.reportPosition(const Duration(seconds: 30));

    await _serverGoes(tester, app);
    // What the engine has of it plays on.
    expect(_playback(tester).index, 0);
    expect(_playback(tester).playing, isTrue);
    expect(_playback(tester).waiting, isFalse);

    app.engine.reportError('Failed to open ${app.engine.queue.first}.');
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 2);
    expect(_playback(tester).playing, isTrue);
    expect(_playback(tester).error, isNull);
    expect(app.engine.calls, contains('jump 2'));

    // At its end, nothing after it is on the device: it waits there.
    app.engine.finishTrack();
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 3);
    expect(_playback(tester).waiting, isTrue);
    expect(find.text(PlaybackState.waitingNotice), findsWidgets);

    await _serverComesBack(tester, app);
    expect(_playback(tester).waiting, isFalse);
    expect(app.engine.current, 3);
    expect(app.engine.openedAt, Duration.zero);
    expect(_playback(tester).playing, isTrue);
    await _close(tester);
  });

  testWidgets('a song from the server that has played all the engine had of '
      'it, and waits for more without the server, waits for the server', (
    tester,
  ) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      prepare: (app) => _downloaded(app, album, [3]),
    );
    await _play(tester, album);
    app.engine
      ..reportDuration(const Duration(minutes: 3))
      ..reportPosition(const Duration(seconds: 75));
    await tester.pumpAndSettle();

    // libmpv asks for more again and again, for minutes, rather than end
    // the song; and a moment's wait is no reason to go on.
    app.engine.reportBuffering(true);
    await _serverGoes(tester, app);
    await tester.pump(const Duration(seconds: 1));
    app.engine.reportBuffering(false);
    await tester.pump(const Duration(seconds: 5));
    expect(_playback(tester).index, 0);

    app.engine.reportBuffering(true);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    // Song 2 needs the server too: song 3, on the device, plays.
    expect(_playback(tester).index, 2);
    expect(app.engine.calls, contains('jump 2'));
    expect(_playback(tester).error, isNull);
    await _close(tester);
  });

  testWidgets('a song cut off with the server waits where it was cut, not '
      'at the start of the next', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    final app = await pumpApp(tester, desktop, server: server);
    await _play(tester, album);
    app.engine
      ..reportDuration(const Duration(minutes: 3))
      ..reportPosition(const Duration(seconds: 90));
    await tester.pumpAndSettle();

    await _serverGoes(tester, app);
    // The engine ran out of what it had, and took that for its end.
    app.engine.finishTrack();
    await tester.pumpAndSettle();

    expect(_playback(tester).index, 0);
    expect(_playback(tester).waiting, isTrue);
    expect(
      _container(tester).read(playbackPositionProvider).value,
      const Duration(seconds: 90),
    );

    await _serverComesBack(tester, app);
    expect(_playback(tester).index, 0);
    expect(app.engine.current, 0);
    expect(app.engine.openedAt, const Duration(seconds: 90));
    await _close(tester);
  });

  testWidgets('a song cut off by the server going for a while plays on from '
      'where it was cut once the server is back, rather than be skipped', (
    tester,
  ) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    final app = await pumpApp(tester, desktop, server: server);
    await _play(tester, album);
    app.engine
      ..reportDuration(const Duration(minutes: 3))
      ..reportPosition(const Duration(seconds: 90));
    await tester.pumpAndSettle();

    // Gone for longer than the player waits, but back before what it had
    // of the song ran out.
    await _serverGoes(tester, app);
    await _serverComesBack(tester, app);
    app.engine.finishTrack();
    await tester.pumpAndSettle();

    expect(_playback(tester).index, 0);
    expect(_playback(tester).waiting, isFalse);
    expect(app.engine.current, 0);
    expect(app.engine.openedAt, const Duration(seconds: 90));
    await _close(tester);
  });

  testWidgets('a list started without the server keeps every song and '
      'starts at the first on the device at or after the one chosen', (
    tester,
  ) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 5);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      prepare: (app) => _downloaded(app, album, [3, 5]),
    );
    final detail = await _container(tester)
        .read(libraryRepositoryProvider)
        .album(album);
    await _serverGoes(tester, app);

    await _controller(tester).playAlbum(detail, startTrackId: _song(album, 2));
    await tester.pumpAndSettle();
    expect(_playback(tester).queue, hasLength(5));
    expect(app.engine.queue, hasLength(5));
    expect(_playback(tester).index, 2);
    expect(app.engine.current, 2);

    await _controller(tester).playAlbum(detail, startTrackId: _song(album, 4));
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 4);

    // A song that needs the server cannot be chosen from the queue.
    await _controller(tester).jumpTo(0);
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 4);
    await _close(tester);
  });

  testWidgets('a song the server refuses says why, as before', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 2);
    server.unstreamable[_song(album, 1)] = 'No source has this song';
    final app = await pumpApp(tester, desktop, server: server);
    await _play(tester, album);

    app.engine.reportError('Failed to open ${app.engine.queue.first}.');
    await tester.pumpAndSettle();

    expect(_online(tester), isTrue);
    expect(_playback(tester).waiting, isFalse);
    expect(find.text('Could not play: No source has this song.'), findsWidgets);

    // Played again, it is tried afresh.
    await _controller(tester).resume();
    await tester.pumpAndSettle();
    expect(_playback(tester).error, isNull);
    expect(find.textContaining('Could not play'), findsNothing);

    // Failing again, it says so again, until the next plays.
    app.engine.reportError('Failed to open ${app.engine.queue.first}.');
    await tester.pumpAndSettle();
    expect(_playback(tester).error, 'No source has this song.');
    app.engine.finishTrack();
    await tester.pumpAndSettle();
    app.engine.reportPosition(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(_playback(tester).error, isNull);
    await _close(tester);
  });

  testWidgets('autoplay that could not ask for more without the server asks '
      'once it is back, and plays on from where the queue ran out', (
    tester,
  ) async {
    // Autoplay asks for its songs as soon as something plays, and does not
    // have them: the server fails it, and then goes.
    final server = FakeServer()..radioBroken = true;
    final album = server.addLongAlbum(title: 'Tapes', count: 2);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      autoplay: true,
      prepare: (app) => _downloaded(app, album, [1, 2]),
    );
    await _play(tester, album, from: 2);
    await _serverGoes(tester, app);
    final asked = server.radioRequests.length;

    // Near the end of the last song, and then at its end.
    app.engine
      ..reportDuration(const Duration(minutes: 3))
      ..reportPosition(const Duration(minutes: 2, seconds: 30))
      ..reportPosition(const Duration(minutes: 2, seconds: 59));
    await tester.pumpAndSettle();
    await app.engine.pause();
    await tester.pumpAndSettle();
    expect(_playback(tester).queue, hasLength(2));
    expect(server.radioRequests, hasLength(asked));

    server.radioBroken = false;
    await _serverComesBack(tester, app);
    expect(server.radioRequests, hasLength(asked + 1));
    expect(_playback(tester).radio?.autoplay, isTrue);
    expect(_playback(tester).queue.length, greaterThan(2));
    expect(app.engine.calls, contains('jump 2'));
    expect(_playback(tester).index, 2);
    await _close(tester);
  });

  testWidgets('a radio station that could not refill without the server '
      'refills once it is back', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 2);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      prepare: (app) => _downloaded(app, album, [1, 2]),
    );
    final detail = await _container(tester)
        .read(libraryRepositoryProvider)
        .album(album);
    final items = PlaybackController.albumItems(detail);
    await _controller(tester).playList(
      items,
      startAt: 0,
      radio: const RadioStation(seed: RecentSeed(['seed']), title: 'Tapes'),
    );
    await tester.pumpAndSettle();
    await _serverGoes(tester, app);
    final asked = server.radioRequests.length;

    app.engine.finishTrack();
    await tester.pumpAndSettle();
    expect(server.radioRequests, hasLength(asked));

    await _serverComesBack(tester, app);
    expect(server.radioRequests, hasLength(asked + 1));
    expect(_playback(tester).queue.length, greaterThan(2));
    await _close(tester);
  });
}
