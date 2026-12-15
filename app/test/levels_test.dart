// The levels the visualizer is drawn from: as the server sends them, of
// either kind, and as the app fetches them and keeps them.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

/// Paranoid Android's one rendition, in the recorded responses.
const _paranoidAndroidRendition = '01a1e33e-1a88-7148-9dac-88ed33a5a603';

/// Levels for the whole of Paranoid Android (6:24) that never rest, and
/// differ from one moment to the next.
final _song = levelsBytes(
  frames: 384000 ~/ 50,
  value: (frame, band) => 60 + (frame * 37 + band * 11) % 190,
);

/// Those of its first minute, as of a song still downloading.
final _firstMinute = levelsBytes(
  frames: 60000 ~/ 50,
  value: (frame, band) => 60 + (frame * 37 + band * 11) % 190,
);

ServerApi _api(FakeServer server) => ServerApi(
  baseUrl: _server,
  client: server.client,
  token: FakeServer.adminToken,
);

/// Just what levels need: the server and the device's store.
ProviderContainer _container(FakeServer server, OfflineStore store) {
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      offlineStoreProvider.overrideWithValue(store),
      serverApiProvider.overrideWithValue(_api(server)),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Lets requests and what follows from them finish, with no time passing.
Future<void> _settle(WidgetTester tester) async {
  for (var round = 0; round < 5; round++) {
    await tester.pump();
  }
}

void main() {
  group('levels as the server sends them', () {
    test('are read: bands, frame after frame, little-endian', () {
      final levels = Levels.fromBytes(
        levelsBytes(
          frames: 3,
          bands: 2,
          frameMs: 40,
          value: (frame, band) => frame * 10 + band,
        ),
      );

      expect((levels.bands, levels.frameMs, levels.frames), (2, 40, 3));
      expect(levels.at(0, 0), 0);
      expect(levels.at(2, 1), 21);
      // Silent before the song and after it.
      expect(levels.at(-1, 0), 0);
      expect(levels.at(3, 1), 0);
    });

    test('read their lengths in the right order of bytes', () {
      // 0x0132 milliseconds, 0x00010002 frames: wrong way round, both
      // would be far off.
      final levels = Levels.fromBytes(
        levelsBytes(frames: 0x00010002, bands: 1, frameMs: 0x0132),
      );

      expect(levels.frameMs, 306);
      expect(levels.frames, 65538);
    });

    test('are refused under another name', () {
      final bytes = levelsBytes(frames: 2)..[0] = 0x58;

      expect(() => Levels.fromBytes(bytes), throwsFormatException);
    });

    test('are refused in a format this app does not know', () {
      final bytes = levelsBytes(frames: 2)..[4] = 3;

      expect(() => Levels.fromBytes(bytes), throwsFormatException);
    });

    test('of the richer kind are read: each value from how far it is from '
        'the frame before', () {
      final bytes = richLevelsBytes(
        frames: 4,
        bands: 3,
        value: (frame, band) => const [
          [200, 10, 0],
          [190, 10, 255],
          [250, 0, 0],
          [250, 0, 1],
        ][frame][band],
      );
      // As sent: the first frame, then differences, wrapping.
      expect(bytes.sublist(12), [200, 10, 0, 246, 0, 255, 60, 246, 1, 0, 0, 1]);

      final levels = Levels.fromBytes(bytes);

      expect(levels.rich, isTrue);
      expect((levels.bands, levels.frameMs, levels.frames), (3, 20, 4));
      expect(levels.values, [200, 10, 0, 190, 10, 255, 250, 0, 0, 250, 0, 1]);
      expect(levels.at(2, 0), 250);
      expect(levels.at(4, 0), 0);
      // The other kind is not.
      expect(Levels.fromBytes(levelsBytes(frames: 2)).rich, isFalse);
    });

    test('of the richer kind know where each band is as good as silent', () {
      // Band 0 gets to 215 (-15 dBFS); band 1 only to 95 (-60); band 2 is
      // digital silence.
      final levels = Levels.fromBytes(
        richLevelsBytes(
          frames: 100,
          bands: 3,
          value: (frame, band) => const [215, 95, 0][band],
        ),
      );

      // 40 dB (107 steps) under how loud it gets; a quiet band counted as
      // no more than 15 dB (40 steps) under the loudest, and none as
      // quieter than -40 dBFS.
      expect(levels.floors, [215 - 107, 215 - 40 - 107, 215 - 40 - 107]);
    });

    test('are refused cut short, or with more than they say', () {
      final bytes = levelsBytes(frames: 4);

      expect(
        () => Levels.fromBytes(Uint8List.sublistView(bytes, 0, 8)),
        throwsFormatException,
      );
      expect(
        () =>
            Levels.fromBytes(Uint8List.sublistView(bytes, 0, bytes.length - 1)),
        throwsFormatException,
      );
      expect(
        () => Levels.fromBytes(Uint8List.fromList([...bytes, 0])),
        throwsFormatException,
      );
    });
  });

  group('the server', () {
    test('sends levels, of the rendition asked for', () async {
      final server = FakeServer()..levelsOf[paranoidAndroidTrackId] = _song;

      final bytes = await _api(server)
          .levels(paranoidAndroidTrackId, rendition: _paranoidAndroidRendition);

      expect(bytes, _song);
      expect(server.levelsRequests.single, (
        track: paranoidAndroidTrackId,
        rendition: _paranoidAndroidRendition,
      ));
      // In the richer format, which a server made before it does not know
      // and answers in its own.
      expect(server.levelsFormats, ['2']);
    });

    test('says when it is still working them out', () async {
      final server = FakeServer()..levelsPending.add(paranoidAndroidTrackId);

      await expectLater(
        _api(server).levels(paranoidAndroidTrackId),
        throwsA(isA<LevelsPendingException>()),
      );
    });

    test('sends those of what has arrived of a song still downloading, to '
        'draw from meanwhile, when they are asked for', () async {
      final server = FakeServer()
        ..levelsSoFar[paranoidAndroidTrackId] = _firstMinute;

      await expectLater(
        _api(server).levels(paranoidAndroidTrackId, soFar: true),
        throwsA(
          isA<LevelsPendingException>().having(
            (e) => e.soFar,
            'soFar',
            _firstMinute,
          ),
        ),
      );
      // Not when they are not: they are to be kept, say.
      await expectLater(
        _api(server).levels(paranoidAndroidTrackId),
        throwsA(
          isA<LevelsPendingException>().having((e) => e.soFar, 'soFar', isNull),
        ),
      );
      expect(server.levelsAskedSoFar, [true, false]);
    });

    test('says when there are none', () async {
      expect(await _api(FakeServer()).levels(paranoidAndroidTrackId), isNull);
    });

    test('says when there is no such track', () async {
      await expectLater(
        _api(FakeServer()).levels('no-such-track'),
        throwsA(
          isA<ServerException>().having((e) => e.code, 'code', 'not_found'),
        ),
      );
    });
  });

  group('the levels of what plays', () {
    const streamed = (track: paranoidAndroidTrackId, rendition: null);
    const saved = (
      track: paranoidAndroidTrackId,
      rendition: _paranoidAndroidRendition,
    );

    testWidgets('are asked for again while the server works them out', (
      tester,
    ) async {
      final server = FakeServer()..levelsPending.add(paranoidAndroidTrackId);
      final store = MemoryOfflineStore();
      final container = _container(server, store);
      final watching = container.listen(levelsProvider(streamed), (_, _) {});
      await _settle(tester);
      expect(watching.read().value, isNull);
      expect(server.levelsRequests, hasLength(1));

      await tester.pump(levelsRetry);
      await _settle(tester);
      expect(server.levelsRequests, hasLength(2));

      server.levelsPending.clear();
      server.levelsOf[paranoidAndroidTrackId] = _song;
      await tester.pump(levelsRetry);
      await _settle(tester);
      expect(watching.read().value?.frames, 384000 ~/ 50);

      // Nothing more to ask once they are here.
      await tester.pump(levelsRetry * 3);
      await _settle(tester);
      expect(server.levelsRequests, hasLength(3));
      // Streamed, so only kept in memory.
      expect(store.documents.keys, isNot(contains(startsWith('levels-'))));
      watching.close();
      container.dispose();
    });

    testWidgets('are drawn from what has arrived of a song still downloading, '
        'until all of them are there', (tester) async {
      final server = FakeServer()
        ..levelsSoFar[paranoidAndroidTrackId] = _firstMinute;
      final container = _container(server, MemoryOfflineStore());
      final watching = container.listen(levelsProvider(streamed), (_, _) {});
      await _settle(tester);
      expect(watching.read().value?.frames, 60000 ~/ 50);

      server.levelsSoFar.remove(paranoidAndroidTrackId);
      server.levelsOf[paranoidAndroidTrackId] = _song;
      await tester.pump(levelsRetry);
      await _settle(tester);
      expect(watching.read().value?.frames, 384000 ~/ 50);

      await tester.pump(levelsRetry * 3);
      await _settle(tester);
      expect(server.levelsAskedSoFar, [true, true]);
      watching.close();
      container.dispose();
    });

    testWidgets('kept with a download are all of them, never some', (
      tester,
    ) async {
      final server = FakeServer()
        ..levelsSoFar[paranoidAndroidTrackId] = _firstMinute;
      final store = MemoryOfflineStore();
      final container = _container(server, store);
      final library = container.read(levelsLibraryProvider);

      final kept = await library.keep(
        paranoidAndroidTrackId,
        _paranoidAndroidRendition,
      );

      expect(kept, isFalse);
      expect(server.levelsAskedSoFar, [false]);
      expect(store.documents, isEmpty);
      container.dispose();
    });

    testWidgets('are no longer asked for once nothing shows them', (
      tester,
    ) async {
      final server = FakeServer()..levelsPending.add(paranoidAndroidTrackId);
      final container = _container(server, MemoryOfflineStore());
      final watching = container.listen(levelsProvider(streamed), (_, _) {});
      await _settle(tester);
      expect(server.levelsRequests, hasLength(1));

      // Another track plays.
      watching.close();
      await _settle(tester);
      await tester.pump(levelsRetry * 3);
      await _settle(tester);

      expect(server.levelsRequests, hasLength(1));
      container.dispose();
    });

    testWidgets('of audio saved on the device are read from there, offline', (
      tester,
    ) async {
      final server = FakeServer()..unreachable = true;
      final store = MemoryOfflineStore();
      await store.writeDocument(
        LevelsLibrary.documentFor(_paranoidAndroidRendition),
        {'data': base64Encode(_song)},
      );
      final container = _container(server, store);
      final watching = container.listen(levelsProvider(saved), (_, _) {});
      await _settle(tester);

      expect(watching.read().value?.frames, 384000 ~/ 50);
      expect(server.levelsRequests, isEmpty);
      watching.close();
      container.dispose();
    });

    testWidgets('of the richer kind are kept packed, and read back', (
      tester,
    ) async {
      final rich = richLevelsBytes(
        frames: 384000 ~/ 20,
        value: (frame, band) => 100 + (frame * 37 + band * 11) % 120,
      );
      final server = FakeServer()..levelsOf[paranoidAndroidTrackId] = rich;
      final store = MemoryOfflineStore();
      final container = _container(server, store);
      final library = container.read(levelsLibraryProvider);

      final loaded = await library.load(saved, keep: () => true);

      expect(loaded!.rich, isTrue);
      final document = store
          .documents[LevelsLibrary.documentFor(_paranoidAndroidRendition)]!;
      expect(document['packed'], 'gzip');
      expect((document['data'] as String).length, lessThan(rich.length));
      // Read back as they were, without the server.
      server.unreachable = true;
      final kept = await library.saved(_paranoidAndroidRendition);
      expect(kept!.rich, isTrue);
      expect(kept.values, loaded.values);
      container.dispose();
    });

    testWidgets('kept from a server made before the richer kind are drawn '
        'from at once, and bettered once the server has richer ones', (
      tester,
    ) async {
      final rich = richLevelsBytes(frames: 384000 ~/ 20);
      // It is measuring the song again, as it does when asked.
      final server = FakeServer()..levelsPending.add(paranoidAndroidTrackId);
      final store = MemoryOfflineStore();
      final name = LevelsLibrary.documentFor(_paranoidAndroidRendition);
      await store.writeDocument(name, {'data': base64Encode(_song)});
      final container = _container(server, store);
      final watching = container.listen(levelsProvider(saved), (_, _) {});
      await _settle(tester);

      // What is kept, while the server is asked.
      expect(watching.read().value?.rich, isFalse);
      expect(server.levelsRequests, hasLength(1));

      server.levelsPending.clear();
      server.levelsOf[paranoidAndroidTrackId] = rich;
      await tester.pump(levelsRetry);
      await _settle(tester);

      expect(server.levelsRequests, hasLength(2));
      expect(watching.read().value?.rich, isTrue);
      expect(store.documents[name]!['packed'], 'gzip');
      // And not asked again.
      await tester.pump(levelsRetry * 3);
      await _settle(tester);
      expect(server.levelsRequests, hasLength(2));
      watching.close();
      container.dispose();
    });

    testWidgets('kept from before stay as they are with a server that has '
        'none richer, which is asked once', (tester) async {
      final server = FakeServer()..levelsOf[paranoidAndroidTrackId] = _song;
      final store = MemoryOfflineStore();
      final name = LevelsLibrary.documentFor(_paranoidAndroidRendition);
      await store.writeDocument(name, {'data': base64Encode(_song)});
      final container = _container(server, store);
      final library = container.read(levelsLibraryProvider);

      expect((await library.load(saved))!.rich, isFalse);
      await _settle(tester);
      expect((await library.load(saved))!.rich, isFalse);
      await _settle(tester);

      expect(server.levelsRequests, hasLength(1));
      expect(store.documents[name], {'data': base64Encode(_song)});
      container.dispose();
    });

    testWidgets('are left for later when the server cannot be reached', (
      tester,
    ) async {
      final server = FakeServer()..unreachable = true;
      final container = _container(server, MemoryOfflineStore());
      final watching = container.listen(levelsProvider(saved), (_, _) {});
      await _settle(tester);

      expect(watching.read().value, isNull);
      expect(watching.read().hasError, isFalse);
      watching.close();
      container.dispose();
    });
  });
}
