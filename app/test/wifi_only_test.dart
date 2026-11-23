// Downloading only on Wi-Fi, as a phone can be asked to, without the
// screens: providers wired to the fake server, an in-memory store and a
// network the test moves the device between.

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/download_transport.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/favourite_downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/wifi_only.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

/// The one track of the "Fixtures" album, and the one playable track of
/// "OK Computer", in the recorded responses.
const _nightDrive = '01a1e33e-1a8a-70e4-b070-701d3eb10a97';
const _paranoidAndroid = '01a1e33e-1a88-7148-9dac-88ec77e87e56';

/// Whether the device is on Wi-Fi, as the test moves it.
class _Network extends Notifier<bool> {
  _Network(this._atStart);

  final bool _atStart;

  @override
  bool build() => _atStart;

  void join({required bool wifi}) => state = wifi;
}

final _networkProvider = NotifierProvider<_Network, bool>(
  () => throw StateError('overridden by each run of the app'),
);

/// Stands in for a phone's background downloads: the system has each
/// download wait while it should, until [letGo], and the transport notes
/// what it was handed and told.
class _SystemTransport implements DownloadTransport {
  _SystemTransport(this._fetcher);

  final DownloadTransport _fetcher;
  final _held = Completer<void>();

  /// What it was told by [onlyOnWiFi], in order.
  final told = <bool>[];

  /// The tracks handed to it.
  final handed = <String>[];

  /// Lets every download go ahead, as the system does on Wi-Fi.
  void letGo() => _held.complete();

  @override
  bool get waitsForWiFi => true;

  @override
  Future<void> onlyOnWiFi(bool on) async => told.add(on);

  @override
  Future<Uri> fetch(
    DownloadJob job, {
    required void Function(double? progress) onProgress,
    required bool Function() isCancelled,
  }) async {
    handed.add(job.trackId);
    await _held.future;
    return _fetcher.fetch(
      job,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }

  @override
  Future<void> prepare(List<DownloadJob> upcoming) async {}

  @override
  Future<void> cancel(String trackId) async {}

  @override
  Future<List<FinishedDownload>> collectFinished() async => const [];

  @override
  Future<void> reset() async {}
}

void main() {
  late FakeServer server;
  late MemoryOfflineStore store;
  late SharedPreferences preferences;
  late ProviderContainer container;

  /// A fresh run of the app over the same server, preferences and saved
  /// data, signed in as the administrator: on a phone, unless [computer],
  /// that starts on Wi-Fi or not as [wifi] says.
  Future<ProviderContainer> startApp({
    bool wifi = true,
    bool computer = false,
    _SystemTransport Function(DownloadTransport fetcher)? system,
  }) async {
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
        _networkProvider.overrideWith(() => _Network(wifi)),
        if (!computer) ...[
          wifiOnlyAvailableProvider.overrideWithValue(true),
          onWiFiProvider.overrideWith(
            (ref) => Stream.value(ref.watch(_networkProvider)),
          ),
        ],
        if (system != null)
          downloadTransportProvider.overrideWith(
            (ref) => system(
              HttpTransport(
                api: () => ref.read(serverApiProvider),
                client: () => ref.read(httpClientProvider),
                store: () => ref.read(offlineStoreProvider),
              ),
            ),
          ),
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
  });

  DownloadsState downloads() => container.read(downloadsProvider);
  Downloads downloader() => container.read(downloadsProvider.notifier);
  bool setting() => container.read(downloadOnlyOnWiFiProvider);

  Future<void> turn(bool on) async {
    await container.read(downloadOnlyOnWiFiProvider.notifier).set(on);
    await settle();
  }

  Future<void> join({required bool wifi}) async {
    container.read(_networkProvider.notifier).join(wifi: wifi);
    await settle();
  }

  Future<AlbumDetail> album(String albumId) =>
      container.read(libraryRepositoryProvider).album(albumId);

  group('the setting', () {
    test('is on at first on a phone', () async {
      container = await startApp();

      expect(setting(), isTrue);
    });

    test('is off on a computer, and cannot be turned on there', () async {
      container = await startApp(computer: true, wifi: false);

      await turn(true);

      expect(setting(), isFalse);
      expect(preferences.getKeys(), isNot(contains('download_only_on_wifi')));
      // Wherever it is on, a computer on a cable downloads.
      expect(container.read(waitingForWiFiProvider), isFalse);
    });

    test('is remembered by the next run of the app', () async {
      container = await startApp();
      await turn(false);

      container = await startApp();

      expect(setting(), isFalse);
    });

    test('is the device\'s, whoever signs in', () async {
      container = await startApp();
      await turn(false);
      server.addAccount('guest', 'guest-password');

      await container.read(sessionProvider.notifier).signOut();
      await container
          .read(sessionProvider.notifier)
          .signIn(username: 'guest', password: 'guest-password');
      await settle();

      expect(setting(), isFalse);
    });

    test('counts only Wi-Fi as Wi-Fi', () {
      expect(isWiFi([ConnectivityResult.wifi]), isTrue);
      expect(isWiFi([ConnectivityResult.wifi, ConnectivityResult.vpn]), isTrue);
      expect(isWiFi([ConnectivityResult.mobile]), isFalse);
      // The system holds downloads on a cable too.
      expect(isWiFi([ConnectivityResult.ethernet]), isFalse);
      expect(isWiFi([ConnectivityResult.none]), isFalse);
    });
  });

