// A download has all a song needs to play and show offline as it does
// online, not its audio alone: what the server says of the audio (how loud
// it is), the levels the bars and the silences go by, the lyrics with their
// timings, the covers at the sizes the players show, and the artist's photo.
// What the server did not have yet when the song was downloaded is filled
// in once it has, the next time the app finds the server.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

/// "Paranoid Android", the one playable track of "OK Computer", and its
/// one rendition; Radiohead's MusicBrainz ID.
const _track = paranoidAndroidTrackId;
const _rendition = '01a1e33e-1a88-7148-9dac-88ed33a5a603';
const _radiohead = 'a74b1b7f-71a5-4011-9441-d0b5e4122711';

const _lyrics = {
  'lines': [
    {
      'time_ms': 1000,
      'text': 'An invented line',
      'words': [
        {'time_ms': 1000, 'text': 'An'},
        {'time_ms': 1400, 'text': 'invented'},
        {'time_ms': 2000, 'text': 'line'},
      ],
    },
  ],
  'plain': 'An invented line',
  'instrumental': false,
  'source': 'lrclib',
};

void main() {
  late FakeServer server;
  late MemoryOfflineStore store;
  late SharedPreferences preferences;
  late FakeEngine engine;
  late ProviderContainer container;

  /// A fresh run of the app over the same server, preferences and saved
  /// data, signed in as the administrator.
  Future<ProviderContainer> startApp() async {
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
        playbackEngineProvider.overrideWithValue(engine),
        systemMediaSessionProvider.overrideWithValue(FakeSystemMediaSession()),
      ],
    );
    addTearDown(container.dispose);
    container.listen(sessionProvider, (_, _) {});
    await container.read(sessionProvider.future);
    // As the app's shell does, whatever page is open.
    container.listen(downloadsProvider, (_, _) {});
    return container;
  }

  /// Lets queued work, such as a download, run to completion.
  Future<void> settle() async {
    for (var round = 0; round < 100; round++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  setUp(() async {
    server = FakeServer()
      ..pictures['album:$okComputerAlbumId'] = Uint8List.fromList([1, 2, 3])
      ..pictures['artist:$_radiohead'] = Uint8List.fromList([4, 5, 6])
      ..levelsOf[_track] = levelsBytes(frames: 4)
      ..lyricsOf[_track] = _lyrics;
    store = MemoryOfflineStore();
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    engine = FakeEngine();
    container = await startApp();
    await settle();
  });

  DownloadsState downloads() => container.read(downloadsProvider);
  Downloads downloader() => container.read(downloadsProvider.notifier);

  Future<void> downloadOkComputer() async {
    final album = await container
        .read(libraryRepositoryProvider)
        .album(okComputerAlbumId);
    await downloader().keepAlbum(album);
    await settle();
    expect(downloads().isSaved(_track), isTrue);
  }

  bool keptArt(String key) =>
      store.art.containsKey(key) && store.keptArt.contains(key);

  Future<bool> levelsKept() async =>
      await store.readDocument(LevelsLibrary.documentFor(_rendition)) != null;

  Future<Json?> lyricsKept() =>
      store.readDocument(LibraryRepository.lyricsDocument(_track));

  test('a song downloaded keeps its cover at every size the players show, '
      'and its artist\'s photo', () async {
    await downloadOkComputer();

    // Lists, the player bar and the system's controls; the full player.
    expect(keptArt('album-$okComputerAlbumId-500'), isTrue);
    expect(keptArt('album-$okComputerAlbumId-1200'), isTrue);
    // The side panel's "About the artist".
    expect(keptArt('artist-$_radiohead-250'), isTrue);
  });

  test('and its levels, and its lyrics with their word timings', () async {
    await downloadOkComputer();

    expect(await levelsKept(), isTrue);
    final lyrics = Lyrics.fromJson((await lyricsKept())!);
    expect(lyrics.lines!.single.words, hasLength(3));
  });

  test('and goes with all of it when removed', () async {
    await downloadOkComputer();

    await downloader().removeAlbum(okComputerAlbumId);
    await settle();

    expect(
      store.art.keys.where((key) => key.contains(okComputerAlbumId)),
      isEmpty,
    );
    expect(store.keptArt, isEmpty);
    expect(await levelsKept(), isFalse);
    expect(await lyricsKept(), isNull);
  });

  test('levels the server was still working out are kept once it has '
      'them', () async {
    server.levelsPending.add(_track);
    await downloadOkComputer();
    expect(await levelsKept(), isFalse);

    server.levelsPending.clear();
    container = await startApp();
    await settle();

    expect(await levelsKept(), isTrue);
  });

  test('lyrics that could not be looked up are kept once they can', () async {
    server.lyricsUnavailable = true;
    await downloadOkComputer();
    expect(await lyricsKept(), isNull);

    server.lyricsUnavailable = false;
    // Found again after being without it.
    container.read(onlineProvider.notifier).set(online: false);
    container.read(onlineProvider.notifier).set(online: true);
    await settle();

    expect(await lyricsKept(), isNotNull);
  });

  test(
    'how loud it is, measured after it was downloaded, is kept too',
    () async {
      await downloadOkComputer();
      expect(downloads().savedRendition(_track)?.loudnessLufs, isNull);

      server.loudnessOf[_rendition] = (lufs: -8, peak: -0.5);
      container = await startApp();
      await settle();

      final saved = downloads().savedRendition(_track);
      expect(saved?.loudnessLufs, -8);
      expect(saved?.truePeakDbtp, -0.5);
      // And with the downloads, for the next run.
      container = await startApp();
      await settle();
      expect(downloads().savedRendition(_track)?.loudnessLufs, -8);
    },
  );

  test('offline, the player levels it by that, though the queue has it as '
      'it was before it was measured', () async {
    // Queued before it was measured: the queue keeps the song as it was.
    final before = await container
        .read(libraryRepositoryProvider)
        .album(okComputerAlbumId);
    await downloader().keepAlbum(before);
    await settle();
    server.loudnessOf[_rendition] = (lufs: -8, peak: -0.5);
    container = await startApp();
    await settle();

    container.read(onlineProvider.notifier).set(online: false);
    await container
        .read(playbackProvider.notifier)
        .playAlbum(before, startTrackId: _track);
    await settle();

    // At the standard -18 LUFS: 10 dB down, not the 6 dB assumed of audio
    // not measured.
    expect(engine.gain, closeTo(-10, 0.001));
  });

  test('downloads made before all this was kept are filled in', () async {
    await downloadOkComputer();
    // As an older version left them: audio, the 500 cover, nothing else.
    final document = (await store.readDocument('downloads'))!;
    await store.writeDocument(
      'downloads',
      jsonDecode(
        jsonEncode(
          {...document}
            ..remove('about')
            ..remove('whole')
            ..remove('photos'),
        ),
      ) as Json,
    );
    await store.removeArt('album-$okComputerAlbumId-1200');
    await store.removeArt('artist-$_radiohead-250');
    await container.read(levelsLibraryProvider).forget(_rendition);
    await store.removeDocument(LibraryRepository.lyricsDocument(_track));
    server.loudnessOf[_rendition] = (lufs: -8, peak: -0.5);

    container = await startApp();
    await settle();

    expect(downloads().savedRendition(_track)?.loudnessLufs, -8);
    expect(await levelsKept(), isTrue);
    expect(await lyricsKept(), isNotNull);
    expect(keptArt('album-$okComputerAlbumId-1200'), isTrue);
    expect(keptArt('artist-$_radiohead-250'), isTrue);
  });

  test('what is whole is not asked for again', () async {
    server.loudnessOf[_rendition] = (lufs: -8, peak: -0.5);
    await downloadOkComputer();
    server.requests.clear();

    container = await startApp();
    await settle();

    expect(
      server.requests.where(
        (url) =>
            url.path.contains('/tracks/$_track') ||
            url.path.contains('/art') ||
            url.path.endsWith('/levels'),
      ),
      isEmpty,
    );
  });
}
