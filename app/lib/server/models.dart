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

class ServerHealth {
  const ServerHealth({required this.serverVersion});

  factory ServerHealth.fromJson(Json json) =>
      ServerHealth(serverVersion: json['server_version'] as String);

  final String serverVersion;
}
