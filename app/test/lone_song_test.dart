// A song added on its own, as from a search or the radio before its album
// is, shows the album MusicBrainz says it comes from.

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';

Json _song({Json? album, Json? releaseGroup}) => {
  'id': 'track-1',
  'title': 'Grow Back',
  'duration_ms': 201000,
  'artists': [
    {'name': 'The Happy Fits', 'join_phrase': ''},
  ],
  'renditions': <Json>[],
  'album': album,
  'release_group': ?releaseGroup,
};

void main() {
  test('a song on no album of the catalog shows the album it comes from', () {
    final listed = ListedTrack.fromJson(
      _song(
        releaseGroup: {'musicbrainz_id': 'rg-12', 'title': 'Under the Shade'},
      ),
    );

    expect(listed.album, isNull);
    expect(listed.art, const ArtSource.releaseGroup('rg-12'));
    expect(listed.albumLink, (
      'Under the Shade',
      const AlbumPlace(musicbrainzId: 'rg-12'),
    ));
    // As the device keeps it to show offline.
    final kept = ListedTrack.fromJson(listed.toJson());
    expect(kept.releaseGroup?.title, 'Under the Shade');
    expect(kept.art, const ArtSource.releaseGroup('rg-12'));
  });

  test('a song on an album of the catalog shows that album', () {
    final listed = ListedTrack.fromJson(
      _song(album: {'id': 'album-1', 'title': 'Under the Shade'}),
    );

    expect(listed.releaseGroup, isNull);
    expect(listed.art, const ArtSource.album('album-1'));
    expect(listed.albumLink?.$2, const AlbumPlace(catalogId: 'album-1'));
    expect(listed.toJson().containsKey('release_group'), isFalse);
  });

  test('a song on no album at all shows none', () {
    final listed = ListedTrack.fromJson(_song());

    expect(listed.art, isNull);
    expect(listed.albumLink, isNull);
  });
}
