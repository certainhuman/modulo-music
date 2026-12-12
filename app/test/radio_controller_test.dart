// Radio in the play queue: a station built around something plays it and
// songs like it, asks for more as the queue runs low, and stops when
// something else plays. And autoplay: songs like the last of those chosen
// follow them as soon as something plays.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

Track _track(String id) => Track(
  id: id,
  title: 'Track $id',
  artists: const [],
  duration: const Duration(minutes: 3),
  renditions: const [Rendition(id: 'r', codec: 'flac', lossless: true)],
);

final _album = AlbumDetail(
  album: const Album(id: 'album', title: 'Album', artists: []),
  tracks: [
    for (final (at, id) in ['a', 'b', 'c'].indexed)
      AlbumTrack(disc: 1, position: at + 1, track: _track(id)),
  ],
);

/// A song radio found, not in the catalog: streamed by its recording.
Map<String, dynamic> _upcoming(String recording) => {
  'kind': 'upcoming',
  'musicbrainz_id': recording,
  'title': 'Song $recording',
  'artist': 'Someone',
  'artists': const <Object>[],
  'duration_ms': 180000,
  'album': null,
};

void main() {
  late FakeEngine engine;
  late ProviderContainer container;
  late FakeServer server;

  PlaybackState state() => container.read(playbackProvider);
  PlaybackController controller() => container.read(playbackProvider.notifier);
  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  List<String> queued() => [
    for (final item in state().queue) item.recording ?? item.track.id,
  ];

  late SharedPreferences preferences;

  /// The app's providers, as playing needs them, against the fake server.
  ProviderContainer newContainer() => ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      playbackEngineProvider.overrideWithValue(engine),
      systemMediaSessionProvider.overrideWithValue(FakeSystemMediaSession()),
      offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
      serverUrlProvider.overrideWithBuild(
        (ref, notifier) => Uri.parse('http://server.test:4650'),
      ),
      serverApiProvider.overrideWithValue(
        ServerApi(
          baseUrl: Uri.parse('http://server.test:4650'),
          client: server.client,
          token: 'abc123',
        ),
      ),
    ],
  );

  setUp(() async {
    engine = FakeEngine();
    server = FakeServer()
      ..sessions['abc123'] = 'admin'
      ..streamingAvailable = true;
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    container = newContainer();
    addTearDown(container.dispose);
    container.listen(playbackProvider, (_, _) {});
    // Knowing the server can stream, as the app does once it has asked.
    container.listen(canStreamProvider, (_, _) {});
    await container.read(capabilitiesProvider.future);
  });

  group('a station', () {
    test('plays what it is built around, then songs like it', () async {
      await controller().startRadio(
        const TrackSeed('a'),
        title: 'Track a',
        first: QueueItem(track: _track('a'), albumTitle: 'Album'),
      );

      expect(state().radio?.title, 'Track a');
      expect(queued().first, 'a');
      expect(queued().length, 4);
      final request = server.radioRequests.single;
      expect(request['seed'], {'kind': 'track', 'id': 'a'});
      expect(request['exclude'], ['a']);
      // Radio's songs say so, so the server keeps no copy of each.
      final urls = engine.queue.map((url) => url.toString()).toList();
      expect(urls.first, isNot(contains('radio')));
      expect(urls.skip(1), everyElement(contains('radio=true')));
      expect(urls.last, contains('/api/v1/listen/'));
    });

    test('started before anything asked whether the server streams', () async {
      final fresh = newContainer();
      addTearDown(fresh.dispose);
      fresh.listen(playbackProvider, (_, _) {});
      expect(fresh.read(canStreamProvider), isFalse);

      await fresh
          .read(playbackProvider.notifier)
          .startRadio(const ArtistSeed(catalogId: 'x'), title: 'X');

      final queue = fresh.read(playbackProvider).queue;
      expect(queue.where((item) => item.isUpcoming), hasLength(2));
    });

    test('built on the song playing, it plays on and follows it', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      engine.calls.clear();

      await controller().startRadio(
        const TrackSeed('a'),
        title: 'Track a',
        first: state().current,
      );

      expect(engine.calls.where((call) => call.startsWith('open')), isEmpty);
      expect(queued().first, 'a');
      expect(queued(), isNot(contains('b')));
      expect(state().radio, isNotNull);
    });

    test('a song from a search starts once it is added', () async {
      const recording = '06b3d902-e913-4ba5-bc65-d1f77c43ed3e';
      await controller().startRadio(
        const RecordingSeed(recording),
        title: 'Karma Police',
        first: QueueItem.upcoming(
          const Upcoming(
            musicbrainzId: recording,
            title: 'Karma Police',
            artist: 'Pierce the Veil',
          ),
          albumTitle: '',
        ),
      );
      await settle();

      expect(server.readyChecks, contains(recording));
      expect(state().current?.isUpcoming, isFalse);
      expect(state().current?.track.id, 'listened-$recording');
    });

    test('asks for more as the queue runs low, once at a time', () async {
      server.radioItems = [for (var i = 0; i < 5; i++) _upcoming('r$i')];
      await controller().startRadio(
        const ArtistSeed(catalogId: 'x'),
        title: 'X',
      );
      expect(server.radioRequests, hasLength(1));

      server.radioItems = [for (var i = 5; i < 10; i++) _upcoming('r$i')];
      // Three left up next: more are asked for.
      engine.jump(1);
      await settle();
      engine.jump(2);
      await settle();
      expect(server.radioRequests, hasLength(2));
      expect(queued(), containsAllInOrder(['r0', 'r4', 'r5', 'r9']));
      // What was queued is not asked for again.
      expect(server.radioRequests.last['exclude'], containsAll(['r0', 'r4']));
    });

    test(
      'an answer that comes after something else plays is dropped',
      () async {
        // Autoplay would follow it at once.
        await container.read(autoplayProvider.notifier).set(false);
        server.radioItems = [for (var i = 0; i < 4; i++) _upcoming('r$i')];
        await controller().startRadio(
          const ArtistSeed(catalogId: 'x'),
          title: 'X',
        );
        server.holdRadio = Completer<void>();
        engine.jump(1);
        await settle();
        expect(server.radioRequests, hasLength(2));

        await controller().playAlbum(_album, startTrackId: 'a');
        server.holdRadio!.complete();
        await settle();

        expect(state().radio, isNull);
        expect(queued(), ['a', 'b', 'c']);
      },
    );

    test('stopped, it adds no more', () async {
      // Autoplay would follow it at once.
      await container.read(autoplayProvider.notifier).set(false);
      server.radioItems = [for (var i = 0; i < 6; i++) _upcoming('r$i')];
      await controller().startRadio(
        const ArtistSeed(catalogId: 'x'),
        title: 'X',
      );
      controller().stopRadio();
      engine.jump(2);
      await settle();
      expect(server.radioRequests, hasLength(1));
      expect(queued(), hasLength(6));
    });

    test('what the person adds goes before radio\'s songs', () async {
      server.radioItems = [for (var i = 0; i < 6; i++) _upcoming('r$i')];
      await controller().startRadio(
        const TrackSeed('a'),
        title: 'Track a',
        first: QueueItem(track: _track('a'), albumTitle: 'Album'),
      );
      await controller().enqueue([
        QueueItem(track: _track('z'), albumTitle: 'Album'),
      ], next: false);
      expect(queued().take(3), ['a', 'z', 'r0']);
    });

    test('nothing like it found, it says so', () async {
      server.radioBroken = true;
      await expectLater(
        controller().startRadio(const ArtistSeed(catalogId: 'x'), title: 'X'),
        throwsA(isA<ServerException>()),
      );
      expect(state().queue, isEmpty);
    });
  });

  test('a song of a station that could not be added as it started is marked, '
      'and added when it is played on', () async {
    await container.read(autoplayProvider.notifier).set(false);
    // One MusicBrainz knows, first.
    const known = '06b3d902-e913-4ba5-bc65-d1f77c43ed3e';
    server.radioItems = [
      _upcoming(known),
      for (var i = 0; i < 5; i++) _upcoming('r$i'),
    ];
    server.musicBrainzBusy = true;
    await controller().startRadio(const ArtistSeed(catalogId: 'x'), title: 'X');
    await settle();
    expect(state().current?.isUpcoming, isTrue);
    expect(container.read(unaddedProvider), {known});

    server.musicBrainzBusy = false;
    await controller().resume();
    await settle();
    expect(state().current?.isUpcoming, isFalse);
    expect(state().current?.track.id, 'listened-$known');
    expect(container.read(unaddedProvider), isEmpty);
  });

  group('autoplay', () {
    test('as soon as something plays, songs like the last of those chosen '
        'follow them', () async {
      await controller().playAlbum(_album, startTrackId: 'b');
      await settle();

      final request = server.radioRequests.single;
      expect(request['seed'], {
        'kind': 'recent',
        'ids': ['a', 'b', 'c'],
      });
      expect(state().radio?.autoplay, isTrue);
      expect(queued().length, greaterThan(3));
    });

    test('after a queue of one song, too', () async {
      server.radioItems = [for (var i = 0; i < 6; i++) _upcoming('r$i')];
      await controller().playAlbum(
        AlbumDetail(album: _album.album, tracks: [_album.tracks.first]),
        startTrackId: 'a',
      );
      await settle();
      final asked = server.radioRequests.length;
      expect(asked, greaterThan(0));
      expect(state().radio?.autoplay, isTrue);
      // Not again as it ends: they are there.
      engine.reportDuration(const Duration(minutes: 3));
      engine.reportPosition(const Duration(minutes: 2, seconds: 30));
      await settle();
      expect(server.radioRequests, hasLength(asked));
    });

    test('songs queued by hand go before its songs, which are picked again '
        'to follow them; once its own play, they stay', () async {
      server.radioItems = [for (var i = 0; i < 6; i++) _upcoming('r$i')];
      final radio = [for (var i = 0; i < 6; i++) 'r$i'];
      await controller().playAlbum(_album, startTrackId: 'b');
      await settle();
      expect(queued(), ['a', 'b', 'c', ...radio]);

      await controller().enqueue([
        QueueItem(track: _track('z'), albumTitle: 'Album'),
      ], next: false);
      await settle();
      expect(queued(), ['a', 'b', 'c', 'z', ...radio]);
      expect(server.radioRequests, hasLength(2));
      expect(server.radioRequests.last['seed'], {
        'kind': 'recent',
        'ids': ['a', 'b', 'c', 'z'],
      });

      // Into its songs: what plays on is not picked again.
      engine.jump(4);
      await settle();
      expect(server.radioRequests, hasLength(2));
    });

    test('repeating everything, its songs go', () async {
      server.radioItems = [for (var i = 0; i < 4; i++) _upcoming('r$i')];
      await controller().playAlbum(_album, startTrackId: 'b');
      await settle();
      expect(state().radio?.autoplay, isTrue);

      await controller().cycleRepeat();
      await settle();
      expect(state().radio, isNull);
      expect(queued(), ['a', 'b', 'c']);
    });

    test('not when repeating everything', () async {
      await controller().cycleRepeat();
      await controller().playAlbum(_album, startTrackId: 'b');
      engine.jump(2);
      await settle();
      expect(server.radioRequests, isEmpty);
    });

    test('not when turned off', () async {
      await container.read(autoplayProvider.notifier).set(false);
      await controller().playAlbum(_album, startTrackId: 'b');
      engine.jump(2);
      await settle();
      expect(server.radioRequests, isEmpty);
    });

    test('turned off from Up next, it stops and takes the songs it added '
        'with it, leaving those queued by hand', () async {
      server.radioItems = [for (var i = 0; i < 4; i++) _upcoming('r$i')];
      await controller().playAlbum(_album, startTrackId: 'b');
      engine.jump(2);
      await settle();
      expect(state().radio?.autoplay, isTrue);
      await controller().enqueue([
        QueueItem(track: _track('z'), albumTitle: 'Album'),
      ], next: false);
      await settle();
      expect(queued(), ['a', 'b', 'c', 'z', 'r0', 'r1', 'r2', 'r3']);

      await controller().setAutoplay(false);
      expect(state().radio, isNull);
      expect(queued(), ['a', 'b', 'c', 'z']);
      expect(engine.queue, hasLength(4));
      expect(container.read(autoplayProvider), isFalse);
      expect(preferences.getBool('autoplay'), isFalse);
    });

    test('turned on again with nothing next, songs follow at once', () async {
      server.radioItems = [for (var i = 0; i < 4; i++) _upcoming('r$i')];
      await container.read(autoplayProvider.notifier).set(false);
      await controller().playAlbum(_album, startTrackId: 'b');
      engine.jump(2);
      await settle();
      expect(server.radioRequests, isEmpty);

      await controller().setAutoplay(true);
      await settle();
      expect(state().radio?.autoplay, isTrue);
      expect(queued(), ['a', 'b', 'c', 'r0', 'r1', 'r2', 'r3']);
    });

    test('cleared, what is next goes and autoplay is turned off: the last '
        'song ending brings no more', () async {
      server.radioItems = [for (var i = 0; i < 4; i++) _upcoming('r$i')];
      await controller().playAlbum(_album, startTrackId: 'b');
      engine.jump(2);
      await settle();
      expect(state().radio?.autoplay, isTrue);

      await controller().clear();
      expect(state().upNext, isEmpty);
      expect(state().radio, isNull);
      expect(container.read(autoplayProvider), isFalse);
      engine.reportDuration(const Duration(minutes: 3));
      engine.reportPosition(const Duration(minutes: 2, seconds: 50));
      await settle();
      expect(server.radioRequests, hasLength(1));
      expect(state().upNext, isEmpty);
    });

    test('a station started by hand, cleared, stops too', () async {
      // Autoplay would follow it at once.
      await container.read(autoplayProvider.notifier).set(false);
      server.radioItems = [for (var i = 0; i < 6; i++) _upcoming('r$i')];
      await controller().startRadio(
        const ArtistSeed(catalogId: 'x'),
        title: 'X',
      );
      await controller().clearUpNext();
      expect(state().radio, isNull);
      engine.jump(0);
      await settle();
      expect(server.radioRequests, hasLength(1));
    });

    test('not offline', () async {
      server.radioItems = [for (var i = 0; i < 6; i++) _upcoming('r$i')];
      await controller().playAlbum(_album, startTrackId: 'b');
      await settle();
      final asked = server.radioRequests.length;
      container.read(onlineProvider.notifier).set(online: false);
      // What would have it pick again.
      await controller().enqueue([
        QueueItem(track: _track('z'), albumTitle: 'Album'),
      ], next: false);
      await settle();
      expect(server.radioRequests, hasLength(asked));
    });
  });
}
