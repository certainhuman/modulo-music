// The in-memory store, which the web app keeps everything in.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/offline/offline_store.dart';

void main() {
  Uint8List picture(int size) => Uint8List(size);

  group('pictures', () {
    test('read least lately are trimmed first', () async {
      final store = MemoryOfflineStore();
      await store.writeArt('a', picture(100));
      await store.writeArt('b', picture(100));
      await store.writeArt('c', picture(100));
      // Reading "a" makes "b" the one read least lately.
      expect(await store.readArt('a'), isNotNull);

      await store.trimArt(200);

      expect(await store.readArt('b'), isNull);
      expect(await store.readArt('a'), isNotNull);
      expect(await store.readArt('c'), isNotNull);
    });

    test('written again count as fresh', () async {
      final store = MemoryOfflineStore();
      await store.writeArt('a', picture(100));
      await store.writeArt('b', picture(100));
      await store.writeArt('a', picture(100));

      await store.trimArt(100);

      expect(store.art.keys, ['a']);
    });

    test('kept for good are never trimmed, nor counted', () async {
      final store = MemoryOfflineStore();
      await store.writeArt('cover', picture(1000), kept: true);
      await store.writeArt('a', picture(100));
      await store.writeArt('b', picture(100));

      await store.trimArt(100);

      expect(store.art.keys, ['cover', 'b']);
    });

    test('within the limit are all kept', () async {
      final store = MemoryOfflineStore();
      await store.writeArt('a', picture(100));
      await store.writeArt('b', picture(100));

      await store.trimArt(200);

      expect(store.art.keys, ['a', 'b']);
    });
  });

  test('says when each document was last written', () async {
    var now = DateTime.utc(2026, 11, 1);
    final store = MemoryOfflineStore(now: () => now);
    await store.writeDocument('album-a', {'version': 1});
    now = DateTime.utc(2026, 11, 5);
    await store.writeDocument('album-b', {'version': 1});
    await store.writeDocument('lyrics-c', {'none': true});
    await store.removeDocument('lyrics-c');

    expect(await store.documentDates(), {
      'album-a': DateTime.utc(2026, 11, 1),
      'album-b': DateTime.utc(2026, 11, 5),
    });

    now = DateTime.utc(2026, 11, 9);
    await store.writeDocument('album-a', {'version': 2});
    await store.removeAllBut((name) => name == 'album-a');
    expect(await store.documentDates(), {'album-a': DateTime.utc(2026, 11, 9)});
  });

  test('measures saved audio and parts', () async {
    final store = MemoryOfflineStore();
    await store.saveAudio('track-1', Stream.value([1, 2, 3]), extension: 'mp3');
    await store.writePart('track-2', 'r', Stream.value([1, 2]), append: false);

    expect(await store.audioSize(), 5);
    await store.removeTrack('track-1');
    expect(await store.audioSize(), 2);
  });

  test('removes a picture, kept for good or not', () async {
    final store = MemoryOfflineStore();
    await store.writeArt('kept', picture(1), kept: true);
    await store.writeArt('seen', picture(1));

    await store.removeArt('kept');
    await store.removeArt('seen');

    expect(store.art, isEmpty);
    expect(store.keptArt, isEmpty);
  });
}
