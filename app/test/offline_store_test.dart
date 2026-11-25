// The on-disk store, against a real temporary folder.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/offline/file_offline_store.dart';

void main() {
  late Directory root;
  late FileOfflineStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('modulo_offline_test');
    // The store's own folder does not exist yet, as on a first run.
    store = FileOfflineStore(Directory('${root.path}/offline'));
  });

  tearDown(() => root.delete(recursive: true));

  List<String> audioFiles() {
    final folder = Directory('${root.path}/offline/audio');
    if (!folder.existsSync()) return [];
    return [for (final entry in folder.listSync()) entry.uri.pathSegments.last]
      ..sort();
  }

  group('documents', () {
    test('are read back as they were written', () async {
      final document = {
        'items': [
          {'id': 'a', 'title': 'Ágætis byrjun', 'year': null},
        ],
      };

      await store.writeDocument('albums', document);

      expect(await store.readDocument('albums'), document);
    });

    test('are replaced by a later write', () async {
      await store.writeDocument('albums', {'version': 1});
      await store.writeDocument('albums', {'version': 2});

      expect(await store.readDocument('albums'), {'version': 2});
    });

    test('written twice at once are left as the later write', () async {
      // As when an album page asks for its album again while the first
      // answer is still being saved.
      await Future.wait([
        for (var version = 1; version <= 5; version++)
          store.writeDocument('album-a', {'version': version}),
      ]);

      expect(await store.readDocument('album-a'), {'version': 5});
      expect(
        Directory('${root.path}/offline/documents')
            .listSync()
            .map((entry) => entry.uri.pathSegments.last),
        ['album-a.json'],
      );
    });

    test('that were never written read as nothing', () async {
      expect(await store.readDocument('albums'), isNull);
    });

    test('that are damaged read as nothing rather than failing', () async {
      await store.writeDocument('albums', {'version': 1});
      File('${root.path}/offline/documents/albums.json')
          .writeAsStringSync('{"version": ');

      expect(await store.readDocument('albums'), isNull);
    });

    test('can have names that are not safe as file names', () async {
      await store.writeDocument('album-../../escape', {'ok': true});

      expect(await store.readDocument('album-../../escape'), {'ok': true});
      // Nothing was written outside the store's own folder.
      final names = [
        for (final entry in root.listSync())
          entry.path.split(Platform.pathSeparator).last,
      ];
      expect(names, ['offline']);
    });
  });

  group('audio', () {
    test('is saved to a file that can be played from', () async {
      final location = await store.saveAudio(
        'track-1',
        Stream.fromIterable([
          [1, 2, 3],
          [4, 5],
        ]),
        extension: 'flac',
      );

      expect(location.scheme, 'file');
      expect(File.fromUri(location).readAsBytesSync(), [1, 2, 3, 4, 5]);
      expect(audioFiles(), ['track-1.flac']);
      expect(await store.savedTracks(), {'track-1': location});
    });

    test('that fails part-way leaves nothing behind', () async {
      Stream<List<int>> broken() async* {
        yield [1, 2, 3];
        throw const SocketException('connection lost');
      }

      await expectLater(
        store.saveAudio('track-1', broken(), extension: 'flac'),
        throwsA(isA<SocketException>()),
      );

      expect(audioFiles(), isEmpty);
      expect(await store.savedTracks(), isEmpty);
    });

    test('saved again replaces the earlier file, whatever its kind', () async {
      await store.saveAudio('track-1', Stream.value([1]), extension: 'mp3');
      await store.saveAudio('track-1', Stream.value([2]), extension: 'flac');

      expect(audioFiles(), ['track-1.flac']);
    });

    test('can be removed one track at a time', () async {
      await store.saveAudio('track-1', Stream.value([1]), extension: 'flac');
      await store.saveAudio('track-10', Stream.value([2]), extension: 'flac');

      await store.removeTrack('track-1');

      // Not fooled by an ID that merely starts the same way.
      expect((await store.savedTracks()).keys, ['track-10']);
      // Removing what is not there is fine.
      await store.removeTrack('track-1');
    });

    test(
      'left half-downloaded is kept to finish, and is not yet saved',
      () async {
        await store.writePart(
          'track-2',
          'r1',
          Stream.value([1, 2]),
          append: false,
        );

        expect(await store.savedTracks(), isEmpty);
        expect(await store.partSize('track-2', 'r1'), 2);
        // Another rendition of it starts from nothing.
        expect(await store.partSize('track-2', 'r2'), 0);
      },
    );

    test('a part is continued, then becomes the saved audio', () async {
      await store.writePart(
        'track-1',
        'r1',
        Stream.value([1, 2]),
        append: false,
      );
      await store.writePart('track-1', 'r1', Stream.value([3]), append: true);

      final location = await store.completePart(
        'track-1',
        'r1',
        extension: 'flac',
      );

      expect(File.fromUri(location).readAsBytesSync(), [1, 2, 3]);
      expect(audioFiles(), ['track-1.flac']);
      expect(await store.partSize('track-1', 'r1'), 0);
    });

    test('what arrived before a broken connection is kept', () async {
      Stream<List<int>> broken() async* {
        yield [1, 2];
        throw const SocketException('gone');
      }

      await expectLater(
        store.writePart('track-1', 'r1', broken(), append: false),
        throwsA(isA<SocketException>()),
      );

      expect(await store.partSize('track-1', 'r1'), 2);
    });

    test(
      'better audio replaces what was saved only once it is whole',
      () async {
        await store.saveAudio('track-1', Stream.value([1]), extension: 'mp3');
        await store.writePart(
          'track-1',
          'flac',
          Stream.value([2]),
          append: false,
        );

        // Still the old file, playable meanwhile.
        expect(audioFiles(), ['track-1.mp3', 'track-1@flac.part']);
        await store.completePart('track-1', 'flac', extension: 'flac');
        expect(audioFiles(), ['track-1.flac']);
      },
    );

    test('a part goes when its track is removed', () async {
      await store.writePart('track-1', 'r1', Stream.value([1]), append: false);
      await store.removeTrack('track-1');
      expect(audioFiles(), isEmpty);
    });

    test('left by an earlier run is found, replaced and removed', () async {
      final folder = Directory('${root.path}/offline/audio')
        ..createSync(recursive: true);
      for (final name in [
        'track-1.mp3',
        'track-1@old.part',
        'track-10.flac',
        'track-2.flac',
        'track-3@r.part',
      ]) {
        File('${folder.path}/$name').writeAsBytesSync([1]);
      }
      final later = FileOfflineStore(Directory('${root.path}/offline'));

      expect((await later.savedTracks()).keys.toSet(), {
        'track-1',
        'track-10',
        'track-2',
      });
      await later.writePart('track-1', 'new', Stream.value([2]), append: false);
      expect(audioFiles(), contains('track-1.mp3'));
      expect(audioFiles(), isNot(contains('track-1@old.part')));
      await later.completePart('track-1', 'new', extension: 'flac');
      await later.removeTrack('track-2');
      await later.removeTrack('track-3');

      expect(audioFiles(), ['track-1.flac', 'track-10.flac']);
      expect((await later.savedTracks()).keys.toSet(), {'track-1', 'track-10'});
    });

    test('keeps IDs that are not safe as file names apart', () async {
      final location = await store.saveAudio(
        '../escape/id',
        Stream.value([7]),
        extension: 'flac',
      );

      expect((await store.savedTracks()).keys, ['../escape/id']);
      expect(File.fromUri(location).parent.path, endsWith('audio'));
      await store.removeTrack('../escape/id');
      expect(await store.savedTracks(), isEmpty);
    });
  });

  test('a picture written twice at once is left as the later', () async {
    await Future.wait([
      for (var byte = 1; byte <= 5; byte++)
        store.writeArt('cover', Uint8List.fromList([byte])),
    ]);

    expect(await store.readArt('cover'), [5]);
  });

  test('clearing removes documents and audio alike', () async {
    await store.writeDocument('albums', {'version': 1});
    await store.saveAudio('track-1', Stream.value([1]), extension: 'flac');

    await store.clear();

    expect(await store.readDocument('albums'), isNull);
    expect(await store.savedTracks(), isEmpty);
    // And it can be used again afterwards.
    await store.writeDocument('albums', {'version': 2});
    expect(await store.readDocument('albums'), {'version': 2});
    await store.saveAudio('track-2', Stream.value([2]), extension: 'flac');
    expect((await store.savedTracks()).keys, ['track-2']);
  });

  test('can remove all but the documents asked for, and audio', () async {
    await store.writeDocument('downloads', {'version': 1});
    await store.writeDocument('album-../a', {'version': 1});
    await store.writeDocument('recent-searches', {'version': 1});
    await store.saveAudio('track-1', Stream.value([1]), extension: 'flac');
    await store.writePart('track-2', 'r', Stream.value([2]), append: false);
    await store.writeArt('kept', Uint8List.fromList([1]), kept: true);
    await store.writeArt('seen', Uint8List.fromList([2]));

    await store.removeAllBut(
      (name) => name == 'downloads' || name.startsWith('album-'),
    );

    expect(await store.readDocument('downloads'), {'version': 1});
    expect(await store.readDocument('album-../a'), {'version': 1});
    expect(await store.readDocument('recent-searches'), isNull);
    expect((await store.savedTracks()).keys, ['track-1']);
    expect(await store.partSize('track-2', 'r'), 1);
    expect(await store.readArt('kept'), [1]);
    expect(await store.readArt('seen'), isNull);
  });

  test('says when each document was last written', () async {
    await store.writeDocument('album-../a', {'version': 1});
    await store.writeDocument('lyrics-b', {'none': true});
    final weekAgo = DateTime.now().subtract(const Duration(days: 7));
    await File(
      '${root.path}/offline/documents/${Uri.encodeComponent('lyrics-b')}.json',
    ).setLastModified(weekAgo);
    // A write cut short leaves its scratch file, which is no document.
    File('${root.path}/offline/documents/playlist-c.json.tmp')
        .writeAsStringSync('{');

    final dates = await store.documentDates();

    expect(dates.keys, unorderedEquals(['album-../a', 'lyrics-b']));
    expect(dates['lyrics-b']!.difference(weekAgo).inSeconds.abs(), lessThan(2));
    expect(
      DateTime.now().difference(dates['album-../a']!).inMinutes,
      lessThan(1),
    );
  });

  test('says no documents were written before any are', () async {
    expect(await store.documentDates(), isEmpty);
  });

  test('measures saved audio and parts, as they come and go', () async {
    expect(await store.audioSize(), 0);
    await store.saveAudio('track-1', Stream.value([1, 2, 3]), extension: 'mp3');
    await store.writePart('track-2', 'r', Stream.value([1, 2]), append: false);
    expect(await store.audioSize(), 5);

    // A part grows; saved audio replaced by better is measured afresh.
    await store.writePart('track-2', 'r', Stream.value([3]), append: true);
    await store.saveAudio(
      'track-1',
      Stream.value([1, 2, 3, 4, 5, 6]),
      extension: 'mp3',
    );
    expect(await store.audioSize(), 9);

    await store.completePart('track-2', 'r', extension: 'flac');
    await store.removeTrack('track-1');
    expect(await store.audioSize(), 3);
  });

  test('removes a picture, kept for good or not', () async {
    await store.writeArt('kept', Uint8List.fromList([1]), kept: true);
    await store.writeArt('seen', Uint8List.fromList([2]));
    await store.writeArt('other', Uint8List.fromList([3]), kept: true);

    await store.removeArt('kept');
    await store.removeArt('seen');
    await store.removeArt('never-there');

    expect(await store.readArt('kept'), isNull);
    expect(await store.readArt('seen'), isNull);
    expect(await store.artFile('kept'), isNull);
    expect(await store.readArt('other'), [3]);
  });
}