  group('downloads fetched by the app itself', () {
    test('wait on mobile data, then carry on on Wi-Fi', () async {
      container = await startApp(wifi: false);
      await downloader().keepAlbum(await album(fixturesAlbumId));
      await downloader().keepAlbum(await album(okComputerAlbumId));
      await settle();

      expect(server.audioRequests, isEmpty);
      expect(downloads().waitingForWiFi, isTrue);
      expect(
        [for (final job in downloads().waiting) job.trackId],
        [_nightDrive, _paranoidAndroid],
      );
      final status = downloads().album(fixturesAlbumId);
      expect((status.inProgress, status.waitingForWiFi), (true, true));
      // Not mistaken for the server being gone.
      expect(status.paused, isFalse);
      expect(container.read(onlineProvider), isTrue);
      expect(downloads().failed, isEmpty);

      await join(wifi: true);

      expect(downloads().waitingForWiFi, isFalse);
      expect(downloads().album(fixturesAlbumId).isComplete, isTrue);
      expect(downloads().album(okComputerAlbumId).isComplete, isTrue);
      expect(
        store.audio.keys,
        unorderedEquals([_nightDrive, _paranoidAndroid]),
      );
    });

    test('carry on at once when the setting is turned off', () async {
      container = await startApp(wifi: false);
      await downloader().keepAlbum(await album(fixturesAlbumId));
      await settle();
      expect(store.audio, isEmpty);

      await turn(false);

      expect(downloads().waitingForWiFi, isFalse);
      expect(store.audio.keys, [_nightDrive]);
    });

    test('wait again once the device leaves Wi-Fi', () async {
      container = await startApp();
      await downloader().keepAlbum(await album(fixturesAlbumId));
      await settle();
      expect(store.audio.keys, [_nightDrive]);

      await join(wifi: false);
      await downloader().keepAlbum(await album(okComputerAlbumId));
      await settle();

      expect(server.audioRequests, [_nightDrive]);
      expect(downloads().album(okComputerAlbumId).waitingForWiFi, isTrue);
    });

    test('left waiting are taken up by a later run on Wi-Fi', () async {
      container = await startApp(wifi: false);
      await downloader().keepAlbum(await album(fixturesAlbumId));
      await settle();

      container = await startApp();
      await settle();

      expect(downloads().isSaved(_nightDrive), isTrue);
    });

    test('of favourites wait for Wi-Fi too', () async {
      container = await startApp(wifi: false);
      await container.read(downloadFavouritesProvider.notifier).set(true);
      await settle();

      expect(downloads().favourites, {_paranoidAndroid, _nightDrive});
      expect(downloads().waiting, hasLength(2));
      expect(server.audioRequests, isEmpty);

      await join(wifi: true);

      expect(
        store.audio.keys,
        unorderedEquals([_paranoidAndroid, _nightDrive]),
      );
    });
  });

  group('downloads the system fetches for the app', () {
    late _SystemTransport system;

    Future<ProviderContainer> startPhone({bool wifi = true}) => startApp(
      wifi: wifi,
      system: (fetcher) => system = _SystemTransport(fetcher),
    );

    test('are restricted to Wi-Fi as the setting says', () async {
      container = await startPhone();
      await settle();
      expect(system.told, [true]);

      await turn(false);
      await turn(true);

      expect(system.told, [true, false, true]);
    });

    test('are handed over on mobile data, for the system to hold', () async {
      container = await startPhone(wifi: false);
      await downloader().keepAlbum(await album(fixturesAlbumId));
      await settle();

      // Handed over, so the system can carry on with it on Wi-Fi even with
      // the app closed by then, and said to wait.
      expect(system.handed, [_nightDrive]);
      expect(downloads().active?.trackId, _nightDrive);
      expect(downloads().album(fixturesAlbumId).waitingForWiFi, isTrue);

      await join(wifi: true);
      system.letGo();
      await settle();

      expect(downloads().album(fixturesAlbumId).isComplete, isTrue);
      expect(downloads().waitingForWiFi, isFalse);
    });
  });
}
