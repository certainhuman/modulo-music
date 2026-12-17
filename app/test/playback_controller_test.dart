import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/unavailable_engine.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  late FakeServer server;
  var now = DateTime.utc(2026, 11, 17, 20);

  PlaybackState state() => container.read(playbackProvider);
  PlaybackController controller() => container.read(playbackProvider.notifier);

  /// Lets stream events from the engine reach the controller.
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  /// Starts playback afresh, playing with [playWith].
  Future<void> start(PlaybackEngine playWith) async {
    final preferences = await SharedPreferences.getInstance();
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        clockProvider.overrideWithValue(() => now),
        playbackEngineProvider.overrideWithValue(playWith),
        systemMediaSessionProvider.overrideWithValue(system),
        offlineStoreProvider.overrideWithValue(offline),
        serverUrlProvider.overrideWithBuild(
          (ref, notifier) => Uri.parse('http://server.test:4650'),
        ),
        // Signed in, as playback always is in the app.
        sessionProvider.overrideWith(_SignedIn.new),
        serverApiProvider.overrideWithValue(
          ServerApi(
            baseUrl: Uri.parse('http://server.test:4650'),
            client: server.client,
            token: 'abc123',
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sessionProvider.future);
    // Create the controller so it is listening before anything plays.
    container.listen(playbackProvider, (_, _) {});
  }

  setUp(() async {
    engine = FakeEngine();
    // Signed in with the token the requests below carry.
    server = FakeServer()..sessions['abc123'] = 'admin';
    system = FakeSystemMediaSession();
    offline = MemoryOfflineStore();
    // Autoplay off: on, its songs follow whatever plays.
    SharedPreferences.setMockInitialValues({'autoplay': false});
    await start(engine);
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
      // Only the file on the server may be fetched ahead of playing it.
      expect(engine.stored.map((url) => url.toString()), [
        'http://server.test:4650/api/v1/catalog/tracks/b/stream',
      ]);
    });

    test('offline, tracks with audio on the server are queued as well, to '
        'play once it is back', () async {
      await saveTwoTracks();
      container.read(onlineProvider.notifier).set(online: false);

      await controller().playAlbum(_album, startTrackId: 'd');
      await settle();

      // Not the one without audio anywhere.
      expect(engine.queue.map((url) => url.toString()), [
        'file:///saved/a.flac',
        'http://server.test:4650/api/v1/catalog/tracks/b/stream',
        'file:///saved/d.flac',
      ]);
      expect(state().current?.track.id, 'd');
      expect((state().hasPrevious, state().hasNext), (true, false));
    });

    test('offline, started at a track that is not saved, the next that is '
        'plays', () async {
      await saveTwoTracks();
      container.read(onlineProvider.notifier).set(online: false);

      await controller().playAlbum(_album, startTrackId: 'b');
      await settle();

      expect(engine.queue, hasLength(3));
      expect(state().current?.track.id, 'd');
      expect(engine.current, 2);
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
      // Without songs like these following once the album is done.
      await container.read(autoplayProvider.notifier).set(false);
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

  group('with no sound output', () {
    test('lost as it plays, it waits paused where it was and says so, '
        'passing over nothing, and plays on once Play finds one', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      engine.reportDuration(const Duration(minutes: 3));
      engine.reportPosition(const Duration(seconds: 40));
      await settle();

      engine.loseOutput();
      await settle();
      expect(state().playing, isFalse);
      expect(state().index, 0);
      expect(state().error, NoAudioOutput.message);
      expect(engine.current, 0);

      // Still none: Play leaves it there, saying so still.
      await controller().resume();
      await settle();
      expect(state().playing, isFalse);
      expect(state().index, 0);
      expect(state().error, NoAudioOutput.message);

      engine.noOutput = false;
      await controller().resume();
      await settle();
      expect(state().playing, isTrue);
      expect(state().index, 0);
      expect(state().error, isNull);
      expect(engine.calls, ['play']);
    });

    test('an album played waits paused at its first track, saying so; Next '
        'stays there too', () async {
      engine.noOutput = true;
      await controller().playAlbum(_album, startTrackId: 'a');
      await settle();
      expect(state().playing, isFalse);
      expect(state().index, 0);
      expect(state().error, NoAudioOutput.message);

      await controller().next();
      await settle();
      expect(state().index, 0);
      expect(engine.current, 0);
      expect(state().error, NoAudioOutput.message);
    });

    test('is no failure of the track: one that fails to open is still '
        'shown as its own failure', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      engine.loseOutput();
      await settle();
      engine.reportError('stream unavailable');
      await settle();
      expect(state().error, 'stream unavailable');
    });
  });

  group('without libmpv', () {
    const why =
        'libmpv, which plays sound, did not load (libpulse.so.0: cannot '
        'open shared object file).';

    test('an album played waits paused at its first track, saying why; '
        'Play says so again', () async {
      await start(UnavailableEngine(why));
      await controller().playAlbum(_album, startTrackId: 'a');
      await settle();
      expect(state().playing, isFalse);
      expect(state().index, 0);
      expect(state().notice, 'Could not play: $why');

      await controller().resume();
      await settle();
      expect(state().playing, isFalse);
      expect(state().notice, 'Could not play: $why');
    });

    test('says what was missing as libmpv loaded', () {
      expect(
        UnavailableEngine.reasonFor(
          ArgumentError(
            "Failed to load dynamic library '/opt/modulo/lib/libmpv.so.2': "
            'libpulse.so.0: cannot open shared object file: No such file or '
            'directory',
          ),
        ),
        'libmpv, which plays sound, did not load (libpulse.so.0: cannot '
        'open shared object file: No such file or directory).',
      );
      expect(
        UnavailableEngine.reasonFor(
          Exception('Cannot find libmpv at the usual places.'),
        ),
        'libmpv, which plays sound, did not load.',
      );
    });
  });

  group('recording plays', () {
    /// Plays [seconds] of the current track, a second at a time, from
    /// [from] seconds in.
    Future<void> listen(int seconds, {int from = 0}) async {
      for (var second = from + 1; second <= from + seconds; second++) {
        engine.reportPosition(Duration(seconds: second));
        await settle();
      }
    }

    Future<void> startThreeMinuteTrack() async {
      await controller().playAlbum(_album, startTrackId: 'a');
      engine.reportDuration(const Duration(minutes: 3));
      await settle();
    }

    test('a track heard halfway is recorded once', () async {
      await startThreeMinuteTrack();

      await listen(89);
      await settle();
      expect(server.plays, isEmpty);

      await listen(60, from: 89);
      await settle();
      expect(server.plays, [
        {
          'track_id': 'a',
          'played_at': now.millisecondsSinceEpoch,
          'listened_ms': 90000,
          'utc_offset_min': 0,
          'source': 'album',
          'album_id': 'album',
        },
      ]);
    });

    test('a play is dated from when the song is first heard', () async {
      await startThreeMinuteTrack();
      // Left waiting a night before it plays.
      now = now.add(const Duration(hours: 9));

      await listen(90);
      await settle();

      expect(server.plays.single['played_at'], now.millisecondsSinceEpoch);
    });

    test('a play is told again when the song is left, with how much was '
        'heard', () async {
      await startThreeMinuteTrack();
      await listen(100);
      await controller().next();
      await settle();

      expect(server.plays, hasLength(2));
      expect(server.plays.last, {
        'track_id': 'a',
        'played_at': now.millisecondsSinceEpoch,
        'listened_ms': 100000,
        'utc_offset_min': 0,
        'source': 'album',
        'album_id': 'album',
        'ended': 'skipped',
      });
    });

    test('a song heard to its end is said to have finished', () async {
      await startThreeMinuteTrack();
      await listen(179);
      await controller().next();
      await settle();

      expect(server.plays.last['ended'], 'finished');
      expect(server.plays.last['listened_ms'], 179000);
    });

    test('pausing tells how much more was heard, in case it never plays '
        'on', () async {
      await startThreeMinuteTrack();
      await listen(120);
      await controller().pause();
      await settle();

      expect(server.plays, hasLength(2));
      expect(server.plays.last['listened_ms'], 120000);
      expect(server.plays.last.containsKey('ended'), isFalse);

      // Nothing more was heard: nothing more is told.
      await controller().resume();
      await controller().pause();
      await settle();
      expect(server.plays, hasLength(2));
    });

    test('a song left early is told of as left, not as a play', () async {
      await startThreeMinuteTrack();
      await listen(20);
      await controller().next();
      await settle();

      expect(server.plays, isEmpty);
      expect(server.skips, [
        {
          'track_id': 'a',
          'started_at': now.millisecondsSinceEpoch,
          'listened_ms': 20000,
          'utc_offset_min': 0,
          'source': 'album',
        },
      ]);
    });

    test('a song passed over is not told of at all', () async {
      await startThreeMinuteTrack();
      await listen(1);
      await controller().next();
      await settle();

      expect(server.plays, isEmpty);
      expect(server.skips, isEmpty);
    });

    test('a song on repeat counts each time it comes round', () async {
      await startThreeMinuteTrack();
      await listen(179);
      final first = now;
      now = now.add(const Duration(minutes: 3));
      // The engine starts the same song over, at the same place in the
      // queue.
      engine.reportPosition(Duration.zero);
      await settle();
      await listen(90);
      await settle();

      expect(
        [
          for (final play in server.plays)
            (play['played_at'], play['listened_ms'], play['ended']),
        ],
        [
          (first.millisecondsSinceEpoch, 90000, null),
          (first.millisecondsSinceEpoch, 179000, 'finished'),
          (now.millisecondsSinceEpoch, 90000, null),
        ],
      );
    });

    test('seeking back to the start is not the song coming round', () async {
      await startThreeMinuteTrack();
      await listen(179);
      await controller().seek(Duration.zero);
      await listen(30);
      await settle();

      expect(server.plays, hasLength(1));
    });

    test('a server that keeps only the play is told nothing more', () async {
      server.playDetailsAvailable = false;
      await startThreeMinuteTrack();
      await listen(100);
      await controller().next();
      await settle();
      await listen(20);
      await controller().next();
      await settle();

      expect(server.plays, hasLength(1));
      expect(server.skips, isEmpty);
      expect(await container.read(outboxProvider.future), isEmpty);
    });

    test('seeking ahead is not listening', () async {
      await startThreeMinuteTrack();

      await controller().seek(const Duration(seconds: 170));
      await listen(5, from: 170);
      await settle();

      expect(server.plays, isEmpty);
    });

    test('short tracks are not recorded', () async {
      await controller().playAlbum(_album, startTrackId: 'a');
      engine.reportDuration(const Duration(seconds: 25));
      await settle();

      await listen(25);
      await settle();

      expect(server.plays, isEmpty);
    });

    test('each track in the queue counts by itself', () async {
      await startThreeMinuteTrack();
      await listen(90);
      now = now.add(const Duration(minutes: 3));
      await controller().next();
      engine.reportDuration(const Duration(minutes: 3));
      await settle();
      await listen(90);
      await settle();

      // The first is told twice: as it counted, and as it was left.
      expect(
        [for (final play in server.plays) play['track_id']],
        ['a', 'a', 'b'],
      );
      expect(server.plays.last['played_at'], now.millisecondsSinceEpoch);
    });

    test(
      'offline, plays wait on the device until the server is back',
      () async {
        container.read(onlineProvider.notifier).set(online: false);
        await offline.saveAudio('a', Stream.value([1]), extension: 'flac');
        await offline.writeDocument('downloads', {
          'albums': {
            'album': ['a'],
          },
        });
        container.invalidate(downloadsProvider);
        container.read(downloadsProvider);
        await settle();
        await startThreeMinuteTrack();

        await listen(90);
        await settle();
        expect(server.plays, isEmpty);
        final waiting = await container.read(outboxProvider.future);
        expect(waiting.single, isA<PlayReport>());

        container.read(onlineProvider.notifier).set(online: true);
        await container.read(outboxProvider.notifier).send();

        expect(server.plays.single['track_id'], 'a');
        expect(await container.read(outboxProvider.future), isEmpty);
      },
    );
  });

  group('the queue', () {
    /// The tracks queued, by ID, as the controller has them.
    List<String> queued() => [for (final item in state().queue) item.track.id];

    /// The tracks the engine has, by ID, in its order.
    List<String> inEngine() => [
      for (final url in engine.queue) url.pathSegments[4],
    ];

    QueueItem item(String id) =>
        QueueItem(track: _track(id), albumTitle: 'Other', albumId: 'other');

    /// Plays tracks a, b and d of the album from b.
    Future<void> playFromB() async {
      await controller().playAlbum(_album, startTrackId: 'b');
      await settle();
    }

    test('what plays next goes right after what is playing', () async {
      await playFromB();

      final added = await controller().enqueue([
        item('x'),
        item('y'),
      ], next: true);
      await settle();

      expect(added, 2);
      expect(queued(), ['a', 'b', 'x', 'y', 'd']);
      expect(inEngine(), queued());
      expect(state().current!.track.id, 'b');
      expect(engine.current, 1);
    });

    test('what is added goes at the end', () async {
      await playFromB();

      await controller().enqueue([item('x')], next: false);
      await settle();

      expect(queued(), ['a', 'b', 'd', 'x']);
      expect(inEngine(), queued());
    });

    test('with nothing playing, what is queued starts', () async {
      await controller().enqueue([item('x'), item('y')], next: true);
      await settle();

      expect(queued(), ['x', 'y']);
      expect(state().current!.track.id, 'x');
      expect(engine.calls, isNot(contains(startsWith('insert'))));
    });

    test('what cannot be played is left out', () async {
      await playFromB();
      container.read(onlineProvider.notifier).set(online: false);

      final added = await controller().enqueue([item('x')], next: true);

      expect(added, 0);
      expect(queued(), ['a', 'b', 'd']);
    });

    test('a track moves, and what is playing keeps its place', () async {
      await playFromB();
      await controller().enqueue([item('x')], next: false);

      // From the end to before what is playing.
      await controller().moveInQueue(3, 0);
      await settle();

      expect(queued(), ['x', 'a', 'b', 'd']);
      expect(inEngine(), queued());
      expect(state().index, 2);
      expect(engine.current, 2);
      // Moving did not count as a new track starting.
      expect(engine.calls.where((call) => call.startsWith('jump')), isEmpty);
    });

    test('a track is taken out, but not the one playing', () async {
      await playFromB();

      await controller().removeFromQueue(1);
      await controller().removeFromQueue(0);
      await settle();

      expect(queued(), ['b', 'd']);
      expect(inEngine(), queued());
      expect(state().index, 0);
      expect(state().current!.track.id, 'b');
    });

    test('what is up next is cleared', () async {
      await playFromB();
      await controller().enqueue([item('x')], next: false);

      await controller().clearUpNext();
      await settle();

      expect(queued(), ['a', 'b']);
      expect(inEngine(), queued());
      expect(state().upNext, isEmpty);
    });

    test('a track up next is jumped to', () async {
      await playFromB();

      await controller().jumpTo(2);
      await settle();

      expect(state().current!.track.id, 'd');
      expect(engine.calls, contains('jump 2'));
    });

    test(
      'shuffling puts only what is up next in another order, and back',
      () async {
        await controller().playAlbum(_album, startTrackId: 'a');
        await controller().enqueue([
          for (final id in ['p', 'q', 'r', 's', 't', 'u', 'v']) item(id),
        ], next: false);
        await settle();
        final before = queued();

        await controller().toggleShuffle();
        await settle();

        expect(state().shuffled, isTrue);
        expect(queued().first, 'a');
        expect(state().current!.track.id, 'a');
        expect(queued().toSet(), before.toSet());
        expect(queued(), isNot(before));
        expect(inEngine(), queued());

        // Added while shuffled, then put back in order: after the rest.
        await controller().enqueue([item('z')], next: false);
        await controller().toggleShuffle();
        await settle();

        expect(state().shuffled, isFalse);
        expect(queued(), [...before, 'z']);
        expect(inEngine(), queued());
      },
    );

    test('repeating goes from off to everything to the track', () async {
      await playFromB();
      expect(state().repeat, Repeat.off);

      await controller().cycleRepeat();
      expect(state().repeat, Repeat.all);
      expect(engine.repeat, Repeat.all);

      await controller().jumpTo(2);
      await settle();
      // From the last back to the first.
      expect(state().hasNext, isTrue);
      await controller().next();
      await settle();
      expect(state().current!.track.id, 'a');

      await controller().cycleRepeat();
      expect(engine.repeat, Repeat.one);
      await controller().cycleRepeat();
      expect(engine.repeat, Repeat.off);
    });

    test('repeating lasts from one album to the next', () async {
      await controller().cycleRepeat();

      await playFromB();

      expect(state().repeat, Repeat.all);
      expect(engine.repeat, Repeat.all);
    });

    test('the system is shown the cover of what is playing', () async {
      server.pictures['album:album'] = coverPng;

      await playFromB();
      // Fetching the cover takes a moment.
      for (var wait = 0; wait < 20; wait++) {
        await settle();
      }

      expect(system.published.last!.artwork, isNotNull);
      expect(system.published.last!.title, 'Track b');
    });
  });
}

/// Signed in as the fake server's administrator, with the token the
/// requests carry.
class _SignedIn extends SessionController {
  @override
  Future<Session?> build() async => const Session(
    user: User(id: 'user-1', username: 'admin', isAdmin: true),
    token: 'abc123',
  );
}
