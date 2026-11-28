import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/page_stack.dart';

/// What [QueueItem.playedFrom] says of a song played from [place]'s list:
/// an album, a playlist, the favorites, an artist's popular songs or a
/// page at a link.
String? playedFromTag(Place place) => switch (place) {
  AlbumPlace() => playedFromAlbum,
  PlaylistPlace(:final id) => 'playlist:$id',
  CollectionPlace(:final id) => 'collection:$id',
  FavoritesPlace() => 'favorites',
  ArtistPlace(:final musicbrainzId, :final catalogId, :final name) =>
    'artist:${musicbrainzId ?? catalogId ?? name}',
  LinkPlace(:final link) => 'link:$link',
  _ => null,
};

/// Whether [item] was played from [place]: from the album, the playlist or
/// the other list, and not merely one of its songs played from elsewhere.
/// What a list's play button and the mark of what is playing go by.
bool isPlayedFrom(QueueItem item, Place place) => switch (place) {
  AlbumPlace(:final catalogId, :final musicbrainzId) =>
    item.playedFrom == playedFromAlbum &&
        ((catalogId != null && item.albumId == catalogId) ||
            (musicbrainzId != null &&
                item.albumMusicbrainzId == musicbrainzId)),
  _ => item.playedFrom != null && item.playedFrom == playedFromTag(place),
};
