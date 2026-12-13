// What downloads take up on the device, and what removing one takes with
// it: its lyrics and its cover, once nothing else downloaded needs them.
// Providers wired to the fake server and an in-memory store, without the
// screens.

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/download_limit.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/favorite_downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

/// The one track of the "Fixtures" album, and the one playable track of
/// "OK Computer", in the recorded responses.
const _nightDrive = '01a1e33e-1a8a-70e4-b070-701d3eb10a97';
const _paranoidAndroid = '01a1e33e-1a88-7148-9dac-88ec77e87e56';

/// The covers kept with downloads, by the albums they are of.
const _fixturesCover = 'album-$fixturesAlbumId-500';
const _okComputerCover = 'album-$okComputerAlbumId-500';

void main() {
  late FakeServer server;
  late MemoryOfflineStore store;
  late SharedPreferences preferences;
  late ProviderContainer container;
  int? limit;

  setUp(() async {
    server = FakeServer();
    for (final album in [fixturesAlbumId, okComputerAlbumId]) {
      server.pictures['album:$album'] = Uint8List.fromList([1, 2, 3]);
    }
    store = MemoryOfflineStore();
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    limit = null;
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
        downloadLimitBytesProvider.overrideWith((ref) {
          ref.watch(downloadLimitProvider);
          return limit;
        }),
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

  Future<void> download(String albumId) async {
    final album = await container
        .read(libraryRepositoryProvider)
        .album(albumId);
    await downloader().keepAlbum(album);
    await settle();
  }

  test('measure what they take up', () async {
    await settle();
    expect(downloads().size, 0);

    await download(fixturesAlbumId);
    await download(okComputerAlbumId);

    expect(downloads().size, 4000);
  });

  test('past their limit, wait for room', () async {
    limit = 2000;
    container.invalidate(downloadLimitBytesProvider);
    await download(fixturesAlbumId);
    await download(okComputerAlbumId);

    expect(store.audio.keys, [_nightDrive]);
    expect(downloads().full, isTrue);
    expect(downloads().album(okComputerAlbumId).waitingForRoom, isTrue);

    // Room made by removing one.
    await downloader().removeAlbum(fixturesAlbumId);
    await settle();

    expect(store.audio.keys, [_paranoidAndroid]);
    expect(downloads().full, isTrue);
    expect(downloads().album(okComputerAlbumId).isComplete, isTrue);
  });

  test('removed, take their lyrics and cover with them', () async {
    await download(fixturesAlbumId);
    await download(okComputerAlbumId);
    expect(store.keptArt, containsAll([_fixturesCover, _okComputerCover]));
    expect(store.documents, contains('lyrics-$_nightDrive'));

    await downloader().removeAlbum(fixturesAlbumId);
    await settle();

    expect(store.audio.keys, [_paranoidAndroid]);
    expect(store.documents, isNot(contains('lyrics-$_nightDrive')));
    expect(store.documents, contains('lyrics-$_paranoidAndroid'));
    // At the full player's size too.
    expect(store.keptArt, {_okComputerCover, 'album-$okComputerAlbumId-1200'});
    expect(store.art.keys, isNot(contains(_fixturesCover)));

    await downloader().removeAll();
    await settle();

    expect(store.audio, isEmpty);
    expect(store.documents, isNot(contains('lyrics-$_paranoidAndroid')));
    expect(store.keptArt, isEmpty);
    expect(downloads().size, 0);
  });

  test('keep what a favorite downloaded still needs', () async {
    server.favorites.add(_nightDrive);
    await container.read(downloadFavoritesProvider.notifier).set(true);
    await settle();
    await download(fixturesAlbumId);
    expect(downloads().covers, {_nightDrive: _fixturesCover});

    await downloader().removeAlbum(fixturesAlbumId);
    await settle();

    // Still a favorite, so still downloaded, with its lyrics and cover.
    expect(store.audio.keys, [_nightDrive]);
    expect(store.documents, contains('lyrics-$_nightDrive'));
    expect(store.keptArt, {_fixturesCover, 'album-$fixturesAlbumId-1200'});

    // Not downloaded for being a favorite any more: all of it goes.
    await container.read(downloadFavoritesProvider.notifier).set(false);
    await settle();

    expect(store.audio, isEmpty);
    expect(store.documents, isNot(contains('lyrics-$_nightDrive')));
    expect(store.keptArt, isEmpty);
    expect(downloads().covers, isEmpty);
  });
}
