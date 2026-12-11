// The web app's documents in a real browser's IndexedDB. Run with
// `flutter test --platform chrome test/indexed_db_shelf_test.dart`; the
// usual run, in the VM, leaves it out.
@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/offline/browser_offline_store.dart';

void main() {
  test(
    'documents and whose they are outlast the store that kept them',
    () async {
      final first = IndexedDbShelf();
      await first.open();
      await first.removeAll();
      final at = DateTime.utc(2026, 12, 7, 9).millisecondsSinceEpoch.toDouble();
      await first.put('album-1', (
        json: '{"title":"OK Computer"}',
        writtenMs: at,
      ));
      await first.put('outbox', (json: '{"items":[]}', writtenMs: at));
      await first.setOwner('user-1');
      await first.remove('outbox');

      final again = await IndexedDbShelf().open();
      expect(again.owner, 'user-1');
      expect(again.documents.keys, ['album-1']);
      expect(again.documents['album-1']!.json, '{"title":"OK Computer"}');
      expect(again.documents['album-1']!.writtenMs, at);

      final last = IndexedDbShelf();
      await last.open();
      await last.removeAll();
      final emptied = await IndexedDbShelf().open();
      expect(emptied.documents, isEmpty);
      expect(emptied.owner, isNull);
    },
  );

  test('the store finds its documents again after a reload', () async {
    final cleared = IndexedDbShelf();
    await cleared.open();
    await cleared.removeAll();

    final first = BrowserOfflineStore(owner: () => 'user-1');
    await first.writeDocument('playback', {
      'state': {'index': 2},
    });
    await first.settled;

    final again = BrowserOfflineStore(owner: () => 'user-1');
    expect(await again.readDocument('playback'), {
      'state': {'index': 2},
    });
    final other = BrowserOfflineStore(owner: () => 'user-2');
    expect(await other.readDocument('playback'), isNull);
  });
}
