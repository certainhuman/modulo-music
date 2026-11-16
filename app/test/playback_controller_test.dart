import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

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
  late ProviderContainer container;

  PlaybackState state() => container.read(playbackProvider);
  PlaybackController controller() => container.read(playbackProvider.notifier);

  /// Lets stream events from the engine reach the controller.
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  setUp(() {
    engine = FakeEngine();
    container = ProviderContainer(
      overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        httpClientProvider.overrideWithValue(FakeServer().client),
        serverUrlProvider.overrideWithBuild(
          (ref, notifier) => Uri.parse('http://server.test:4650'),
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
