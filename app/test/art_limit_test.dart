// How much of the pictures it has seen the device keeps: 300 MB, and less
// in a web browser, which holds them in memory.

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

void main() {
  test('the device keeps 300 MB of pictures, unless told otherwise', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(artOnDeviceProvider), 300 * 1024 * 1024);
  });

  test(
    'pictures past the limit are trimmed, least lately read first',
    () async {
      final server = FakeServer();
      final store = MemoryOfflineStore();
      final serverUrl = Uri.parse('http://server.test:4650');
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          serverUrlProvider.overrideWithBuild((ref, notifier) => serverUrl),
          httpClientProvider.overrideWithValue(server.client),
          offlineStoreProvider.overrideWithValue(store),
          tokenStoreProvider.overrideWithValue(
            MemoryTokenStore({serverUrl: FakeServer.adminToken}),
          ),
          // As a web browser's would be, only smaller: ten pictures' worth.
          artOnDeviceProvider.overrideWithValue(100),
        ],
      );
      addTearDown(container.dispose);
      container.listen(sessionProvider, (_, _) {});
      await container.read(sessionProvider.future);
      final art = container.read(artCacheProvider);

      // Pictures are trimmed every 50 kept.
      for (var at = 0; at < 50; at++) {
        server.pictures['artist:$at'] = Uint8List(10);
        expect(await art.load(ArtSource.artist('$at'), 250), hasLength(10));
      }
      await Future<void>.delayed(Duration.zero);

      expect(store.art.keys, [
        for (var at = 40; at < 50; at++) 'artist-$at-250',
      ]);
    },
  );
}
