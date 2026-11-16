/// The parts of the Modulo server's catalog API that the app reads.
library;

typedef Json = Map<String, dynamic>;

List<T> _list<T>(Object? value, T Function(Json) parse) => [
  for (final item in value as List<dynamic>) parse(item as Json),
];

/// Renders a credit list the way it is printed, e.g. "A feat. B".
String _displayCredit(List<ArtistCredit> artists) =>
    artists.map((credit) => '${credit.name}${credit.joinPhrase}').join();

/// One entry in an artist credit such as "A feat. B".
class ArtistCredit {
  const ArtistCredit({
    required this.artistId,
    required this.name,
    required this.joinPhrase,
  });

  factory ArtistCredit.fromJson(Json json) => ArtistCredit(
    artistId: json['artist_id'] as String,
    name: json['name'] as String,
    joinPhrase: json['join_phrase'] as String,
  );

  final String artistId;
  final String name;
  final String joinPhrase;
}

/// One playable version of a track.
class Rendition {
  const Rendition({
    required this.id,
    required this.codec,
    required this.lossless,
    this.bitrateKbps,
  });

  factory Rendition.fromJson(Json json) => Rendition(
    id: json['id'] as String,
    codec: json['codec'] as String,
    lossless: json['lossless'] as bool,
    bitrateKbps: json['bitrate_kbps'] as int?,
  );

  final String id;
  final String codec;
  final bool lossless;
  final int? bitrateKbps;
}

class Track {
  const Track({
    required this.id,
    required this.title,
    required this.artists,
    required this.renditions,
    this.duration,
  });

  factory Track.fromJson(Json json) {
    final durationMs = json['duration_ms'] as int?;
    return Track(
      id: json['id'] as String,
      title: json['title'] as String,
      duration: durationMs == null ? null : Duration(milliseconds: durationMs),
      artists: _list(json['artists'], ArtistCredit.fromJson),
      renditions: _list(json['renditions'], Rendition.fromJson),
    );
  }

  final String id;
  final String title;
  final Duration? duration;
  final List<ArtistCredit> artists;

  /// Available audio, best quality first. Empty when the server has none.
  final List<Rendition> renditions;

  String get artist => _displayCredit(artists);

  bool get isPlayable => renditions.isNotEmpty;
}

/// A track at its place on an album.
class AlbumTrack {
  const AlbumTrack({
    required this.disc,
    required this.position,
    required this.track,
  });

  factory AlbumTrack.fromJson(Json json) => AlbumTrack(
    disc: json['disc'] as int,
    position: json['position'] as int,
    track: Track.fromJson(json),
  );

  final int disc;
  final int position;
  final Track track;
}

class Album {
  const Album({
    required this.id,
    required this.title,
    required this.artists,
    this.kind,
    this.firstReleaseDate,
  });

  factory Album.fromJson(Json json) => Album(
    id: json['id'] as String,
    title: json['title'] as String,
    kind: json['kind'] as String?,
    firstReleaseDate: json['first_release_date'] as String?,
    artists: _list(json['artists'], ArtistCredit.fromJson),
  );

  final String id;
  final String title;

  /// Album, Single, EP, ... when known.
  final String? kind;

  /// `YYYY`, `YYYY-MM` or `YYYY-MM-DD`, when known.
  final String? firstReleaseDate;
  final List<ArtistCredit> artists;

  String get artist => _displayCredit(artists);

  String? get year {
    final date = firstReleaseDate;
    return date == null || date.length < 4 ? null : date.substring(0, 4);
  }
}

class AlbumDetail {
  const AlbumDetail({required this.album, required this.tracks});

  factory AlbumDetail.fromJson(Json json) => AlbumDetail(
    album: Album.fromJson(json),
    tracks: _list(json['tracks'], AlbumTrack.fromJson),
  );

  final Album album;
  final List<AlbumTrack> tracks;
}

/// The album a track is from, for when the track is shown away from it.
class AlbumRef {
  const AlbumRef({required this.id, required this.title});

  factory AlbumRef.fromJson(Json json) =>
      AlbumRef(id: json['id'] as String, title: json['title'] as String);

  final String id;
  final String title;
}

/// A track as it stands in someone's favourites or in a playlist: by
/// itself, so it says which album it is from.
class ListedTrack {
  const ListedTrack({required this.track, this.album});

  factory ListedTrack.fromJson(Json json) {
    final album = json['album'] as Json?;
    return ListedTrack(
      track: Track.fromJson(json),
      album: album == null ? null : AlbumRef.fromJson(album),
    );
  }

  final Track track;

  /// `null` for a track that is on no album.
  final AlbumRef? album;
}

class Playlist {
  const Playlist({
    required this.id,
    required this.name,
    required this.trackCount,
  });

  factory Playlist.fromJson(Json json) => Playlist(
    id: json['id'] as String,
    name: json['name'] as String,
    trackCount: json['track_count'] as int,
  );

  final String id;
  final String name;
  final int trackCount;
}

/// A track at its place in a playlist.
class PlaylistEntry {
  const PlaylistEntry({required this.entryId, required this.listed});

  factory PlaylistEntry.fromJson(Json json) => PlaylistEntry(
    entryId: json['entry_id'] as String,
    listed: ListedTrack.fromJson(json),
  );

  /// Identifies this place in the playlist, as opposed to the track, which
  /// can be in a playlist more than once.
  final String entryId;
  final ListedTrack listed;
}

class PlaylistDetail {
  const PlaylistDetail({required this.playlist, required this.entries});

  factory PlaylistDetail.fromJson(Json json) => PlaylistDetail(
    playlist: Playlist.fromJson(json),
    entries: _list(json['tracks'], PlaylistEntry.fromJson),
  );

  final Playlist playlist;

