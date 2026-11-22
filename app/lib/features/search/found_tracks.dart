import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// A song found in a search that the catalog has now: its track, and the
/// album it is on.
typedef FoundTrack = ({String trackId, String? albumId});

/// The key of a MusicBrainz recording found in a search.
String recordingKey(String musicbrainzId) => 'mb:$musicbrainzId';

/// The key of a song from a link's page, or a YouTube video.
String linkKey(String source) => 'link:$source';

/// What became of songs found in searches once they were played, added or
/// hearted here, by [recordingKey] or [linkKey], so their rows say so at
/// once rather than when the search is next made.
class FoundTracks extends Notifier<Map<String, FoundTrack>> {
  @override
  Map<String, FoundTrack> build() {
    // They belong to whoever found them.
    ref.watch(serverApiProvider);
    return const {};
  }

  void learn(String key, FoundTrack found) => state = {...state, key: found};

  /// Learns each song [added] brought in, by the page it came from.
  void learnAdded(AddedFromLink added) =>
      learnSongs(added.tracks, added.sources, albumId: added.albumId);

  /// Learns each of [tracks] by the page it came from, in [sources], on
  /// [albumId] or else on its own album.
  void learnSongs(
    List<ListedTrack> tracks,
    List<String> sources, {
    String? albumId,
  }) {
    final found = {...state};
    for (var i = 0; i < tracks.length && i < sources.length; i++) {
      final source = sources[i];
      if (source.isEmpty) continue;
      found[linkKey(source)] = (
        trackId: tracks[i].track.id,
        albumId: albumId ?? tracks[i].album?.id,
      );
    }
    state = found;
  }
}

final foundTracksProvider =
    NotifierProvider<FoundTracks, Map<String, FoundTrack>>(FoundTracks.new);
