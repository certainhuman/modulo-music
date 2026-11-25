// What signing out keeps on the device: the account's downloads, for a
// while, for that account alone. Providers wired to the fake server and an
// in-memory store, without the screens.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_owner.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

/// The one track of the "Fixtures" album in the recorded responses.
const _nightDrive = '01a1e33e-1a8a-70e4-b070-701d3eb10a97';

void main() {
  late FakeServer server;
  late MemoryOfflineStore store;
  late MemoryTokenStore tokens;
  late SharedPreferences preferences;
  late DateTime now;
  late ProviderContainer container;

  /// A fresh run of the app over the same server, sign-in, preferences and
  /// saved data.
  Future<ProviderContainer> startApp({bool downloads = true}) async {
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        serverUrlProvider.overrideWithBuild((ref, notifier) => _server),
        httpClientProvider.overrideWithValue(server.client),
        offlineStoreProvider.overrideWithValue(store),
        tokenStoreProvider.overrideWithValue(tokens),
        clockProvider.overrideWithValue(() => now),
        // As in a web browser, which cannot keep downloads.
        if (!downloads) downloadsAvailableProvider.overrideWithValue(false),
      ],
    );
    addTearDown(container.dispose);
    container.listen(sessionProvider, (_, _) {});
    await container.read(sessionProvider.future);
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
    store = MemoryOfflineStore();
    tokens = MemoryTokenStore({_server: FakeServer.adminToken});
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    now = DateTime.utc(2026, 11, 23, 12);
    container = await startApp();
    await settle();
  });

  DownloadsState downloads() => container.read(downloadsProvider);
  SessionController session() => container.read(sessionProvider.notifier);
  bool signedIn() => container.read(sessionProvider).value != null;

  /// Downloads the "Fixtures" album, and looks at the library and searches
  /// for something, so there is more than downloads saved.
  Future<void> useTheApp() async {
    final library = container.read(libraryRepositoryProvider);
    await library.albums();
    final fixtures = await library.album(fixturesAlbumId);
    await container.read(downloadsProvider.notifier).keepAlbum(fixtures);
    await store.writeDocument('recent-searches', {
      'words': ['radiohead'],
    });
    await settle();
    expect(store.audio.keys, [_nightDrive]);
  }

  Future<void> signIn(String username, String password) async {
    await session().signIn(username: username, password: password);
    await settle();
  }

  group('signing out', () {
    test('keeps the downloads, and nothing else of the account', () async {
      await useTheApp();

      await session().signOut();
      await settle();

      expect(store.audio.keys, [_nightDrive]);
      expect(store.documents.keys, contains('downloads'));
      expect(store.documents.keys, contains('album-$fixturesAlbumId'));
      // The rest goes as it always has.
      expect(store.documents.keys, isNot(contains('me-albums')));
      expect(store.documents.keys, isNot(contains('recent-searches')));
      expect(tokens.tokens, isEmpty);
      // Nothing of them is shown while signed out.
      expect(downloads().saved, isEmpty);
      expect(downloads().wanted, isEmpty);
    });

    test('says what it kept, for whom and until when', () async {
      await useTheApp();

      await session().signOut();

      final kept = container.read(keptDownloadsProvider);
      expect(kept?.username, 'admin');
      expect(kept?.tracks, 1);
      expect(kept?.keptUntil, now.add(keptAfterSigningOut));
    });

    test('says nothing when nothing was downloaded', () async {
      await session().signOut();

      expect(container.read(keptDownloadsProvider), isNull);
    });

    test('can remove the downloads too', () async {
      await useTheApp();

      await session().signOut(removeDownloads: true);

      expect(store.audio, isEmpty);
      expect(store.documents, isEmpty);
      expect(container.read(keptDownloadsProvider), isNull);
      expect(preferences.getKeys(), isEmpty);
    });

    test(
      'in a web browser, which keeps no downloads, leaves nothing',
      () async {
        container = await startApp(downloads: false);
        await store.writeDocument('me-albums', {'items': <Object>[]});

        await session().signOut();

        expect(store.documents, isEmpty);
        expect(preferences.getKeys(), isEmpty);
      },
    );
  });

  group('after signing out', () {
    setUp(() async {
      await useTheApp();
      await session().signOut();
      await settle();
    });

    test('the same account signing in finds its downloads again', () async {
      await signIn('admin', FakeServer.adminPassword);

      expect(downloads().isSaved(_nightDrive), isTrue);
      expect(downloads().album(fixturesAlbumId).isComplete, isTrue);
      // Nothing was fetched again.
      expect(server.audioRequests, hasLength(1));
      expect(container.read(keptDownloadsProvider), isNull);
    });

    test('another account signing in has them removed first', () async {
      server.addAccount('guest', 'guest-password');

      await signIn('guest', 'guest-password');

      expect(signedIn(), isTrue);
      expect(store.audio, isEmpty);
      expect(store.documents.keys, isNot(contains('album-$fixturesAlbumId')));
      expect(downloads().saved, isEmpty);
      expect(downloads().wanted, isEmpty);

      // Nor do they come back for the first account after that.
      await session().signOut();
      await signIn('admin', FakeServer.adminPassword);
      expect(downloads().saved, isEmpty);
    });

    test('they stay for as long as they are kept, then go', () async {
      now = now.add(keptAfterSigningOut - const Duration(minutes: 1));
      container = await startApp();
      expect(store.audio, isNotEmpty);

      now = now.add(const Duration(minutes: 1));
      container = await startApp();

      expect(signedIn(), isFalse);
      expect(store.audio, isEmpty);
      expect(store.documents, isEmpty);
      expect(container.read(keptDownloadsProvider), isNull);
    });

    test('they can be removed without signing in', () async {
      await container.read(keptDownloadsProvider.notifier).remove();

      expect(store.audio, isEmpty);
      expect(store.documents, isEmpty);
      expect(container.read(keptDownloadsProvider), isNull);
    });
  });

  test(
    'a sign-in the server forgot keeps the downloads, as signing out does',
    () async {
      await useTheApp();
      // As when the password was changed on another device.
      server.sessions.clear();

      container = await startApp();
      await settle();

      expect(signedIn(), isFalse);
      expect(store.audio.keys, [_nightDrive]);
      expect(container.read(keptDownloadsProvider)?.username, 'admin');

      await signIn('admin', FakeServer.adminPassword);
      expect(downloads().isSaved(_nightDrive), isTrue);
    },
  );

  test('downloads from before the app noted whose they were are kept for '
      'whoever is signed in', () async {
    await useTheApp();
    // As a device updated from a version that did not note it.
    await preferences.remove('offline_owner');

    container = await startApp();
    await settle();

    expect(downloads().isSaved(_nightDrive), isTrue);
    expect(OfflineOwner.read(preferences)?.username, 'admin');
  });

  group('plays not yet sent', () {
    final played = PlayReport(
      trackId: _nightDrive,
      playedAt: DateTime.utc(2026, 11, 23, 11),
      listened: const Duration(minutes: 3),
    );

    /// Plays a song while the server cannot be told, as on a train.
    Future<void> playUnheard({bool downloads = true}) async {
      container.listen(outboxProvider, (_, _) {});
      server.unreachable = true;
      await container.read(outboxProvider.notifier).add(played);
      await settle();
      server.unreachable = false;
      expect(server.plays, isEmpty);
      expect(container.read(outboxProvider).value, hasLength(1));
    }

    test('stay through signing out, and go when the account is back', () async {
      await playUnheard();

      await session().signOut();
      await settle();
      expect(store.documents, contains(Outbox.document));
      expect(server.plays, isEmpty);

      await signIn('admin', FakeServer.adminPassword);

      expect(server.plays, [containsPair('track_id', _nightDrive)]);
      expect(store.documents[Outbox.document]?['items'], isEmpty);
    });

    test('stay through removing the downloads', () async {
      await useTheApp();
      await playUnheard();

      await session().signOut(removeDownloads: true);
      await settle();

      expect(store.audio, isEmpty);
      expect(store.documents.keys, [Outbox.document]);
    });

    test('stay through the downloads running out of time', () async {
      await useTheApp();
      await playUnheard();
      await session().signOut();
      now = now.add(keptAfterSigningOut);
      container = await startApp();
      await settle();

      expect(store.audio, isEmpty);
      expect(store.documents.keys, [Outbox.document]);
    });

    test('are dropped, unsent, when another account signs in', () async {
      server.addAccount('guest', 'guest-password');
      await playUnheard();
      await session().signOut();

      await signIn('guest', 'guest-password');

      expect(server.plays, isEmpty);
      expect(store.documents, isNot(contains(Outbox.document)));
    });

    test('in a web browser too, which keeps nothing else', () async {
      container = await startApp(downloads: false);
      await settle();
      server.addAccount('guest', 'guest-password');
      await playUnheard();
      await session().signOut();
      expect(store.documents.keys, [Outbox.document]);

      await signIn('guest', 'guest-password');
      container.listen(outboxProvider, (_, _) {});
      await settle();

      expect(server.plays, isEmpty);
      expect(store.documents, isNot(contains(Outbox.document)));
    });
  });
}
