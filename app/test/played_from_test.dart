// What a list's play button and the mark of what is playing go by: whether
// a song in the queue is from an album, a playlist or another list.

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';

const _track = Track(id: 't1', title: 'Song', artists: [], renditions: []);

void main() {
  test('an album is known by either of its IDs', () {
    const item = QueueItem(
      track: _track,
      albumTitle: 'Album',
      albumId: 'a1',
      albumMusicbrainzId: 'mb1',
      playedFrom: playedFromAlbum,
    );
    expect(isPlayedFrom(item, const AlbumPlace(catalogId: 'a1')), isTrue);
    expect(isPlayedFrom(item, const AlbumPlace(musicbrainzId: 'mb1')), isTrue);
    expect(isPlayedFrom(item, const AlbumPlace(catalogId: 'a2')), isFalse);
  });

  test('a list by what the song was played from', () {
    final fromMix = QueueItem(
      track: _track,
      albumTitle: 'Album',
      albumId: 'a1',
      playedFrom: playedFromTag(const PlaylistPlace('p1')),
    );
    expect(isPlayedFrom(fromMix, const PlaylistPlace('p1')), isTrue);
    expect(isPlayedFrom(fromMix, const PlaylistPlace('p2')), isFalse);
    expect(isPlayedFrom(fromMix, const FavouritesPlace()), isFalse);
    // Not its album: it was not played from there.
    expect(isPlayedFrom(fromMix, const AlbumPlace(catalogId: 'a1')), isFalse);
    // A song played from no list is from none.
    const alone = QueueItem(track: _track, albumTitle: 'Album');
    expect(isPlayedFrom(alone, const FavouritesPlace()), isFalse);
  });
}
