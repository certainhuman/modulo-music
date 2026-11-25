import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/page_stack.dart';

/// What [QueueItem.playedFrom] says of a song played from [place]'s list:
/// a playlist, the favourites, an artist's popular songs or a page at a
/// link. `null` for an album, whose songs are known by the album.
String? playedFromTag(Place place) => switch (place) {
  PlaylistPlace(:final id) => 'playlist:$id',
  FavouritesPlace() => 'favourites',
  ArtistPlace(:final musicbrainzId, :final catalogId, :final name) =>
    'artist:${musicbrainzId ?? catalogId ?? name}',
  LinkPlace(:final link) => 'link:$link',
  _ => null,
};

/// Whether [item] is from [place]: one of an album's songs, however it came
/// to play, or a song played from a list. What a list's play button and the
/// mark of what is playing go by.
bool isPlayedFrom(QueueItem item, Place place) => switch (place) {
  AlbumPlace(:final catalogId, :final musicbrainzId) =>
    (catalogId != null && item.albumId == catalogId) ||
        (musicbrainzId != null && item.albumMusicbrainzId == musicbrainzId),
  _ => item.playedFrom != null && item.playedFrom == playedFromTag(place),
};
