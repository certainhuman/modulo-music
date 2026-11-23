// Downloading favourites to the device, as the setting asks, without the
// screens: providers wired to the fake server and an in-memory store.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/favourite_downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

/// The one track of the "Fixtures" album, and the one playable track of
/// "OK Computer", in the recorded responses.
const _nightDrive = '01a1e33e-1a8a-70e4-b070-701d3eb10a97';
const _paranoidAndroid = '01a1e33e-1a88-7148-9dac-88ec77e87e56';

void main() {
  late FakeServer server;
  late MemoryOfflineStore store;
  late SharedPreferences preferences;
  late DateTime now;
  late ProviderContainer container;

  /// A fresh run of the app over the same server, preferences and saved
  /// data, signed in as the administrator.
  Future<ProviderContainer> startApp() async {
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        serverUrlProvider.overrideWithBuild((ref, notifier) => _server),
        httpClientProvider.overrideWithValue(server.client),
        offlineStoreProvider.overrideWithValue(store),
        tokenStoreProvider.overrideWithValue(
          MemoryTokenStore({_server: FakeServer.adminToken}),
        ),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(container.dispose);
    container.listen(sessionProvider, (_, _) {});
    await container.read(sessionProvider.future);
    // As the app's shell does, whatever page is open.
    container.listen(downloadsProvider, (_, _) {});
    return container;
  }

  /// Lets queued work, such as a download, run to completion.
  Future<void> settle() async {
    for (var round = 0; round < 50; round++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  setUp(() async {
    server = FakeServer();
    server.favourites.addAll([_paranoidAndroid, _nightDrive]);
    store = MemoryOfflineStore();
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    now = DateTime.utc(2026, 11, 23, 12);
    container = await startApp();
    await settle();
  });

  DownloadsState downloads() => container.read(downloadsProvider);
  Downloads downloader() => container.read(downloadsProvider.notifier);

  Future<void> setting(bool on) async {
    await container.read(downloadFavouritesProvider.notifier).set(on);
    await settle();
  }

  /// Hearts or unhearts [trackId], as its heart does.
  Future<void> toggle(String trackId) async {
    final favourites = await container.read(favouritesProvider.future);
    final listed =
        favourites.where((listed) => listed.track.id == trackId).firstOrNull ??
        await _listedFromAlbum(container, trackId);
    await container.read(favouritesProvider.notifier).toggle(listed);
    await settle();
  }

  test('are not downloaded while the setting is off, as it is at first', () {
    expect(container.read(downloadFavouritesProvider), isFalse);
    expect(server.audioRequests, isEmpty);
    expect(store.audio, isEmpty);
  });

  test('are all downloaded once it is turned on', () async {
    await setting(true);

    expect(store.audio.keys, unorderedEquals([_paranoidAndroid, _nightDrive]));
    expect(downloads().favourites, {_paranoidAndroid, _nightDrive});
    expect(downloads().wanted, isEmpty);
  });

  test('and so is a song hearted afterwards', () async {
    server.favourites.remove(_nightDrive);
    await setting(true);
    expect(store.audio.keys, [_paranoidAndroid]);

    await toggle(_nightDrive);

    expect(store.audio.keys, unorderedEquals([_paranoidAndroid, _nightDrive]));
  });

  test('stay a day once unhearted, then go', () async {
    await setting(true);

    await toggle(_nightDrive);

    // Still here, in case the heart was taken back by mistake.
    expect(downloads().isSaved(_nightDrive), isTrue);
    expect(downloads().leaving.keys, [_nightDrive]);

    // A day on, the next run of the app lets it go.
    now = now.add(favouriteGrace);
    container = await startApp();
    await settle();

    expect(store.audio.keys, [_paranoidAndroid]);
    expect(downloads().leaving, isEmpty);
    expect(downloads().favourites, {_paranoidAndroid});
  });

  test('cost no second download when hearted again in time', () async {
    await setting(true);
    await toggle(_nightDrive);

    await toggle(_nightDrive);

    expect(downloads().leaving, isEmpty);
    expect(downloads().favourites, contains(_nightDrive));
    expect(
      server.audioRequests.where((track) => track == _nightDrive),
      hasLength(1),
    );
  });

  test('that were still to download are dropped when unhearted', () async {
    // The favourites are known, but the server goes before their audio
    // could come.
    await container.read(favouritesProvider.future);
    server.unreachable = true;
    await setting(true);
    expect(downloads().paused, isTrue);
    expect(downloads().waiting, hasLength(2));

    // Unhearted without the server: the change waits in the outbox.
    await toggle(_nightDrive);

    expect(
      [for (final job in downloads().waiting) job.trackId],
      [_paranoidAndroid],
    );
    expect(downloads().leaving, isEmpty);
  });

  test('all go at once when the setting is turned off', () async {
    await setting(true);

    await setting(false);

    expect(store.audio, isEmpty);
    expect(downloads().favourites, isEmpty);
  });

  test('on an album that was downloaded stay when let go of', () async {
    final fixtures = await container
        .read(libraryRepositoryProvider)
        .album(fixturesAlbumId);
    await downloader().keepAlbum(fixtures);
    await setting(true);
    // The album's track was there already.
    expect(
      server.audioRequests.where((track) => track == _nightDrive),
      hasLength(1),
    );

    await setting(false);

    expect(store.audio.keys, [_nightDrive]);
    expect(downloads().album(fixturesAlbumId).isComplete, isTrue);
  });

  test('stay when their album is removed', () async {
    final fixtures = await container
        .read(libraryRepositoryProvider)
        .album(fixturesAlbumId);
    await downloader().keepAlbum(fixtures);
    await setting(true);

    await downloader().removeAlbum(fixturesAlbumId);

    expect(downloads().isSaved(_nightDrive), isTrue);
  });

  test('are removed by "Remove all", which turns the setting off', () async {
    await setting(true);

    await downloader().removeAll();
    await settle();

    expect(store.audio, isEmpty);
    expect(container.read(downloadFavouritesProvider), isFalse);
  });

  test('are remembered by the next run of the app', () async {
    await setting(true);

    container = await startApp();
    await settle();

    expect(container.read(downloadFavouritesProvider), isTrue);
    expect(downloads().favourites, {_paranoidAndroid, _nightDrive});
    // Nothing fetched again.
    expect(server.audioRequests, hasLength(2));
  });

  test('is a setting of each account, not of the device', () async {
    await setting(true);
    server.addAccount('guest', 'guest-password');

    await container.read(sessionProvider.notifier).signOut();
    await container
        .read(sessionProvider.notifier)
        .signIn(username: 'guest', password: 'guest-password');
    await settle();

    expect(container.read(downloadFavouritesProvider), isFalse);
  });
}

/// [trackId] as favourites list it, from the album it is on.
Future<ListedTrack> _listedFromAlbum(
  ProviderContainer container,
  String trackId,
) async {
  final library = container.read(libraryRepositoryProvider);
  for (final albumId in [fixturesAlbumId, okComputerAlbumId]) {
    final album = await library.album(albumId);
    for (final entry in album.tracks) {
      if (entry.track.id == trackId) {
        return ListedTrack(
          track: entry.track,
          album: AlbumRef(id: album.album.id, title: album.album.title),
        );
      }
    }
  }
  throw StateError('no track $trackId');
}
