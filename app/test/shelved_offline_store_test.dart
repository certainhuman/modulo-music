// The web app's offline store: its documents kept in the browser between
// visits, by a shelf standing in for IndexedDB, and in memory alone where
// the browser keeps nothing.

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/old_pages.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/offline/shelved_offline_store.dart';

import 'support/memory_shelf.dart';

void main() {
  final monday = DateTime.utc(2026, 12, 7, 9);
  final album = LibraryRepository.albumDocument('album-1');

  ShelvedOfflineStore opened(
    MemoryShelf shelf, {
    String? owner = 'user-1',
    DateTime? now,
  }) => ShelvedOfflineStore(
    shelf,
    owner: () => owner,
    now: () => now ?? monday,
    openWait: const Duration(milliseconds: 100),
  );

  test('documents are there again after a reload, with when they were '
      'written', () async {
    final shelf = MemoryShelf();
    final first = opened(shelf);
    await first.writeDocument(album, {'title': 'OK Computer'});
    await first.writeDocument('playback', {
      'state': {'index': 2},
    });
    await first.removeDocument('playback');
    await first.writeDocument('playback', {
      'state': {'index': 3},
    });
    await first.settled;

    final again = opened(shelf, now: monday.add(const Duration(days: 1)));
    expect(await again.readDocument(album), {'title': 'OK Computer'});
    expect(await again.readDocument('playback'), {
      'state': {'index': 3},
    });
    expect(
      (await again.documentDates())[album]!.isAtSameMomentAs(monday),
      true,
    );
    // Every millisecond of a date today, past what 32 bits hold.
    expect(shelf.documents[album]!.writtenMs, monday.millisecondsSinceEpoch);
  });

  test('what waits to be sent outlasts signing out and a reload', () async {
    final shelf = MemoryShelf();
    final first = opened(shelf);
    final waiting = {
      'server': 'https://music.example.org/',
      'user_id': 'user-1',
      'items': [
        {'kind': 'play', 'track_id': 'track-1'},
      ],
    };
    await first.writeDocument(Outbox.document, waiting);
    await first.writeDocument(album, {'title': 'OK Computer'});
    // As signing out does.
    await Outbox.keptThrough(first, first.clear);
    await first.settled;

    final again = opened(shelf, owner: null);
    expect(await again.readDocument(Outbox.document), waiting);
    expect(await again.readDocument(album), isNull);
  });

  test('old copies of pages go, here and on the shelf', () async {
    final shelf = MemoryShelf();
    final first = opened(shelf);
    await first.writeDocument(album, {'title': 'OK Computer'});
    await first.settled;

    final later = monday.add(pagesKeptFor + const Duration(hours: 1));
    final again = opened(shelf, now: later);
    expect(await removeOldPages(again, later), 1);
    await again.settled;
    expect(shelf.documents, isEmpty);
    expect(await opened(shelf).readDocument(album), isNull);
  });

  test("another account's documents are dropped as it opens", () async {
    final shelf = MemoryShelf();
    final first = opened(shelf);
    await first.writeDocument(album, {'title': 'OK Computer'});
    await first.settled;
    expect(shelf.owner, 'user-1');

    // The same account, or nobody signed in: they stay.
    expect(await opened(shelf).readDocument(album), isNotNull);
    expect(await opened(shelf, owner: null).readDocument(album), isNotNull);

    final other = opened(shelf, owner: 'user-2');
    expect(await other.readDocument(album), isNull);
    await other.settled;
    expect(shelf.documents, isEmpty);
    await other.writeDocument(album, {'title': 'Kid A'});
    await other.settled;
    expect(shelf.owner, 'user-2');
  });

  test('where the browser keeps nothing, it works in memory', () async {
    for (final shelf in [
      MemoryShelf()..unavailable = true,
      MemoryShelf()..hangs = true,
    ]) {
      final store = opened(shelf);
      await store.writeDocument(album, {'title': 'OK Computer'});
      expect(await store.readDocument(album), {'title': 'OK Computer'});
      expect((await store.documentDates()).keys, [album]);
      await store.removeAllBut((_) => false);
      expect(await store.readDocument(album), isNull);
      await store.settled;
      expect(shelf.documents, isEmpty);
    }
  });

  test('a browser out of room keeps what it has, and the rest stays in '
      'memory', () async {
    final shelf = MemoryShelf();
    final first = opened(shelf);
    await first.writeDocument(album, {'title': 'OK Computer'});
    await first.settled;
    shelf.full = true;
    await first.writeDocument('playback', {'state': <String, Object>{}});
    await first.writeDocument('albums', {'albums': <Object>[]});
    await first.settled;
    expect(await first.readDocument('playback'), isNotNull);
    expect(await first.readDocument('albums'), isNotNull);

    final again = opened(shelf);
    expect(await again.readDocument(album), isNotNull);
    expect(await again.readDocument('playback'), isNull);
  });

  test(
    'removing all but some documents removes the rest from the shelf',
    () async {
      final shelf = MemoryShelf();
      final first = opened(shelf);
      await first.writeDocument(album, {'title': 'OK Computer'});
      await first.writeDocument('downloads', {'albums': <String, Object>{}});
      await first.removeAllBut((name) => name == 'downloads');
      await first.settled;
      expect(shelf.documents.keys, ['downloads']);
    },
  );
}
