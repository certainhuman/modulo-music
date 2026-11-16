import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/system_media_session.dart';

import 'support/fakes.dart';

Track _track(String id, {bool playable = true}) => Track(
  id: id,
  title: 'Track $id',
  artists: const [],
  renditions: [
    if (playable) const Rendition(id: 'r', codec: 'flac', lossless: true),
  ],
);

/// Four tracks, of which the third has no audio.
final _album = AlbumDetail(
  album: const Album(id: 'album', title: 'Album', artists: []),
  tracks: [
    AlbumTrack(disc: 1, position: 1, track: _track('a')),
    AlbumTrack(disc: 1, position: 2, track: _track('b')),
    AlbumTrack(disc: 1, position: 3, track: _track('c', playable: false)),
    AlbumTrack(disc: 1, position: 4, track: _track('d')),
  ],
);

void main() {
  late FakeEngine engine;
  late FakeSystemMediaSession system;
  late MemoryOfflineStore offline;
  late ProviderContainer container;

  PlaybackState state() => container.read(playbackProvider);
  PlaybackController controller() => container.read(playbackProvider.notifier);

  /// Lets stream events from the engine reach the controller.
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  setUp(() {
    engine = FakeEngine();
    system = FakeSystemMediaSession();
    offline = MemoryOfflineStore();
    container = ProviderContainer(
      overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        systemMediaSessionProvider.overrideWithValue(system),
        offlineStoreProvider.overrideWithValue(offline),
        serverUrlProvider.overrideWithBuild(
          (ref, notifier) => Uri.parse('http://server.test:4650'),
        ),
        // Signed in, as playback always is in the app.
        serverApiProvider.overrideWithValue(
          ServerApi(
            baseUrl: Uri.parse('http://server.test:4650'),
            client: FakeServer().client,
            token: 'abc123',
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    // Create the controller so it is listening before anything plays.
    container.listen(playbackProvider, (_, _) {});
  });

  test('starts idle', () {
    expect(state().current, isNull);
    expect(state().playing, isFalse);
  });

  test('has the engine fetch audio as the signed-in user', () async {
    await controller().playAlbum(_album, startTrackId: 'a');

    expect(engine.headers, {'Authorization': 'Bearer abc123'});
    // The token travels in a header, never in the address.
    expect(engine.queue.join(' '), isNot(contains('abc123')));
  });

  group('with audio saved on this device', () {
    /// Saves tracks a and d of the album, as a download would have.
    Future<void> saveTwoTracks() async {
      for (final id in ['a', 'd']) {
        await offline.saveAudio(id, Stream.value([1, 2, 3]), extension: 'flac');
      }
      await offline.writeDocument('downloads', {
        'albums': {
          'album': ['a', 'b', 'd'],
        },
      });
      // Build the downloads afresh so they read what was just saved.
      container.invalidate(downloadsProvider);
      container.read(downloadsProvider);
      await settle();
    }

    test('saved tracks play from the device, the rest are streamed', () async {
      await saveTwoTracks();

      await controller().playAlbum(_album, startTrackId: 'a');

      expect(engine.queue.map((url) => url.toString()), [
        'file:///saved/a.flac',
        'http://server.test:4650/api/v1/catalog/tracks/b/stream',
        'file:///saved/d.flac',
      ]);
    });

    test('offline, only saved tracks are queued', () async {
      await saveTwoTracks();
      container.read(onlineProvider.notifier).set(online: false);

      await controller().playAlbum(_album, startTrackId: 'd');
      await settle();

      expect(engine.queue.map((url) => url.toString()), [
        'file:///saved/a.flac',
        'file:///saved/d.flac',
      ]);
      expect(state().current?.track.id, 'd');
      expect((state().hasPrevious, state().hasNext), (true, false));
    });

    test('offline, a track that is not saved cannot be started', () async {
      await saveTwoTracks();
      container.read(onlineProvider.notifier).set(online: false);

      await controller().playAlbum(_album, startTrackId: 'b');

      expect(engine.queue, isEmpty);
      expect(state().current, isNull);
    });
  });

  test('stopping empties the queue and tells the system so', () async {
    await controller().playAlbum(_album, startTrackId: 'a');
    await settle();
    expect(system.published.last, isNotNull);

    await controller().stop();
    await settle();

    expect(engine.calls, ['stop']);
    expect(state().current, isNull);
    expect(state().playing, isFalse);
    expect(system.published.last, isNull);
  });

  group('the system media controls', () {
    /// What the system currently believes is playing.
    NowPlayingInfo? shown() => system.published.last;

    test('are told what is playing when playback starts', () async {
      await controller().playAlbum(_album, startTrackId: 'b');
      await settle();

      expect(shown()?.id, 'b');
      expect(shown()?.title, 'Track b');
      expect(shown()?.album, 'Album');
      expect(shown()?.playing, isTrue);
      expect(shown()?.hasNext, isTrue);
      expect(shown()?.position, Duration.zero);
    });

    test('learn the length once the engine knows it', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      await settle();
      expect(shown()?.duration, isNull);

      engine.reportDuration(const Duration(minutes: 3));
      await settle();

      expect(shown()?.duration, const Duration(minutes: 3));
    });

    test('are told about a pause, with the position it happened at', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      engine.reportPosition(const Duration(seconds: 10));
      await settle();

      await controller().togglePlaying();
      await settle();

      expect(shown()?.playing, isFalse);
      expect(shown()?.position, const Duration(seconds: 10));
    });

    test('are not told about the position merely moving on', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      await settle();
      final before = system.published.length;

      for (var second = 1; second <= 5; second++) {
        engine.reportPosition(Duration(seconds: second));
      }
      await settle();

      expect(system.published, hasLength(before));
    });

    test('are not told the same thing twice', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      await settle();
      final before = system.published.length;

      // The engine confirming that it is playing changes nothing.
      await engine.play();
      await settle();

      expect(system.published, hasLength(before));
    });

    test('are told where a seek landed', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      await settle();

      await controller().seek(const Duration(seconds: 30));

      expect(shown()?.position, const Duration(seconds: 30));
    });

    test('follow playback to the next track', () async {
      await controller().playAlbum(_album, startTrackId: 'b');
      engine.reportPosition(const Duration(seconds: 50));
      await settle();

      await controller().next();
      await settle();

      expect(shown()?.id, 'd');
      expect(shown()?.position, Duration.zero);
      // The last playable track of the album has nothing after it.
      expect(shown()?.hasNext, isFalse);
    });

    test('can pause, resume, skip and seek', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      await settle();

      system.send(const Pause());
      await settle();
      expect(state().playing, isFalse);

      system.send(const Play());
      await settle();
      expect(state().playing, isTrue);

      system.send(const Next());
      await settle();
      expect(state().current?.track.id, 'b');

      system.send(const SeekTo(Duration(seconds: 42)));
      await settle();
      expect(shown()?.position, const Duration(seconds: 42));

      // Well into the track, "previous" restarts it.
      system.send(const Previous());
      await settle();
      expect(state().current?.track.id, 'b');

      expect(engine.calls, ['pause', 'play', 'next', 'seek 42000', 'seek 0']);
    });

    test('cannot start playback when nothing is queued', () async {
      system.send(const Play());
      await settle();

      expect(engine.calls, isEmpty);
      expect(system.published, isEmpty);
    });

    test('being stopped pauses and withdraws until something plays', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      await settle();

      system.send(const Stop());
      await settle();

      expect(engine.calls, ['pause']);
      expect(shown(), isNull);
      // The queue is still there for the app itself.
      expect(state().current?.track.id, 'a');

      await controller().togglePlaying();
      await settle();
      expect(shown()?.id, 'a');
      expect(shown()?.playing, isTrue);
    });

    test('failing does not disturb playback', () async {
      system.broken = true;

      await controller().playAlbum(_album, startTrackId: 'a');
      await settle();
      await controller().togglePlaying();
      await settle();

      expect(state().current?.track.id, 'a');
      expect(state().playing, isFalse);
    });
  });

  test(
    'queues the playable tracks of an album and starts where asked',
    () async {
      await controller().playAlbum(_album, startTrackId: 'b');
      await settle();

      expect(engine.queue.map((url) => url.toString()), [
        'http://server.test:4650/api/v1/catalog/tracks/a/stream',
        'http://server.test:4650/api/v1/catalog/tracks/b/stream',
        'http://server.test:4650/api/v1/catalog/tracks/d/stream',
      ]);
      expect(state().current?.track.id, 'b');
      expect(state().current?.albumTitle, 'Album');
      expect(state().playing, isTrue);
      expect((state().hasPrevious, state().hasNext), (true, true));
    },
  );

  test('does not start on a track without audio', () async {
    await controller().playAlbum(_album, startTrackId: 'c');

    expect(engine.queue, isEmpty);
    expect(state().current, isNull);
  });

  test('follows the engine from track to track', () async {
    await controller().playAlbum(_album, startTrackId: 'a');
    engine.reportDuration(const Duration(minutes: 3));
    await settle();
    expect(state().duration, const Duration(minutes: 3));

    await controller().next();
    await settle();

    expect(state().current?.track.id, 'b');
    // The new track's length is unknown until the engine reports it.
    expect(state().duration, Duration.zero);
  });

  test('next does nothing on the last track', () async {
    await controller().playAlbum(_album, startTrackId: 'd');
    await settle();

    await controller().next();

    expect(engine.calls, isEmpty);
  });

  test('previous restarts a track that is well under way', () async {
    await controller().playAlbum(_album, startTrackId: 'b');
    engine.reportPosition(const Duration(seconds: 10));
    await settle();

    await controller().previous();

    expect(engine.calls, ['seek 0']);
  });

  test('previous goes back when the track has only just started', () async {
    await controller().playAlbum(_album, startTrackId: 'b');
    engine.reportPosition(const Duration(seconds: 1));
    await settle();

    await controller().previous();
    await settle();

    expect(engine.calls, ['previous']);
    expect(state().current?.track.id, 'a');
  });

  test('previous on the first track restarts it', () async {
    await controller().playAlbum(_album, startTrackId: 'a');
    await settle();

    await controller().previous();

    expect(engine.calls, ['seek 0']);
  });

  test('toggles between playing and paused', () async {
    await controller().playAlbum(_album, startTrackId: 'a');
    await settle();

    await controller().togglePlaying();
    await settle();
    expect(state().playing, isFalse);

    await controller().togglePlaying();
    await settle();
    expect(state().playing, isTrue);
    expect(engine.calls, ['pause', 'play']);
  });

  test('keeps a playback failure until something else is played', () async {
    await controller().playAlbum(_album, startTrackId: 'a');
    engine.reportError('stream unavailable');
    await settle();
    expect(state().error, 'stream unavailable');

    await controller().playAlbum(_album, startTrackId: 'b');
    expect(state().error, isNull);
  });
}
