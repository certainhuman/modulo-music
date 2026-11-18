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
}
