// Songs kept ahead of playing, in the on-disk store, against a real
// temporary folder: apart from downloads, and gone with what goes on
// signing out.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/offline/file_offline_store.dart';

void main() {
  late Directory root;
  late FileOfflineStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('modulo_kept_songs_test');
    store = FileOfflineStore(Directory('${root.path}/offline'));
  });

  tearDown(() => root.delete(recursive: true));

  test('are kept apart from downloads, and listed with their size', () async {
    final location = await store.cacheAudio(
      'track/1',
      Stream.fromIterable([
        [1, 2, 3],
        [4, 5],
      ]),
      extension: 'opus',
    );

    expect(File.fromUri(location).readAsBytesSync(), [1, 2, 3, 4, 5]);
    final kept = await store.cachedAudio();
    expect(kept.keys, ['track/1']);
    expect(kept['track/1']!.size, 5);
    expect(kept['track/1']!.location, location);
    // No download, and no room a download counts.
    expect(await store.savedTracks(), isEmpty);
    expect(await store.audioSize(), 0);

    // Kept again, it replaces what was.
    await store.cacheAudio('track/1', Stream.value([9]), extension: 'ogg');
    expect((await store.cachedAudio())['track/1']!.size, 1);

    await store.removeCachedAudio('track/1');
    expect(await store.cachedAudio(), isEmpty);
  });

  test('one cut off part way is not kept', () async {
    final bytes = StreamController<List<int>>();
    final keeping = store.cacheAudio('cut', bytes.stream, extension: 'opus');
    bytes
      ..add([1, 2, 3])
      ..addError(const SocketException('Connection reset'));
    unawaited(bytes.close());

    await expectLater(keeping, throwsA(isA<SocketException>()));
    expect(await store.cachedAudio(), isEmpty);
  });

  test('go with what goes on signing out, and downloads stay', () async {
    await store.saveAudio('saved', Stream.value([1]), extension: 'flac');
    await store.cacheAudio('kept', Stream.value([2]), extension: 'opus');

    await store.removeAllBut((_) => true);

    expect(await store.cachedAudio(), isEmpty);
    expect((await store.savedTracks()).keys, ['saved']);
  });

  test('go when everything does', () async {
    await store.cacheAudio('kept', Stream.value([2]), extension: 'opus');

    await store.clear();

    expect(await store.cachedAudio(), isEmpty);
  });
}
