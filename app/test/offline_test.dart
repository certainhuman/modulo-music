// The library's fallback to saved data, and downloading audio, without the
// screens: providers wired to the fake server and an in-memory store.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

/// The one track of the "Fixtures" album, and the one playable track of
/// "OK Computer", in the recorded responses.
const _nightDrive = '01a1e33e-1a8a-70e4-b070-701d3eb10a97';
const _paranoidAndroid = '01a1e33e-1a88-7148-9dac-88ec77e87e56';
const _nightDriveAlac = '01a1e33e-1a8a-70e4-b070-701ebf944919';
const _nightDriveMp3 = '01a1e33e-1a8c-706e-865b-2193bb41f9d1';

/// Lets requests through to the network, as they go outside tests.
class _RealNetwork extends HttpOverrides {}

void main() {
  late FakeServer server;
  late MemoryOfflineStore store;
  late ProviderContainer container;

  /// A fresh run of the app over the same server and the same saved data.
  Future<ProviderContainer> startApp() async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        serverUrlProvider.overrideWithBuild((ref, notifier) => _server),
        httpClientProvider.overrideWithValue(server.client),
        offlineStoreProvider.overrideWithValue(store),
        tokenStoreProvider.overrideWithValue(
          MemoryTokenStore({_server: FakeServer.adminToken}),
        ),
      ],
    );
    addTearDown(container.dispose);
    // As in the app, nothing else happens until the sign-in is restored.
    container.listen(sessionProvider, (_, _) {});
    await container.read(sessionProvider.future);
    return container;
  }

  setUp(() async {
    server = FakeServer();
    store = MemoryOfflineStore();
    container = await startApp();
  });

  /// Lets queued work, such as a download, run to completion.
  Future<void> settle() async {
    for (var round = 0; round < 50; round++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  DownloadsState downloads() => container.read(downloadsProvider);
  Downloads downloader() => container.read(downloadsProvider.notifier);
  bool online() => container.read(onlineProvider);
  LibraryRepository library() => container.read(libraryRepositoryProvider);

  group('the library', () {
    test('saves what the server says as it goes', () async {
      final albums = await library().albums();
      await library().album(okComputerAlbumId);

      expect(albums.map((album) => album.title), ['Fixtures', 'OK Computer']);
      expect(store.documents.keys, {'me-albums', 'album-$okComputerAlbumId'});
      expect(online(), isTrue);
    });

    test(
      'falls back to what is saved when the server is unreachable',
      () async {
        await library().albums();
        await library().album(okComputerAlbumId);
        server.unreachable = true;

        final albums = await library().albums();
        final album = await library().album(okComputerAlbumId);

        expect(albums.map((album) => album.title), ['Fixtures', 'OK Computer']);
        expect(album.tracks, hasLength(12));
        expect(online(), isFalse);
      },
    );

    test('has nothing to fall back to for what was never looked at', () async {
      await library().albums();
      server.unreachable = true;

      await expectLater(
        library().album(okComputerAlbumId),
        throwsA(isA<ServerUnreachableException>()),
      );
      expect(online(), isFalse);
    });

    test('offline, answers from what is saved without asking', () async {
      await library().albums();
      server.unreachable = true;
      await library().albums();
      expect(online(), isFalse);

      // Finding the server again is the connection monitor's to do: until
      // then nothing waits on it.
      server.unreachable = false;
      final asked = server.requests.length;
      final albums = await library().albums();

      expect(albums.map((album) => album.title), ['Fixtures', 'OK Computer']);
      expect(server.requests, hasLength(asked));
      expect(online(), isFalse);

      container.read(onlineProvider.notifier).set(online: true);
      await library().albums();
      expect(server.requests, hasLength(asked + 1));
    });

    test('does not paper over failures other than being unreachable', () async {
      await library().albums();
      // Signed out elsewhere: the saved copy must not hide that.
      server.sessions.clear();

      await expectLater(library().albums(), throwsA(isA<SignedOutException>()));
    });

    test('treats a real refused connection as unreachable', () async {
      // Bind a port and close it again, so nothing is listening there.
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();

      // Flutter's test setup answers every request itself with "400". This
      // one has to go out for real.
      await HttpOverrides.runWithHttpOverrides(() async {
        final client = http.Client();
        addTearDown(client.close);
        final api = ServerApi(
          baseUrl: Uri.parse('http://127.0.0.1:$port'),
          client: client,
        );

        await expectLater(
          api.health(),
          throwsA(isA<ServerUnreachableException>()),
        );
      }, _RealNetwork());
    });
  });

  group('downloads', () {
    late AlbumDetail fixtures;
    late AlbumDetail okComputer;

    setUp(() async {
      fixtures = await library().album(fixturesAlbumId);
      okComputer = await library().album(okComputerAlbumId);
      // Create the downloads and let them read the (empty) store.
      downloads();
      await settle();
    });

    test('save the audio of an album, asking as the signed-in user', () async {
      await downloader().keepAlbum(fixtures);
      await settle();

      expect(store.audio[_nightDrive], FakeServer.audioOf(_nightDrive));
      // Named after what is in it: the best rendition, ALAC.
      expect(downloads().saved[_nightDrive].toString(), endsWith('.m4a'));
      expect(downloads().renditions[_nightDrive], _nightDriveAlac);
      expect(downloads().active, isNull);
      final status = downloads().album(fixturesAlbumId);
      expect((status.wanted, status.saved), (1, 1));
      expect(status.isComplete, isTrue);
      expect(status.inProgress, isFalse);
      // Refused without a token, so the download must have carried one.
      expect(server.audioRequests, [_nightDrive]);
    });

    test('say what is saved apart from how a download comes along', () async {
      final states = <DownloadsState>[];
      final saved = <SavedAudio>[];
      container
        ..listen(downloadsProvider, (_, next) => states.add(next))
        ..listen(
          downloadsProvider.select((downloads) => downloads.savedAudio),
          (_, next) => saved.add(next),
        );

      await downloader().keepAlbum(fixtures);
      await settle();

      expect(states.where((state) => state.active != null), isNotEmpty);
      // The album asked for, then its track saved, and nothing between.
      expect(saved, hasLength(2));
      expect(saved.first.hasAnyOf(fixturesAlbumId), isFalse);
      expect(saved.last.hasAllOf(fixturesAlbumId), isTrue);
      expect(saved.last.isSaved(_nightDrive), isTrue);
    });

    test('only fetch the tracks the server has audio for', () async {
      await downloader().keepAlbum(okComputer);
      await settle();

      // Twelve tracks, one with audio.
      expect(server.audioRequests, [_paranoidAndroid]);
      expect(downloads().album(okComputerAlbumId).isComplete, isTrue);
    });

    test('are remembered by the next run of the app', () async {
      await downloader().keepAlbum(fixtures);
      await settle();

      final nextRun = await startApp();
      nextRun.read(downloadsProvider);
      await settle();

      final status = nextRun.read(downloadsProvider).album(fixturesAlbumId);
      expect(status.isComplete, isTrue);
      expect(nextRun.read(downloadsProvider).isSaved(_nightDrive), isTrue);
    });

    test('are not fetched twice', () async {
      await downloader().keepAlbum(fixtures);
      await settle();
      await downloader().keepAlbum(fixtures);
      await settle();

      expect(server.audioRequests, hasLength(1));
    });

    test('that the server refuses are reported, and can be retried', () async {
      server.audioFailure = 500;
      await downloader().keepAlbum(fixtures);
      await settle();

      var status = downloads().album(fixturesAlbumId);
      expect(
        (status.saved, status.failed, status.inProgress),
        (0, true, false),
      );
      expect(status.isWanted, isTrue);
      expect(store.audio, isEmpty);

      server.audioFailure = null;
      await downloader().keepAlbum(fixtures);
      await settle();

      status = downloads().album(fixturesAlbumId);
      expect((status.isComplete, status.failed), (true, false));
    });

    test('wait while the server is unreachable, then carry on', () async {
      server.unreachable = true;
      await downloader().keepAlbum(fixtures);
      await downloader().keepAlbum(okComputer);
      await settle();

      // The first attempt is enough to know; the rest wait their turn.
      expect(server.audioRequests, isEmpty);
      expect(downloads().paused, isTrue);
      expect(online(), isFalse);
      expect(downloads().failed, isEmpty);
      expect(
        [for (final job in downloads().waiting) job.trackId],
        [_nightDrive, _paranoidAndroid],
      );
      expect(downloads().album(fixturesAlbumId).paused, isTrue);

      server.unreachable = false;
      container.read(onlineProvider.notifier).set(online: true);
      await settle();

      expect(downloads().paused, isFalse);
      expect(downloads().album(fixturesAlbumId).isComplete, isTrue);
      expect(downloads().album(okComputerAlbumId).isComplete, isTrue);
    });

    test('carry on from where a broken connection left them', () async {
      // Half of the file arrived before the connection broke.
      final audio = FakeServer.audioOf(_nightDrive);
      await store.writePart(
        _nightDrive,
        _nightDriveAlac,
        Stream.value(audio.sublist(0, 800)),
        append: false,
      );

      await downloader().keepAlbum(fixtures);
      await settle();

      expect(server.ranges, [800]);
      expect(store.audio[_nightDrive], audio);
    });

    test('a queue left by a closed app is taken up by the next run', () async {
      server.unreachable = true;
      await downloader().keepAlbum(fixtures);
      await settle();

      server.unreachable = false;
      final nextRun = await startApp();
      nextRun.read(downloadsProvider);
      await settle();

      expect(nextRun.read(downloadsProvider).isSaved(_nightDrive), isTrue);
    });

    test('a rendition that went is replaced by the best there is', () async {
      server.goneRenditions.add(_nightDriveAlac);
      await downloader().keepAlbum(fixtures);
      await settle();

      // Looked the track up again, and took what is best now.
      expect(downloads().renditions[_nightDrive], _nightDriveMp3);
      expect(downloads().failed, isEmpty);
      expect(server.audioRequests, [_nightDrive, _nightDrive]);
    });

    test('better audio is fetched to replace what was saved', () async {
      // Saved when the MP3 was all the server had.
      final mp3Only = AlbumDetail(
        album: fixtures.album,
        tracks: [
          for (final entry in fixtures.tracks)
            AlbumTrack(
              disc: entry.disc,
              position: entry.position,
              track: Track(
                id: entry.track.id,
                title: entry.track.title,
                artists: entry.track.artists,
                renditions: entry.track.renditions.sublist(1),
              ),
            ),
        ],
      );
      await downloader().keepAlbum(mp3Only);
      await settle();
      expect(downloads().renditions[_nightDrive], isNot(_nightDriveAlac));

      await downloader().checkForNewer(fixtures);
      await settle();

      expect(downloads().renditions[_nightDrive], _nightDriveAlac);
      expect(downloads().saved[_nightDrive].toString(), endsWith('.m4a'));
      // Asked for twice in all: once for each rendition.
      expect(server.audioRequests, [_nightDrive, _nightDrive]);
    });

    group('keep the levels of the audio for the bars behind the player', () {
      Levels? savedLevels(String rendition) {
        final document = store.documents[LevelsLibrary.documentFor(rendition)];
        return document == null
            ? null
            : Levels.fromBytes(base64Decode(document['data'] as String));
      }

      test('as they save it', () async {
        server.levelsOf[_nightDrive] = levelsBytes(frames: 20);
        await downloader().keepAlbum(fixtures);
        await settle();

        expect(savedLevels(_nightDriveAlac)?.frames, 20);
        expect(server.levelsRequests, [
          (track: _nightDrive, rendition: _nightDriveAlac),
        ]);
      });

      test('later, when the server was still working them out', () async {
        server.levelsPending.add(_nightDrive);
        await downloader().keepAlbum(fixtures);
        await settle();
        expect(savedLevels(_nightDriveAlac), isNull);
        expect(downloads().isSaved(_nightDrive), isTrue);

        // The next time it plays, online.
        server
          ..levelsPending.clear()
          ..levelsOf[_nightDrive] = levelsBytes(frames: 20);
        const key = (track: _nightDrive, rendition: _nightDriveAlac);
        final watching = container.listen(levelsProvider(key), (_, _) {});
        await settle();

        expect(watching.read().value?.frames, 20);
        expect(savedLevels(_nightDriveAlac)?.frames, 20);
        watching.close();
      });

      test('of better audio in place of the old', () async {
        server.levelsOf[_nightDrive] = levelsBytes(frames: 20);
        final mp3Only = AlbumDetail(
          album: fixtures.album,
          tracks: [
            for (final entry in fixtures.tracks)
              AlbumTrack(
                disc: entry.disc,
                position: entry.position,
                track: Track(
                  id: entry.track.id,
                  title: entry.track.title,
                  artists: entry.track.artists,
                  renditions: entry.track.renditions.sublist(1),
                ),
              ),
          ],
        );
        await downloader().keepAlbum(mp3Only);
        await settle();
        expect(savedLevels(_nightDriveMp3), isNotNull);

        await downloader().checkForNewer(fixtures);
        await settle();

        expect(downloads().renditions[_nightDrive], _nightDriveAlac);
        expect(savedLevels(_nightDriveAlac), isNotNull);
        expect(savedLevels(_nightDriveMp3), isNull);
      });

      test('and forget them with the audio', () async {
        server.levelsOf[_nightDrive] = levelsBytes(frames: 20);
        await downloader().keepAlbum(fixtures);
        await settle();
        expect(savedLevels(_nightDriveAlac), isNotNull);

        await downloader().removeAlbum(fixturesAlbumId);

        expect(savedLevels(_nightDriveAlac), isNull);
      });

      test('but not of songs that only stream', () async {
        server.levelsOf[_paranoidAndroid] = levelsBytes(frames: 20);
        const key = (track: _paranoidAndroid, rendition: null);
        final watching = container.listen(levelsProvider(key), (_, _) {});
        await settle();

        expect(watching.read().value?.frames, 20);
        expect(store.documents.keys, isNot(contains(startsWith('levels-'))));
        watching.close();
      });
    });

    test('can be removed, freeing the audio', () async {
      await downloader().keepAlbum(fixtures);
      await downloader().keepAlbum(okComputer);
      await settle();

      await downloader().removeAlbum(fixturesAlbumId);

      expect(store.audio.keys, [_paranoidAndroid]);
      expect(downloads().album(fixturesAlbumId).isWanted, isFalse);
      expect(downloads().album(okComputerAlbumId).isComplete, isTrue);

      await downloader().removeAll();
      expect(store.audio, isEmpty);
      expect(downloads().wanted, isEmpty);
    });

    test('keep a track that another saved album also has', () async {
      // The same recording on a second album.
      final compilation = AlbumDetail(
        album: const Album(id: 'compilation', title: 'Best Of', artists: []),
        tracks: fixtures.tracks,
      );
      await downloader().keepAlbum(fixtures);
      await downloader().keepAlbum(compilation);
      await settle();
      expect(server.audioRequests, hasLength(1));

      await downloader().removeAlbum(fixturesAlbumId);

      expect(store.audio.keys, [_nightDrive]);
      expect(downloads().album('compilation').isComplete, isTrue);

      await downloader().removeAlbum('compilation');
      expect(store.audio, isEmpty);
    });
  });
}
