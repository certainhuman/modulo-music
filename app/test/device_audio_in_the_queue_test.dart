// A song in the queue plays from where its audio is now, not from where it
// was when it was queued: downloaded, or kept as it played, after that, it
// plays from the device, and without the server too; its download removed,
// it streams again.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_api.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PlaybackState _playback(WidgetTester tester) =>
    _container(tester).read(playbackProvider);

PlaybackController _controller(WidgetTester tester) =>
    _container(tester).read(playbackProvider.notifier);

/// Song [n], from 1, of [album], as [FakeServer.addLongAlbum] makes it.
String _song(String album, int n) => '$album-song-$n';

Future<void> _play(WidgetTester tester, String album) async {
  final container = _container(tester);
  final detail = await container.read(libraryRepositoryProvider).album(album);
  await container
      .read(playbackProvider.notifier)
      .playAlbum(detail, startTrackId: _song(album, 1));
  await tester.pumpAndSettle();
}

Future<void> _download(WidgetTester tester, String album) async {
  final container = _container(tester);
  final detail = await container.read(libraryRepositoryProvider).album(album);
  await container.read(downloadsProvider.notifier).keepAlbum(detail);
  await tester.pumpAndSettle();
}

Future<void> _serverGone(WidgetTester tester, FakeServer server) async {
  server.unreachable = true;
  await _container(tester)
      .read(onlineProvider.notifier)
      .unreachable(const ServerUnreachableException('Connection refused'));
  await tester.pumpAndSettle();
}

/// Where the engine plays from now.
Uri _playingFrom(TestApp app) => app.engine.queue[app.engine.current];

/// Ends the run of the app, and lets what it was waiting for give up.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await tester.pump(const Duration(minutes: 2));
}

void main() {
  testWidgets('a song downloaded after it was queued plays from the device '
      'when chosen without the server', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 4);
    final app = await pumpApp(tester, desktop, server: server);
    await _play(tester, album);
    expect(app.engine.queue.every((url) => url.isScheme('http')), isTrue);

    await _download(tester, album);
    final onDevice = _container(tester).read(audioOnDeviceProvider);
    expect(onDevice.has(_song(album, 3)), isTrue);

    await _serverGone(tester, server);
    await _controller(tester).jumpTo(2);
    await tester.pumpAndSettle();

    expect(_playback(tester).index, 2);
    expect(_playback(tester).playing, isTrue);
    expect(app.engine.current, 2);
    expect(_playingFrom(app), onDevice.locationOf(_song(album, 3)));
    expect(_playback(tester).error, isNull);
    await _close(tester);
  });

  testWidgets('a song kept as it played plays from the device when chosen '
      'again without the server', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      keepUpcomingSongs: true,
    );
    await _play(tester, album);
    // Kept as it plays, while it plays from the server.
    final kept = _container(tester).read(songCacheProvider);
    expect(kept.contains(_song(album, 1)), isTrue);
    expect(app.engine.queue[0].isScheme('http'), isTrue);

    app.engine.finishTrack();
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 1);

    await _serverGone(tester, server);
    await _controller(tester).previous();
    await tester.pumpAndSettle();

    expect(_playback(tester).index, 0);
    expect(_playback(tester).playing, isTrue);
    expect(_playingFrom(app), kept.locationOf(_song(album, 1)));
    expect(_playback(tester).error, isNull);
    await _close(tester);
  });

  testWidgets('a song kept to play next, chosen in another list without the '
      'server, plays, and the engine has that list as the queue has it', (
    tester,
  ) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 8);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      keepUpcomingSongs: true,
    );
    await _play(tester, album);
    final kept = _container(tester).read(songCacheProvider);
    for (final n in [2, 3, 4]) {
      expect(kept.contains(_song(album, n)), isTrue, reason: 'song $n');
    }
    await _serverGone(tester, server);

    // As a list of songs from here and there has them: the songs anew,
    // some of them kept, and the one chosen among them.
    final detail = await _container(tester)
        .read(libraryRepositoryProvider)
        .album(album);
    final list = [
      for (final entry in detail.tracks.reversed)
        QueueItem(track: entry.track, albumTitle: 'Tapes'),
    ];
    final chosen = list.indexWhere((item) => item.track.id == _song(album, 4));
    await _controller(tester).playList(list, startAt: chosen);
    await tester.pumpAndSettle();

    final playback = _playback(tester);
    expect(playback.index, chosen);
    expect(playback.playing, isTrue);
    expect(app.engine.queue, hasLength(list.length));
    expect(app.engine.current, chosen);
    expect(_playingFrom(app), kept.locationOf(_song(album, 4)));
    // What follows on the device plays next, from the device.
    for (var at = chosen + 1; at < list.length; at++) {
      expect(
        app.engine.queue[at],
        _container(tester)
                .read(audioOnDeviceProvider)
                .locationOf(list[at].track.id) ??
            isA<Uri>(),
        reason: 'place $at',
      );
    }
    expect(playback.error, isNull);
    await _close(tester);
  });

  testWidgets('songs downloaded while the queue plays take the place of what '
      'is up next, and what plays carries on', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 4);
    final app = await pumpApp(tester, desktop, server: server);
    await _play(tester, album);
    app.engine.calls.clear();

    await _download(tester, album);

    final onDevice = _container(tester).read(audioOnDeviceProvider);
    expect(app.engine.current, 0);
    expect(app.engine.queue[0].isScheme('http'), isTrue);
    for (final at in [1, 2, 3]) {
      expect(
        app.engine.queue[at],
        onDevice.locationOf(_song(album, at + 1)),
        reason: 'song ${at + 1}',
      );
    }
    // Swapped one by one, rather than opened again.
    expect(app.engine.calls, isNot(contains('open')));
    expect(_playback(tester).index, 0);
    expect(_playback(tester).playing, isTrue);
    await _close(tester);
  });

  testWidgets('a download removed while it is queued streams again, up next '
      'and chosen again', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    final app = await pumpApp(tester, desktop, server: server);
    await _download(tester, album);
    await _play(tester, album);
    expect(app.engine.queue.every((url) => url.isScheme('file')), isTrue);
    app.engine.finishTrack();
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 1);

    await _container(tester)
        .read(downloadsProvider.notifier)
        .removeAlbum(album);
    await tester.pumpAndSettle();

    // What is up next is no longer on the device.
    expect(app.engine.queue[2].isScheme('http'), isTrue);
    // Nor what played before, chosen again.
    await _controller(tester).previous();
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 0);
    expect(_playingFrom(app).isScheme('http'), isTrue);
    expect(_playback(tester).error, isNull);
    await _close(tester);
  });
}
