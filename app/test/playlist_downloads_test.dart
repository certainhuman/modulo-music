// Playlists downloaded to the device, following the playlist as it changes,
// and albums kept as their audio arrives. Providers wired to the fake
// server and an in-memory store, without the screens.

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

/// The covers kept with downloads, by the albums they are of.
const _fixturesCover = 'album-$fixturesAlbumId-500';
const _okComputerCover = 'album-$okComputerAlbumId-500';

void main() {
  late FakeServer server;
  late MemoryOfflineStore store;
  late ProviderContainer container;

  setUp(() async {
    server = FakeServer();
    for (final album in [fixturesAlbumId, okComputerAlbumId]) {
      server.pictures['album:$album'] = Uint8List.fromList([1, 2, 3]);
    }
    store = MemoryOfflineStore();
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        serverUrlProvider.overrideWithBuild((ref, notifier) => _server),
        httpClientProvider.overrideWithValue(server.client),
        offlineStoreProvider.overrideWithValue(store),
        tokenStoreProvider.overrideWithValue(
          MemoryTokenStore({_server: FakeServer.adminToken}),
        ),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 11, 25)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(sessionProvider, (_, _) {});
    await container.read(sessionProvider.future);
    container.listen(downloadsProvider, (_, _) {});
  });

  /// Lets queued work, such as a download, run to completion.
  Future<void> settle() async {
    for (var round = 0; round < 50; round++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  DownloadsState downloads() => container.read(downloadsProvider);
  Downloads downloader() => container.read(downloadsProvider.notifier);
  LibraryRepository library() => container.read(libraryRepositoryProvider);

  Future<void> keep(FakePlaylist playlist) async {
    await downloader().keepPlaylist(await library().playlist(playlist.id));
    await settle();
  }

  test(
    'a kept playlist downloads what has audio, with covers and lyrics',
    () async {
      final mix = server.addPlaylist('Mix', [
        paranoidAndroidTrackId,
        nightDriveTrackId,
        airbagTrackId,
      ]);

      await keep(mix);

      // Airbag has no audio on the server yet.
      expect(
        store.audio.keys,
        unorderedEquals([paranoidAndroidTrackId, nightDriveTrackId]),
      );
      final status = downloads().playlist(mix.id);
      expect((status.wanted, status.saved, status.isComplete), (2, 2, true));
      expect(store.keptArt, containsAll([_okComputerCover, _fixturesCover]));
      expect(store.documents, contains('lyrics-$nightDriveTrackId'));
      expect(
        await Downloads.keptDocuments(store),
        containsAll(['playlist-${mix.id}', 'lyrics-$paranoidAndroidTrackId']),
      );
      expect(downloads().savedAudio.hasAllOfPlaylist(mix.id), isTrue);
    },
  );

  test('follows the playlist: songs that come to have audio, or are added, '
      'come; songs taken out go, unless kept otherwise', () async {
    final mix = server.addPlaylist('Mix', [
      paranoidAndroidTrackId,
      airbagTrackId,
    ]);
    await keep(mix);
    // Night Drive is downloaded with its album as well.
    await downloader().keepAlbum(await library().album(fixturesAlbumId));
    await settle();

    server.fetchSucceeds(airbagTrackId);
    mix.entries
      ..removeWhere((entry) => entry.$2 == paranoidAndroidTrackId)
      ..add(('entry-night', nightDriveTrackId));
    await downloader().followPlaylist(await library().playlist(mix.id));
    await settle();

    expect(
      downloads().playlists[mix.id],
      unorderedEquals([airbagTrackId, nightDriveTrackId]),
    );
    expect(
      store.audio.keys,
      unorderedEquals([airbagTrackId, nightDriveTrackId]),
    );

    // Taken out of the playlist, Night Drive stays: its album is kept.
    mix.entries.removeWhere((entry) => entry.$2 == nightDriveTrackId);
    await downloader().followPlaylist(await library().playlist(mix.id));
    await settle();
    expect(
      store.audio.keys,
      unorderedEquals([airbagTrackId, nightDriveTrackId]),
    );
  });

  test('removed, takes what nothing else keeps', () async {
    final mix = server.addPlaylist('Mix', [
      paranoidAndroidTrackId,
      nightDriveTrackId,
    ]);
    await keep(mix);
    await downloader().keepAlbum(await library().album(fixturesAlbumId));
    await settle();

    await downloader().removePlaylist(mix.id);
    await settle();

    expect(downloads().playlists, isEmpty);
    expect(store.audio.keys, [nightDriveTrackId]);
    expect(store.keptArt, {_fixturesCover, 'album-$fixturesAlbumId-1200'});
    expect(store.documents, isNot(contains('lyrics-$paranoidAndroidTrackId')));
  });

  test('a deleted playlist takes its download with it', () async {
    final mix = server.addPlaylist('Mix', [paranoidAndroidTrackId]);
    container.listen(playlistsProvider, (_, _) {});
    await container.read(playlistsProvider.future);
    await keep(mix);
    expect(store.audio.keys, [paranoidAndroidTrackId]);

    server.playlists.remove(mix);
    container.invalidate(playlistsProvider);
    await container.read(playlistsProvider.future);
    await settle();

    expect(downloads().playlists, isEmpty);
    expect(store.audio, isEmpty);
  });

  test('a kept album takes in songs as they come to have audio', () async {
    await downloader().keepAlbum(await library().album(okComputerAlbumId));
    await settle();
    expect(downloads().wanted[okComputerAlbumId], [paranoidAndroidTrackId]);

    server.fetchSucceeds(airbagTrackId);
    await downloader().checkForNewer(await library().album(okComputerAlbumId));
    await settle();

    expect(downloads().wanted[okComputerAlbumId], [
      paranoidAndroidTrackId,
      airbagTrackId,
    ]);
    expect(
      store.audio.keys,
      unorderedEquals([paranoidAndroidTrackId, airbagTrackId]),
    );
    expect(downloads().album(okComputerAlbumId).isComplete, isTrue);
  });
}
