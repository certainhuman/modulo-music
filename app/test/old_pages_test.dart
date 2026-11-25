// Copies of pages looked at but not saved are kept a week, for use without
// the server, and then let go.

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/old_pages.dart';

import 'support/app_harness.dart';

void main() {
  final now = DateTime.utc(2026, 11, 25, 12);
  final weekAgo = now.subtract(pagesKeptFor);
  final lately = now.subtract(const Duration(days: 6));

  Map<String, Object?> album(String id) => {
    'id': id,
    'title': id,
    'artists': <Object>[],
  };

  Map<String, Object?> playlist(String id) => {
    'id': id,
    'name': id,
    'track_count': 0,
  };

  /// A store with pages of all kinds written a week ago, and some since.
  Future<MemoryOfflineStore> storeWithPages() async {
    var at = weekAgo;
    final store = MemoryOfflineStore(now: () => at);
    await store.writeDocument('me-albums', {
      'items': [album('in-library')],
    });
    await store.writeDocument('playlists', {
      'items': [playlist('listed')],
    });
    await store.writeDocument('downloads', {
      'albums': {
        'downloaded': ['track-on-download'],
      },
      'favourites': ['favourite'],
      'leaving': {'leaving': 0},
    });
    for (final name in [
      'album-in-library',
      'album-downloaded',
      'album-looked-at',
      'playlist-listed',
      'playlist-shared-and-looked-at',
      'lyrics-track-on-download',
      'lyrics-favourite',
      'lyrics-leaving',
      'lyrics-played',
      'recent-searches',
      'levels-rendition',
    ]) {
      await store.writeDocument(name, {'name': name});
    }
    at = lately;
    await store.writeDocument('album-looked-at-lately', {});
    await store.writeDocument('lyrics-played-lately', {});
    return store;
  }

  test('go a week after they were last written, unless kept', () async {
    final store = await storeWithPages();

    expect(await removeOldPages(store, now), 3);

    expect(
      store.documents.keys,
      unorderedEquals([
        'me-albums',
        'playlists',
        'downloads',
        // In the library, a playlist listed, and what downloads keep.
        'album-in-library',
        'album-downloaded',
        'playlist-listed',
        'lyrics-track-on-download',
        'lyrics-favourite',
        'lyrics-leaving',
        // Not pages.
        'recent-searches',
        'levels-rendition',
        // Looked at within the week.
        'album-looked-at-lately',
        'lyrics-played-lately',
      ]),
    );
  });

  test('stay while the week is not over', () async {
    final store = await storeWithPages();

    expect(
      await removeOldPages(store, now.subtract(const Duration(minutes: 1))),
      0,
    );
  });

  test('a page looked at again starts its week again', () async {
    final store = await storeWithPages();
    store.written['album-looked-at'] = lately;

    await removeOldPages(store, now);

    expect(store.documents, contains('album-looked-at'));
  });

  test('nothing goes when the saved library cannot be read', () async {
    final store = await storeWithPages();
    await store.writeDocument('me-albums', {'items': 'not a list'});
    store.written['me-albums'] = weekAgo;

    await expectLater(removeOldPages(store, now), throwsStateError);
    expect(store.documents, contains('album-in-library'));
  });

  testWidgets('old pages go once the app has started', (tester) async {
    final app = await pumpApp(
      tester,
      desktop,
      prepare: (app) async {
        await app.offline.writeDocument('album-looked-at', {'id': 'x'});
        await app.offline.writeDocument('lyrics-played', {'none': true});
        // Written long before the test's time of day.
        final long = DateTime(2000);
        app.offline.written['album-looked-at'] = long;
        app.offline.written['lyrics-played'] = long;
      },
    );

    expect(app.offline.documents, isNot(contains('album-looked-at')));
    expect(app.offline.documents, isNot(contains('lyrics-played')));
  });
}
