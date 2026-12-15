// What devices tell each other: queues, radio stations and where playback
// is, read back as sent, and a playing device's position worked out from
// how long ago it spoke.

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/sync_channel.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/server/models.dart';

import 'support/fakes.dart';

void main() {
  test('a queue entry reads back as it was sent', () {
    final item = queueItemFromJson(
      fakeQueueEntry('t1', 'Lucky', album: 'OK Computer'),
    )!;
    final again = queueItemFromJson(queueItemToJson(item))!;
    expect(again.track.id, 't1');
    expect(again.track.title, 'Lucky');
    expect(again.track.artist, 'Radiohead');
    expect(again.track.duration, const Duration(minutes: 4));
    expect(again.track.isPlayable, isTrue);
    expect(again.albumTitle, 'OK Computer');

    final upcoming = QueueItem(
      track: item.track,
      albumTitle: 'Pablo Honey',
      recording: 'mbid',
      albumMusicbrainzId: 'group',
      fromRadio: true,
      playedFrom: 'playlist:p1',
    );
    final read = queueItemFromJson(queueItemToJson(upcoming))!;
    expect(read.recording, 'mbid');
    expect(read.isUpcoming, isTrue);
    expect(read.albumMusicbrainzId, 'group');
    expect(read.fromRadio, isTrue);
    expect(read.playedFrom, 'playlist:p1');
    expect(again.playedFrom, isNull);

    // A song of a page, not yet added, stands for itself on other devices
    // too, and streams from where the page says.
    final fromPage = queueItemFromJson(
      queueItemToJson(
        QueueItem.fromLink(
          const LinkPreview(
            url: 'https://music.youtube.com/browse/MPREb_x',
            title: 'Street Eclipse',
            artist: 'Vinmo Lee',
            kind: 'Album',
            picture: 'https://example.com/cover.jpg',
            tracks: [],
          ),
          const LinkTrack(
            position: 3,
            title: 'Midnight Overdrive',
            artist: 'Vinmo Lee',
            source: '3zwknuj8erw',
          ),
        ),
      ),
    )!;
    expect(fromPage.isUpcoming, isTrue);
    expect(fromPage.track.id, 'link:3zwknuj8erw');
    expect(fromPage.page, 'https://music.youtube.com/browse/MPREb_x');
    expect(fromPage.songSource, '3zwknuj8erw');
    expect(fromPage.albumTitle, 'Street Eclipse');
    expect(fromPage.picture, 'https://example.com/cover.jpg');

    expect(queueItemFromJson('nonsense'), isNull);
    expect(queueItemFromJson({'track': 3}), isNull);
    expect(queueItemFromJson({'track': <String, dynamic>{}}), isNull);
  });

  test('every kind of radio station reads back as it was sent', () {
    for (final seed in <RadioSeed>[
      const TrackSeed('t'),
      const RecordingSeed('r'),
      const AlbumSeed('a'),
      const ArtistSeed(catalogId: 'c'),
      const ArtistSeed(musicbrainzId: 'm'),
      const PlaylistSeed('p'),
      const RecentSeed(['x', 'y']),
    ]) {
      final station = RadioStation(seed: seed, title: 'T', autoplay: true);
      final again = RadioStation.fromJson(station.toJson())!;
      expect(again.seed.toJson(), seed.toJson());
      expect(again.title, 'T');
      expect(again.autoplay, isTrue);
    }
    expect(
      RadioStation.fromJson({
        'seed': {'kind': 'mystery'},
      }),
      isNull,
    );
    expect(RadioStation.fromJson(null), isNull);
  });

  test('a snapshot reads back, keeping the queue it was given when it '
      'brings none', () {
    final snapshot = PlayerSnapshot.fromJson(
      fakePlayerState(index: 1, positionMs: 61000, volume: 0.5),
    );
    expect(snapshot.queue, hasLength(2));
    expect(snapshot.current!.track.title, 'The Tourist');
    expect(snapshot.position, const Duration(seconds: 61));
    expect(snapshot.volume, 0.5);
    expect(snapshot.repeat, Repeat.off);

    final json = snapshot.toJson(withQueue: false);
    expect(json.containsKey('queue'), isFalse);
    final kept = PlayerSnapshot.fromJson(json, queue: snapshot.queue);
    expect(identical(kept.queue, snapshot.queue), isTrue);
    expect(kept.index, 1);
  });

  test("a playing device's position moves on from when it spoke; a paused "
      "one's does not", () {
    final now = DateTime(2026, 11, 20, 12);
    final playing = RemoteDevice.fromJson({
      'id': 'pc',
      'name': 'studio-pc',
      'online': true,
      'state': fakePlayerState(positionMs: 10000),
      'updated_ms_ago': 2000,
    }, now: now);
    expect(playing.positionAt(now), const Duration(seconds: 12));
    expect(
      playing.positionAt(now.add(const Duration(seconds: 3))),
      const Duration(seconds: 15),
    );
    // Never past the end.
    expect(
      playing.positionAt(now.add(const Duration(hours: 1))),
      const Duration(minutes: 4),
    );

    final paused = RemoteDevice.fromJson({
      'id': 'pc',
      'name': 'studio-pc',
      'online': true,
      'state': fakePlayerState(positionMs: 10000, playing: false),
      'updated_ms_ago': 2000,
    }, now: now);
    expect(paused.positionAt(now), const Duration(seconds: 10));

    // Gone, it plays no further.
    final gone = RemoteDevice.fromJson({
      'id': 'pc',
      'name': 'studio-pc',
      'online': false,
      'state': fakePlayerState(positionMs: 10000),
      'updated_ms_ago': 60000,
    }, now: now);
    expect(gone.positionAt(now), const Duration(seconds: 10));
  });

  test("a playing device's own word on when it was where it was is taken, "
      'to the microsecond where it gives it, once the clocks are compared', () {
    final now = DateTime.utc(2026, 12, 15, 12);
    // The server's clock is 2.5 s ahead of this device's.
    const ahead = Duration(milliseconds: 2500);
    final there = now.add(ahead);
    Map<String, dynamic> device(Map<String, dynamic> said) => {
      'id': 'pc',
      'name': 'studio-pc',
      'online': true,
      'state': {...fakePlayerState(positionMs: 10000), ...said},
      // The server heard it 2 s ago, but it was there 3 s ago.
      'updated_ms_ago': 2000,
    };
    final saidAt = there.subtract(
      const Duration(seconds: 3, microseconds: 250),
    );

    final exact = RemoteDevice.fromJson(
      device({'position_at_us': saidAt.microsecondsSinceEpoch}),
      now: now,
      serverAhead: ahead,
    );
    expect(exact.exact, isTrue);
    expect(
      exact.positionAt(now),
      const Duration(seconds: 13, microseconds: 250),
    );

    // To the millisecond, from an app or server that says no more.
    final rough = RemoteDevice.fromJson(
      device({'position_at': saidAt.millisecondsSinceEpoch}),
      now: now,
      serverAhead: ahead,
    );
    expect(rough.exact, isFalse);
    expect(rough.positionAt(now).inMicroseconds, closeTo(13000250, 1000));

    // Before the clocks are compared, when the server heard it.
    final unclocked = RemoteDevice.fromJson(
      device({'position_at_us': saidAt.microsecondsSinceEpoch}),
      now: now,
    );
    expect(unclocked.exact, isFalse);
    expect(unclocked.positionAt(now), const Duration(seconds: 12));
  });

  test("a track's length stands in until the device knows it", () {
    final now = DateTime(2026, 11, 22, 12);
    final playing = RemoteDevice.fromJson({
      'id': 'pc',
      'online': true,
      'state': {...fakePlayerState(positionMs: 10000), 'duration_ms': 0},
      'updated_ms_ago': 0,
    }, now: now);
    expect(
      playing.positionAt(now.add(const Duration(hours: 1))),
      const Duration(minutes: 4),
    );
  });

  test('how long ago a device was last on moves on with the clock', () {
    final now = DateTime(2026, 11, 22, 12);
    final gone = RemoteDevice.fromJson({
      'id': 'pc',
      'online': false,
      'seen_ms_ago': 60000,
    }, now: now);
    expect(
      now.add(const Duration(hours: 3)).difference(gone.seenAt),
      const Duration(hours: 3, minutes: 1),
    );
  });

  test("a snapshot says why it could not play, only while it couldn't", () {
    final failed = PlayerSnapshot.fromJson({
      ...fakePlayerState(),
      'error': 'No audio.',
    });
    expect(failed.toJson()['error'], 'No audio.');
    expect(
      failed.copyWith(clearError: true).toJson(),
      isNot(contains('error')),
    );
  });

  test("the channel's address follows the server's", () {
    expect(
      syncUrl(Uri.parse('http://192.168.1.10:4650')).toString(),
      'ws://192.168.1.10:4650/api/v1/devices/connect',
    );
    expect(
      syncUrl(Uri.parse('https://music.example.com/modulo/')).toString(),
      'wss://music.example.com/modulo/api/v1/devices/connect',
    );
  });
}
