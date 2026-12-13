// What the downloads hand a transport that works in the background, such
// as Android's, which runs a few at once in the order handed over: the
// track about to be waited for first, then those after it.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/download_limit.dart';
import 'package:modulo/offline/download_transport.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

const _nightDrive = nightDriveTrackId;
const _paranoidAndroid = paranoidAndroidTrackId;

/// Notes what it is handed, and holds each download until [letGo].
class _Recording implements DownloadTransport {
  _Recording(this._fetcher);

  final DownloadTransport _fetcher;
  final _held = Completer<void>();

  /// Each list [prepare] was given, by track.
  final prepared = <List<String>>[];

  void letGo() => _held.complete();

  @override
  Future<void> prepare(List<DownloadJob> upcoming) async =>
      prepared.add([for (final job in upcoming) job.trackId]);

  @override
  Future<Uri> fetch(
    DownloadJob job, {
    required void Function(double? progress) onProgress,
    required bool Function() isCanceled,
  }) async {
    await _held.future;
    return _fetcher.fetch(job, onProgress: onProgress, isCanceled: isCanceled);
  }

  @override
  Future<void> cancel(String trackId) async {}

  @override
  Future<List<FinishedDownload>> collectFinished() async => const [];

  @override
  Future<void> reset() async {}

  @override
  bool get waitsForWiFi => true;

  @override
  Future<void> onlyOnWiFi(bool on) async {}
}

void main() {
  late FakeServer server;
  late _Recording transport;
  late ProviderContainer container;

  Future<void> settle() async {
    for (var round = 0; round < 100; round++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> start({int? limitGigabytes}) async {
    server = FakeServer();
    SharedPreferences.setMockInitialValues({
      'download_limit_gb': ?limitGigabytes,
    });
    final preferences = await SharedPreferences.getInstance();
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        serverUrlProvider.overrideWithBuild((ref, notifier) => _server),
        httpClientProvider.overrideWithValue(server.client),
        offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
        tokenStoreProvider.overrideWithValue(
          MemoryTokenStore({_server: FakeServer.adminToken}),
        ),
        downloadTransportProvider.overrideWith((ref) {
          return transport = _Recording(
            HttpTransport(
              api: () => ref.read(serverApiProvider),
              client: () => ref.read(httpClientProvider),
              store: () => ref.read(offlineStoreProvider),
            ),
          );
        }),
      ],
    );
    addTearDown(container.dispose);
    container.listen(sessionProvider, (_, _) {});
    await container.read(sessionProvider.future);
    container.listen(downloadsProvider, (_, _) {});
    await settle();
  }

  /// Downloads a playlist of both songs, "Night Drive" first.
  Future<void> downloadBoth() async {
    final mix = server.addPlaylist('Mix', [_nightDrive, _paranoidAndroid]);
    await container
        .read(downloadsProvider.notifier)
        .keepPlaylist(
          await container.read(libraryRepositoryProvider).playlist(mix.id),
        );
    await settle();
  }

  test('the track waited for comes first, then the rest in order', () async {
    await start();
    await downloadBoth();

    expect(transport.prepared.first, [_nightDrive, _paranoidAndroid]);

    transport.letGo();
    await settle();
    expect(transport.prepared.last, [_paranoidAndroid]);
    expect(container.read(downloadsProvider).saved.keys, [
      _nightDrive,
      _paranoidAndroid,
    ]);
  });

  test('with a limit, only the track waited for is handed over', () async {
    await start(limitGigabytes: 2);
    expect(container.read(downloadLimitBytesProvider), isNotNull);
    await downloadBoth();

    expect(transport.prepared.first, [_nightDrive]);
    transport.letGo();
    await settle();
  });
}