  /// In playing order.
  final List<PlaylistEntry> entries;
}

/// What a search of MusicBrainz found, best match first.
class SearchResults<T> {
  const SearchResults({required this.items, required this.isPartial});

  factory SearchResults.fromJson(Json json, T Function(Json) parse) =>
      SearchResults(
        items: _list(json['items'], parse),
        isPartial: json['partial'] as bool? ?? false,
      );

  final List<T> items;

  /// Whether more matched than the server could look at, so that the best
  /// match may be missing. Searching for a title together with its artist is
  /// the way to reach it.
  final bool isPartial;
}

/// An album MusicBrainz knows, which may or may not be in the library yet.
class AlbumSearchResult {
  const AlbumSearchResult({
    required this.musicbrainzId,
    required this.title,
    required this.artist,
    this.kind,
    this.firstReleaseDate,
    this.catalogId,
  });

  factory AlbumSearchResult.fromJson(Json json) => AlbumSearchResult(
    musicbrainzId: json['musicbrainz_id'] as String,
    title: json['title'] as String,
    artist: json['artist'] as String,
    kind: json['kind'] as String?,
    firstReleaseDate: json['first_release_date'] as String?,
    catalogId: json['catalog_id'] as String?,
  );

  /// What to give [ServerApi.importAlbum] to add this album.
  final String musicbrainzId;
  final String title;
  final String artist;

  /// Album, Single, EP, ... when known.
  final String? kind;

  /// `YYYY`, `YYYY-MM` or `YYYY-MM-DD`, when known.
  final String? firstReleaseDate;

  /// The album's ID in the library, if it was there when the search ran.
  final String? catalogId;

  String? get year {
    final date = firstReleaseDate;
    return date == null || date.length < 4 ? null : date.substring(0, 4);
  }
}

/// A song MusicBrainz knows, and the album to add in order to get it.
class TrackSearchResult {
  const TrackSearchResult({
    required this.musicbrainzId,
    required this.title,
    required this.artist,
    this.duration,
    this.album,
  });

  factory TrackSearchResult.fromJson(Json json) {
    final durationMs = json['duration_ms'] as int?;
    final album = json['album'] as Json?;
    return TrackSearchResult(
      musicbrainzId: json['musicbrainz_id'] as String,
      title: json['title'] as String,
      artist: json['artist'] as String,
      duration: durationMs == null ? null : Duration(milliseconds: durationMs),
      album: album == null ? null : TrackSearchAlbum.fromJson(album),
    );
  }

  final String musicbrainzId;
  final String title;
  final String artist;
  final Duration? duration;

  /// `null` when MusicBrainz lists the song on no album.
  final TrackSearchAlbum? album;
}

class TrackSearchAlbum {
  const TrackSearchAlbum({
    required this.musicbrainzId,
    required this.title,
    this.catalogId,
  });

  factory TrackSearchAlbum.fromJson(Json json) => TrackSearchAlbum(
    musicbrainzId: json['musicbrainz_id'] as String,
    title: json['title'] as String,
    catalogId: json['catalog_id'] as String?,
  );

  /// What to give [ServerApi.importAlbum] to add this album.
  final String musicbrainzId;
  final String title;

  /// The album's ID in the library, if it was there when the search ran.
  final String? catalogId;
}

/// Where the server has got to in fetching audio for a track that has none.
enum FetchState {
  /// Waiting its turn.
  queued,

  /// Being looked for and fetched right now.
  running,

  /// Tried, without success.
  failed,
}

class TrackFetch {
  const TrackFetch({required this.state, this.error});

  final FetchState state;

  /// Why it failed, in the server's words.
  final String? error;

  /// Whether audio may yet arrive without anyone asking again.
  bool get isWaiting => state != FetchState.failed;
}

/// How the server's fetching of audio stands for one album.
class AlbumFetch {
  const AlbumFetch({required this.isAvailable, required this.tracks});

  factory AlbumFetch.fromJson(Json json) {
    final tracks = <String, TrackFetch>{};
    for (final item in json['tracks'] as List<dynamic>) {
      final track = item as Json;
      // A state this version of the app does not know is not shown.
      final state = FetchState.values.asNameMap()[track['state']];
      if (state == null) continue;
      tracks[track['track_id'] as String] = TrackFetch(
        state: state,
        error: track['error'] as String?,
      );
    }
    return AlbumFetch(isAvailable: json['available'] as bool, tracks: tracks);
  }

  /// Whether the server has anywhere to fetch audio from.
  final bool isAvailable;

  /// By track ID: the tracks that are waiting for audio, or were last tried
  /// without success. Tracks that have audio, and tracks nobody has asked
  /// for, are not in it.
  final Map<String, TrackFetch> tracks;

  /// How many tracks audio may yet arrive for.
  int get waiting => tracks.values.where((track) => track.isWaiting).length;
}

class ServerHealth {
  const ServerHealth({required this.serverVersion});

  factory ServerHealth.fromJson(Json json) =>
      ServerHealth(serverVersion: json['server_version'] as String);

  final String serverVersion;
}

/// An account on the server.
class User {
  const User({required this.id, required this.username, required this.isAdmin});

  factory User.fromJson(Json json) => User(
    id: json['id'] as String,
    username: json['username'] as String,
    isAdmin: json['is_admin'] as bool,
  );

  final String id;
  final String username;
  final bool isAdmin;

  Json toJson() => {'id': id, 'username': username, 'is_admin': isAdmin};
}

/// The result of signing in: who as, and the token that proves it.
class SignedIn {
  const SignedIn({required this.token, required this.user});

  factory SignedIn.fromJson(Json json) => SignedIn(
    token: json['token'] as String,
    user: User.fromJson(json['user'] as Json),
  );

  final String token;
  final User user;
}
