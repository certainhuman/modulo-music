// Songs kept ahead of playing: the next few in the queue, and those played
// lately, kept on the device apart from downloads, so that music goes on
// where the server cannot be reached. Within their own limit, and what the
// download limit leaves; on Wi-Fi when downloads wait for it; gone when
// signing out, when every download is removed, or when turned off.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/download_limit.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/old_pages.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/offline/wifi_only.dart';
import 'package:modulo/playback/levels.dart';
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

/// Which songs of [album], by number, are kept on [app]'s device.
Set<int> _kept(TestApp app, String album) => {
  for (final trackId in app.offline.cached.keys)
    if (trackId.startsWith('$album-song-'))
      int.parse(trackId.substring('$album-song-'.length)),
};

Future<void> _play(
  WidgetTester tester,
  String album, {
  int from = 1,
  String? trackId,
}) async {
  final container = _container(tester);
  final detail = await container.read(libraryRepositoryProvider).album(album);
  await container
      .read(playbackProvider.notifier)
      .playAlbum(detail, startTrackId: trackId ?? _song(album, from));
  await tester.pumpAndSettle();
}

/// Ends the run of the app, and lets what it was waiting for give up.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await tester.pump(const Duration(minutes: 2));
}

void main() {
  testWidgets('the next songs, and the one playing, are kept ahead, as '
      'streaming sends them, with their levels and lyrics, and none of them '
      'is a download', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 8);
    server.levelsOf[_song(album, 2)] = levelsBytes(frames: 4);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      keepUpcomingSongs: true,
    );
    await _play(tester, album);

    expect(_kept(app, album), {1, 2, 3, 4, 5, 6});
    // At the quality streaming asks for, Auto's until it has measured.
    final asked = server.requests.where(
      (url) => url.path.endsWith('${_song(album, 2)}/stream'),
    );
    expect(asked.single.queryParameters['max_kbps'], '192');
    // The same audio the server streams.
    expect(
      app.offline.cached[_song(album, 2)],
      FakeServer.audioOf(_song(album, 2)),
    );

    // Nothing says they are downloaded.
    final container = _container(tester);
    expect(container.read(downloadsProvider).saved, isEmpty);
    expect(container.read(downloadsProvider).size, 0);
    expect(app.offline.audio, isEmpty);
    // But they play without the server.
    final onDevice = container.read(audioOnDeviceProvider);
    expect(onDevice.has(_song(album, 2)), isTrue);
    expect(onDevice.has(_song(album, 7)), isFalse);

    // The songs up next play from the device, online too; the one playing
    // carries on as it began.
    expect(app.engine.queue[0].scheme, 'http');
    for (final at in [1, 2, 3, 4, 5]) {
      expect(app.engine.queue[at].scheme, 'file', reason: 'song ${at + 1}');
    }
    expect(app.engine.queue[6].scheme, 'http');

    // Their levels are kept with them, apart from downloads'.
    final rendition = '$album-audio-2';
    expect(
      app.offline.documents,
      contains(LevelsLibrary.cachedDocumentFor(rendition)),
    );

    // Without the server, they play, the bars still move, and the queue
    // waits at the first that is not kept.
    server.unreachable = true;
    await container
        .read(onlineProvider.notifier)
        .unreachable(const ServerUnreachableException('Connection refused'));
    await _controller(tester).next();
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 1);
    expect(_playback(tester).playing, isTrue);
    final key = container.read(currentLevelsKeyProvider);
    expect(key, (track: _song(album, 2), rendition: rendition));
    expect(await container.read(levelsProvider(key!).future), isNotNull);
    for (var song = 3; song <= 7; song++) {
      app.engine.finishTrack();
      await tester.pumpAndSettle();
    }
    expect(_playback(tester).index, 6);
    expect(_playback(tester).waiting, isTrue);
    await _close(tester);
  });

  testWidgets('their lyrics are kept with them, and kept on as pages looked '
      'at long ago go', (tester) async {
    final server = FakeServer()
      ..lyricsOf[nightDriveTrackId] = const {
        'plain': 'An invented line',
        'lines': <Object>[],
        'instrumental': false,
        'source': 'lrclib',
      };
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      keepUpcomingSongs: true,
    );
    await _play(tester, fixturesAlbumId, trackId: nightDriveTrackId);

    expect(app.offline.cached, contains(nightDriveTrackId));
    final lyrics = LibraryRepository.lyricsDocument(nightDriveTrackId);
    expect(app.offline.documents, contains(lyrics));
    await removeOldPages(app.offline, DateTime.now().add(pagesKeptFor * 2));
    expect(app.offline.documents, contains(lyrics));
    await _close(tester);
  });

  testWidgets('one whose file cannot be opened is let go of, and streams '
      'as before, from where it was', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 4);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      keepUpcomingSongs: true,
    );
    await _play(tester, album);
    expect(app.engine.queue[1].scheme, 'file');
    final file = app.engine.queue[1];

    // Opened ahead, it fails about a track not playing: nothing is shown,
    // and it streams when it comes.
    app.engine.reportError('Failed to open ${file.toFilePath()}.');
    await tester.pumpAndSettle();
    expect(_playback(tester).error, isNull);
    expect(app.engine.queue[1].scheme, 'http');
    expect(
      _container(tester).read(songCacheProvider).contains(_song(album, 2)),
      isFalse,
    );
    // And it is not kept again.
    expect(app.offline.cached, isNot(contains(_song(album, 2))));

    // The one playing, failing, plays on streamed from where it was.
    final playing = app.engine.queue[2];
    await _controller(tester).jumpTo(2);
    await tester.pumpAndSettle();
    app.engine.reportPosition(const Duration(seconds: 12));
    await tester.pumpAndSettle();
    app.engine.reportError('Failed to open ${playing.toFilePath()}.');
    await tester.pumpAndSettle();
    expect(_playback(tester).error, isNull);
    expect(_playback(tester).index, 2);
    expect(app.engine.queue[2].scheme, 'http');
    expect(app.engine.current, 2);
    expect(app.engine.openedAt, const Duration(seconds: 12));
    await _close(tester);
  });

  testWidgets('they take up no more than the room left, the songs played '
      'longest ago going first', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 8);
    final song = FakeServer.audioOf('any').length;
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      keepUpcomingSongs: true,
      // What the download limit leaves: room for three songs.
      overrides: [downloadLimitBytesProvider.overrideWithValue(3 * song)],
    );
    await _play(tester, album);

    // What is needed soonest: the next song, the one playing, the one
    // after.
    expect(_kept(app, album), {1, 2, 3});

    app.engine.finishTrack();
    await tester.pumpAndSettle();

    expect(_kept(app, album), {2, 3, 4});
    expect(
      app.offline.cached.values.fold<int>(
        0,
        (all, bytes) => all + bytes.length,
      ),
      lessThanOrEqualTo(3 * song),
    );
    await _close(tester);
  });

  testWidgets('they wait for Wi-Fi when downloads do', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    final wifi = StreamController<bool>.broadcast();
    addTearDown(wifi.close);
    final app = await pumpApp(
      tester,
      phone,
      server: server,
      keepUpcomingSongs: true,
      overrides: [
        wifiOnlyAvailableProvider.overrideWithValue(true),
        onWiFiProvider.overrideWith((ref) async* {
          yield false;
          yield* wifi.stream;
        }),
      ],
    );
    await _play(tester, album);
    expect(_kept(app, album), isEmpty);

    wifi.add(true);
    await tester.pumpAndSettle();
    expect(_kept(app, album), {1, 2, 3});
    await _close(tester);
  });

  testWidgets('they go when signing out', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    server.levelsOf[_song(album, 2)] = levelsBytes(frames: 4);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      keepUpcomingSongs: true,
    );
    await _play(tester, album);
    expect(_kept(app, album), isNotEmpty);

    await _container(tester).read(sessionProvider.notifier).signOut();
    await tester.pumpAndSettle();

    expect(app.offline.cached, isEmpty);
    expect(app.offline.documents, isNot(contains(SongCache.document)));
    expect(
      app.offline.documents.keys.where(
        (name) => name.startsWith(LevelsLibrary.cachedDocumentFor('')),
      ),
      isEmpty,
    );
    await _close(tester);
  });

  testWidgets('they go with "Remove all" downloads', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      keepUpcomingSongs: true,
    );
    await _play(tester, album);
    expect(_kept(app, album), isNotEmpty);

    await _container(tester).read(downloadsProvider.notifier).removeAll();
    await tester.pumpAndSettle();

    expect(app.offline.cached, isEmpty);
    expect(_container(tester).read(songCacheProvider).songs, isEmpty);
    await _close(tester);
  });

  testWidgets('one setting, beside the downloads, sets how much room they '
      'have, or turns them off', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      keepUpcomingSongs: true,
    );
    await _play(tester, album);
    expect(_kept(app, album), {1, 2, 3});

    await openSettings(tester, section: 'This device');
    final tile = find.text('Keep upcoming songs');
    await scrollTo(tester, tile);
    expect(tile, findsOneWidget);
    expect(find.textContaining('5.9 KB now.'), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '1 GB'))
          .selected,
      isTrue,
    );

    await tester.tap(find.widgetWithText(ChoiceChip, 'Off').last);
    await tester.pumpAndSettle();

    expect(app.offline.cached, isEmpty);
    expect(app.preferences.getInt(SongCacheLimit.preference), 0);
    expect(
      find.text('Off: only downloads play without signal.'),
      findsOneWidget,
    );
    await _close(tester);
  });

  test(
    'none are kept where nothing can be downloaded, as in a web browser',
    () {
      final container = ProviderContainer(
        overrides: [downloadsAvailableProvider.overrideWithValue(false)],
      );
      addTearDown(container.dispose);

      expect(container.read(songCacheLimitProvider), 0);
    },
  );
}
