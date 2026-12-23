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
    required this.name,
    this.joinPhrase = '',
    this.artistId,
    this.musicbrainzId,
  });

  factory ArtistCredit.fromJson(Json json) => ArtistCredit(
    artistId: json['artist_id'] as String?,
    musicbrainzId: json['musicbrainz_id'] as String?,
    name: json['name'] as String,
    joinPhrase: json['join_phrase'] as String? ?? '',
  );

  /// The artist in the catalog; `null` for music not added yet.
  final String? artistId;

  /// The artist in MusicBrainz, when known: what their page is found by.
  final String? musicbrainzId;

  /// The name as credited.
  final String name;

  /// Text between this credit and the next, e.g. `" feat. "`.
  final String joinPhrase;

  /// Whether there is a page to open for this artist.
  bool get canOpen => artistId != null || musicbrainzId != null;

  Json toJson() => {
    'artist_id': ?artistId,
    'musicbrainz_id': ?musicbrainzId,
    'name': name,
    'join_phrase': joinPhrase,
  };
}

/// A time the server gives in Unix seconds.
DateTime? _time(Object? seconds) => seconds is int
    ? DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true)
    : null;

/// Credits as a list of one, for when only the printed credit is known.
List<ArtistCredit> _creditsOf(Json json) => switch (json['artists']) {
  final List<dynamic> artists => _list(artists, ArtistCredit.fromJson),
  _ => [ArtistCredit(name: json['artist'] as String)],
};

/// One playable version of a track.
class Rendition {
  const Rendition({
    required this.id,
    required this.codec,
    required this.lossless,
    this.bitrateKbps,
    this.sampleRateHz,
    this.bitDepth,
    this.loudnessLufs,
    this.truePeakDbtp,
    this.levels = false,
  });

  factory Rendition.fromJson(Json json) => Rendition(
    id: json['id'] as String,
    codec: json['codec'] as String,
    lossless: json['lossless'] as bool,
    bitrateKbps: json['bitrate_kbps'] as int?,
    sampleRateHz: json['sample_rate_hz'] as int?,
    bitDepth: json['bit_depth'] as int?,
    loudnessLufs: (json['loudness_lufs'] as num?)?.toDouble(),
    truePeakDbtp: (json['true_peak_dbtp'] as num?)?.toDouble(),
    levels: json['levels'] as bool? ?? false,
  );

  final String id;
  final String codec;
  final bool lossless;
  final int? bitrateKbps;
  final int? sampleRateHz;
  final int? bitDepth;

  /// "FLAC · 16-bit, 44.1 kHz", "Opus · 130 kbps".
  String get description => describeQuality(
    codec: codec,
    lossless: lossless,
    bitrateKbps: bitrateKbps,
    sampleRateHz: sampleRateHz,
    bitDepth: bitDepth,
  );

  /// How loud the audio is (EBU R 128 integrated loudness), once the server
  /// has measured it.
  final double? loudnessLufs;

  /// Its highest true peak, once measured. 0 is full scale.
  final double? truePeakDbtp;

  /// Whether the server has worked out how loud each band of its audio is
  /// from moment to moment, which the bars behind the player are drawn
  /// from.
  final bool levels;

  Json toJson() => {
    'id': id,
    'codec': codec,
    'lossless': lossless,
    'bitrate_kbps': bitrateKbps,
    'sample_rate_hz': sampleRateHz,
    'bit_depth': bitDepth,
    'loudness_lufs': loudnessLufs,
    'true_peak_dbtp': truePeakDbtp,
    'levels': levels,
  };
}

class Track {
  const Track({
    required this.id,
    required this.title,
    required this.artists,
    required this.renditions,
    this.duration,
    this.musicbrainzId,
  });

  factory Track.fromJson(Json json) {
    final durationMs = json['duration_ms'] as int?;
    return Track(
      id: json['id'] as String,
      title: json['title'] as String,
      duration: durationMs == null ? null : Duration(milliseconds: durationMs),
      artists: _list(json['artists'], ArtistCredit.fromJson),
      renditions: _list(json['renditions'], Rendition.fromJson),
      musicbrainzId: json['musicbrainz_id'] as String?,
    );
  }

  final String id;
  final String title;
  final Duration? duration;
  final List<ArtistCredit> artists;

  /// Its MusicBrainz recording, when known.
  final String? musicbrainzId;

  /// Available audio, best quality first. Empty when the server has none.
  final List<Rendition> renditions;

  String get artist => _displayCredit(artists);

  bool get isPlayable => renditions.isNotEmpty;

  /// The track as the server describes one, so it can be saved and read
  /// back with [Track.fromJson].
  Json toJson() => {
    'id': id,
    'title': title,
    'duration_ms': duration?.inMilliseconds,
    'artists': [for (final credit in artists) credit.toJson()],
    'renditions': [for (final rendition in renditions) rendition.toJson()],
    'musicbrainz_id': ?musicbrainzId,
  };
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
    this.musicbrainzId,
    this.addedAt,
    this.trackCount,
    this.tracksWithAudio,
  });

  factory Album.fromJson(Json json) => Album(
    id: json['id'] as String,
    title: json['title'] as String,
    kind: json['kind'] as String?,
    firstReleaseDate: json['first_release_date'] as String?,
    artists: _list(json['artists'], ArtistCredit.fromJson),
    musicbrainzId: json['musicbrainz_id'] as String?,
    addedAt: _time(json['added_at']),
    trackCount: json['track_count'] as int?,
    tracksWithAudio: json['tracks_with_audio'] as int?,
  );

  final String id;
  final String title;

  /// How many tracks it has, and how many of them the server has audio
  /// for, for an album listed as in the library.
  final int? trackCount;
  final int? tracksWithAudio;

  /// When it was added to the signed-in person's library, for an album
  /// listed as in it.
  final DateTime? addedAt;

  /// Its MusicBrainz release group, when known.
  final String? musicbrainzId;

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

  Json toJson() => {'id': id, 'title': title};
}

/// An album as MusicBrainz knows it, not in the catalog: the one a song
/// added on its own comes from.
class ReleaseGroupRef {
  const ReleaseGroupRef({required this.musicbrainzId, required this.title});

  factory ReleaseGroupRef.fromJson(Json json) => ReleaseGroupRef(
    musicbrainzId: json['musicbrainz_id'] as String,
    title: json['title'] as String,
  );

  final String musicbrainzId;
  final String title;

  Json toJson() => {'musicbrainz_id': musicbrainzId, 'title': title};
}

/// A track as it stands in someone's favorites or in a playlist: by
/// itself, so it says which album it is from.
class ListedTrack {
  const ListedTrack({required this.track, this.album, this.releaseGroup});

  factory ListedTrack.fromJson(Json json) {
    final album = json['album'] as Json?;
    final releaseGroup = json['release_group'] as Json?;
    return ListedTrack(
      track: Track.fromJson(json),
      album: album == null ? null : AlbumRef.fromJson(album),
      releaseGroup: releaseGroup == null
          ? null
          : ReleaseGroupRef.fromJson(releaseGroup),
    );
  }

  final Track track;

  /// `null` for a track that is on no album of the catalog.
  final AlbumRef? album;

  /// For a song on no album of the catalog, added on its own: the album it
  /// comes from, whose cover and name it shows.
  final ReleaseGroupRef? releaseGroup;

  Json toJson() => {
    ...track.toJson(),
    'album': album?.toJson(),
    if (releaseGroup case final group?) 'release_group': group.toJson(),
  };
}

/// A song on an album in the signed-in person's library.
class SavedSong {
  const SavedSong({required this.listed, this.addedAt, this.plays});

  factory SavedSong.fromJson(Json json) => SavedSong(
    listed: ListedTrack.fromJson(json),
    addedAt: _time(json['added_at']),
    plays: json['plays'] as int?,
  );

  final ListedTrack listed;

  /// When its album was added.
  final DateTime? addedAt;

  /// How often the signed-in person played it, where the server says: as
  /// it does of songs it ordered by that.
  final int? plays;
}

/// Some of the songs in the signed-in person's library that match what was
/// asked for, from [offset] on, found and ordered by the server.
class SongPage {
  const SongPage({
    required this.items,
    required this.offset,
    required this.total,
    required this.libraryTotal,
    required this.version,
  });

  factory SongPage.fromJson(Json json) => SongPage(
    items: [
      for (final item in json['items'] as List<dynamic>)
        SavedSong.fromJson(item as Json),
    ],
    offset: json['offset'] as int,
    total: json['total'] as int,
    libraryTotal: json['library_total'] as int,
    version: json['version'] as String,
  );

  final List<SavedSong> items;
  final int offset;

  /// How many songs match.
  final int total;

  /// How many songs the library has, matching or not.
  final int libraryTotal;

  /// Changes when songs come into the library or leave it, after which the
  /// songs of other pages may be elsewhere.
  final String version;
}

/// An artist in the signed-in person's library: credited on an album they
/// have saved, or followed.
class LibraryArtist {
  const LibraryArtist({
    required this.id,
    required this.name,
    required this.sortName,
    this.musicbrainzId,
    this.disambiguation,
    this.albums = 0,
    this.following = false,
  });

  factory LibraryArtist.fromJson(Json json) => LibraryArtist(
    id: json['id'] as String,
    musicbrainzId: json['musicbrainz_id'] as String?,
    name: json['name'] as String,
    sortName: json['sort_name'] as String? ?? json['name'] as String,
    disambiguation: json['disambiguation'] as String?,
    albums: json['albums'] as int? ?? 0,
    following: json['following'] as bool? ?? false,
  );

  /// The artist in the catalog.
  final String id;
  final String? musicbrainzId;
  final String name;

  /// "Beatles, The": what they are put in order by.
  final String sortName;
  final String? disambiguation;

  /// How many of their albums the library has.
  final int albums;
  final bool following;
}

class Playlist {
  const Playlist({
    required this.id,
    required this.name,
    required this.trackCount,
    this.owner = '',
    this.isOwner = true,
    this.canEdit = true,
    this.covers = const [],
    this.throughCollection = false,
  });

  factory Playlist.fromJson(Json json) => Playlist(
    id: json['id'] as String,
    name: json['name'] as String,
    trackCount: json['track_count'] as int,
    owner: json['owner'] as String? ?? '',
    // Saved by a version of the app from before playlists were shared,
    // when every playlist was the person's own.
    isOwner: json['is_owner'] as bool? ?? true,
    canEdit: json['can_edit'] as bool? ?? true,
    throughCollection: json['through_collection'] as bool? ?? false,
    // Not from a server, or a saved copy, from before playlists had them.
    covers: [
      for (final cover in json['covers'] as List<dynamic>? ?? const [])
        ?PlaylistCover.fromJson(cover as Json),
    ],
  );

  final String id;
  final String name;
  final int trackCount;

  /// The owner's username.
  final String owner;

  /// Whether it is the signed-in person's own.
  final bool isOwner;

  /// Whether the signed-in person may add, remove and move its tracks.
  final bool canEdit;

  /// Whether the signed-in person sees it only for its being in a
  /// collection they can see: it is not among their playlists.
  final bool throughCollection;

  /// The covers of its first few albums, each once, in playing order: what
  /// it is pictured by wherever it is listed.
  final List<PlaylistCover> covers;
}

/// One of the covers a playlist is pictured by: a catalog album's, or, for
/// a song on no album of the catalog, that of the album MusicBrainz says it
/// comes from.
class PlaylistCover {
  const PlaylistCover.album(String id) : albumId = id, releaseGroupId = null;

  const PlaylistCover.releaseGroup(String musicbrainzId)
    : albumId = null,
      releaseGroupId = musicbrainzId;

  /// `null` for a kind of cover this version of the app does not know.
  static PlaylistCover? fromJson(Json json) => switch (json) {
    {'album': final String id} => PlaylistCover.album(id),
    {'release_group': final String id} => PlaylistCover.releaseGroup(id),
    _ => null,
  };

  final String? albumId;

  /// The album's MusicBrainz release group.
  final String? releaseGroupId;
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
  const SearchResults({
    required this.items,
    required this.isPartial,
    this.youtubeMusic = const [],
    this.youtubeMusicAlbums = const [],
  });

  factory SearchResults.fromJson(Json json, T Function(Json) parse) =>
      SearchResults(
        items: _list(json['items'], parse),
        isPartial: json['partial'] as bool? ?? false,
        // Only song searches have them.
        youtubeMusic: json['youtube_music'] == null
            ? const []
            : _list(json['youtube_music'], YoutubeMusicSong.fromJson),
        // Only album searches have them.
        youtubeMusicAlbums: json['youtube_music_albums'] == null
            ? const []
            : _list(json['youtube_music_albums'], YoutubeMusicAlbum.fromJson),
      );

  final List<T> items;

  /// For a song search: songs YouTube Music has that MusicBrainz did not
  /// find, cleaned up, each once, best first.
  final List<YoutubeMusicSong> youtubeMusic;

  /// For an album search: albums YouTube Music has that MusicBrainz did not
  /// find, best first.
  final List<YoutubeMusicAlbum> youtubeMusicAlbums;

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
    this.artists = const [],
    this.kind,
    this.firstReleaseDate,
    this.catalogId,
  });

  factory AlbumSearchResult.fromJson(Json json) => AlbumSearchResult(
    musicbrainzId: json['musicbrainz_id'] as String,
    title: json['title'] as String,
    artist: json['artist'] as String,
    artists: _creditsOf(json),
    kind: json['kind'] as String?,
    firstReleaseDate: json['first_release_date'] as String?,
    catalogId: json['catalog_id'] as String?,
  );

  /// What to give [ServerApi.importAlbum] to add this album.
  final String musicbrainzId;
  final String title;
  final String artist;

  /// Each artist credited, to open their page by.
  final List<ArtistCredit> artists;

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
    this.artists = const [],
    this.duration,
    this.album,
    this.trackId,
  });

  factory TrackSearchResult.fromJson(Json json) {
    final durationMs = json['duration_ms'] as int?;
    final album = json['album'] as Json?;
    return TrackSearchResult(
      musicbrainzId: json['musicbrainz_id'] as String,
      title: json['title'] as String,
      artist: json['artist'] as String,
      artists: _creditsOf(json),
      duration: durationMs == null ? null : Duration(milliseconds: durationMs),
      album: album == null ? null : TrackSearchAlbum.fromJson(album),
      trackId: json['track_id'] as String?,
    );
  }

  final String musicbrainzId;
  final String title;
  final String artist;

  /// Each artist credited, to open their page by.
  final List<ArtistCredit> artists;
  final Duration? duration;

  /// `null` when MusicBrainz lists the song on no album.
  final TrackSearchAlbum? album;

  /// The catalog's track for it, if it has been played or added before.
  final String? trackId;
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
  const TrackFetch({required this.state, this.error, this.finishedAt});

  final FetchState state;

  /// Why it failed, in the server's words.
  final String? error;

  /// When it failed. Older servers do not say.
  final DateTime? finishedAt;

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
        finishedAt: _unixTime(track['finished_at']),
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
    token: json['token'] as String?,
    user: User.fromJson(json['user'] as Json),
  );

  /// `null` when a web browser was signed in with a cookie instead.
  final String? token;
  final User user;
}

enum SourceLane { fill, upgrade }

enum SourceFieldKind { url, text, folder, minutes, choice, count }

/// One thing a source of audio needs to know.
class SourceField {
  const SourceField({
    required this.key,
    required this.label,
    required this.help,
    required this.kind,
    required this.secret,
    required this.required,
    required this.isSet,
    this.choices = const [],
    this.value,
    this.fallback,
  });

  factory SourceField.fromJson(Json json) => SourceField(
    key: json['key'] as String,
    label: json['label'] as String,
    help: json['help'] as String,
    kind: SourceFieldKind.values.firstWhere(
      (kind) => kind.name == json['kind'],
      orElse: () => SourceFieldKind.text,
    ),
    // Servers from before choices leave them out.
    choices: (json['choices'] as List<dynamic>? ?? const []).cast<String>(),
    secret: json['secret'] as bool,
    required: json['required'] as bool,
    isSet: json['is_set'] as bool,
    value: json['value'] as String?,
    fallback: json['fallback'] as String?,
  );

  final String key;
  final String label;
  final String help;
  final SourceFieldKind kind;

  /// What a [SourceFieldKind.choice] may be.
  final List<String> choices;

  /// Never shown once set, such as an API key.
  final bool secret;
  final bool required;
  final bool isSet;

  /// The setting, unless it is secret or not set.
  final String? value;

  /// What is used while it is not set, where the server says.
  final String? fallback;
}

/// A source of audio, as the server's administrator has set it up.
class SourceInfo {
  const SourceInfo({
    required this.key,
    required this.name,
    required this.about,
    required this.lane,
    required this.enabled,
    required this.available,
    required this.fields,
    this.unavailableReason,
  });

  factory SourceInfo.fromJson(Json json) => SourceInfo(
    key: json['key'] as String,
    name: json['name'] as String,
    about: json['about'] as String,
    lane: json['lane'] == 'upgrade' ? SourceLane.upgrade : SourceLane.fill,
    enabled: json['enabled'] as bool,
    available: json['available'] as bool,
    unavailableReason: json['unavailable_reason'] as String?,
    fields: _list(json['fields'], SourceField.fromJson),
  );

  final String key;
  final String name;
  final String about;
  final SourceLane lane;
  final bool enabled;

  /// Whether it is set up enough to be used; if not, [unavailableReason]
  /// says why.
  final bool available;
  final String? unavailableReason;
  final List<SourceField> fields;
}

/// A service the server asks for metadata, pictures or lyrics, as the
/// server's administrator has set it up.
class MetadataService {
  const MetadataService({
    required this.key,
    required this.name,
    required this.purpose,
    required this.about,
    required this.optional,
    required this.enabled,
    required this.fields,
    this.address,
  });

  factory MetadataService.fromJson(Json json) => MetadataService(
    key: json['key'] as String,
    name: json['name'] as String,
    purpose: json['purpose'] as String,
    about: json['about'] as String,
    optional: json['optional'] as bool,
    enabled: json['enabled'] as bool,
    address: json['address'] as String?,
    fields: _list(json['fields'], SourceField.fromJson),
  );

  final String key;
  final String name;

  /// What it gives, in a few words.
  final String purpose;
  final String about;

  /// Whether it can be turned off. MusicBrainz cannot.
  final bool optional;
  final bool enabled;

  /// Where it is asked, for those whose address can be set.
  final String? address;
  final List<SourceField> fields;
}

/// How trying a source went.
class SourceCheck {
  const SourceCheck({required this.ok, required this.message});

  factory SourceCheck.fromJson(Json json) =>
      SourceCheck(ok: json['ok'] as bool, message: json['message'] as String);

  final bool ok;
  final String message;
}

/// How audio is encoded, as briefly as people need it: "FLAC · 24-bit,
/// 96 kHz", "Opus · 130 kbps".
String describeQuality({
  required String codec,
  required bool lossless,
  int? bitrateKbps,
  int? sampleRateHz,
  int? bitDepth,
}) {
  final name = switch (codec) {
    'flac' ||
    'alac' ||
    'aac' ||
    'wav' ||
    'aiff' ||
    'ape' ||
    'mp3' => codec.toUpperCase(),
    'opus' => 'Opus',
    'vorbis' => 'Vorbis',
    'wavpack' => 'WavPack',
    'musepack' => 'Musepack',
    _ => codec,
  };
  final details = [
    if (lossless && bitDepth != null) '$bitDepth-bit',
    if (lossless && sampleRateHz != null)
      '${(sampleRateHz / 1000).toStringAsFixed(sampleRateHz % 1000 == 0 ? 0 : 1)} kHz',
    if (!lossless && bitrateKbps != null) '$bitrateKbps kbps',
  ];
  return details.isEmpty ? name : '$name · ${details.join(', ')}';
}

/// Where looking for better audio for a track has got to.
enum UpgradeState {
  queued,
  running,
  done,
  failed,

  /// Someone stopped it.
  stopped;

  /// Waiting or under way.
  bool get isBusy => this == queued || this == running;
}

/// What the server is doing for an upgrade that waits or is under way.
enum UpgradeStep {
  /// Waiting for the sources to be asked what they have.
  waiting,

  /// Asking them.
  searching,

  /// Something better was found, and waits its turn to download.
  found,

  /// A source is downloading it.
  fetching,

  /// Reading what arrived, and putting it in place of the old audio.
  checking,
}

/// Where a source says a download stands.
enum TransferState {
  /// Asked for; not started yet.
  starting,

  /// Waiting its turn, in the sharer's queue or the source's own.
  queued,

  /// A torrent finding out what it holds.
  metadata,

  /// Nobody sharing it can be reached right now.
  stalled,
  downloading,
}

DateTime? _unixTime(Object? seconds) =>
    seconds is int ? DateTime.fromMillisecondsSinceEpoch(seconds * 1000) : null;

String? _quality(Object? quality) => switch (quality) {
  final Json quality => describeQuality(
    codec: quality['codec'] as String,
    lossless: quality['lossless'] as bool,
    bitrateKbps: quality['bitrate_kbps'] as int?,
    sampleRateHz: quality['sample_rate_hz'] as int?,
    bitDepth: quality['bit_depth'] as int?,
  ),
  _ => null,
};

/// Where a source says a download stands, as far as it says.
class UpgradeTransfer {
  const UpgradeTransfer({
    required this.state,
    this.place,
    this.remote = false,
    this.doneBytes,
    this.totalBytes,
    this.bytesPerSecond,
    this.peers,
  });

  /// `null` for a state this version of the app does not know.
  static UpgradeTransfer? fromJson(Json json) {
    final state = TransferState.values.asNameMap()[json['state']];
    if (state == null) return null;
    return UpgradeTransfer(
      state: state,
      place: json['place'] as int?,
      remote: json['remote'] as bool? ?? false,
      doneBytes: json['done_bytes'] as int?,
      totalBytes: json['total_bytes'] as int?,
      bytesPerSecond: json['bytes_per_second'] as int?,
      peers: json['peers'] as int?,
    );
  }

  final TransferState state;

  /// While queued: its place, where the source says.
  final int? place;

  /// While queued: in the sharer's queue, rather than the source's own.
  final bool remote;
  final int? doneBytes;
  final int? totalBytes;
  final int? bytesPerSecond;

  /// How many are sharing it, where the source says.
  final int? peers;

  /// How much has arrived, from 0 to 1, where that is known.
  double? get fraction {
    final done = doneBytes;
    final total = totalBytes;
    if (done == null || total == null || total <= 0) return null;
    return (done / total).clamp(0.0, 1.0);
  }
}

/// A copy being fetched, or given up on.
class UpgradeCopy {
  const UpgradeCopy({
    required this.source,
    required this.sourceName,
    required this.title,
    this.quality,
    this.sizeBytes,
    this.detail,
  });

  factory UpgradeCopy.fromJson(Json json) => UpgradeCopy(
    source: json['source'] as String,
    sourceName: json['source_name'] as String,
    title: json['title'] as String,
    quality: _quality(json['quality']),
    sizeBytes: json['size_bytes'] as int?,
    detail: json['detail'] as String?,
  );

  final String source;
  final String sourceName;
  final String title;

  /// As [describeQuality] puts it, where the source said.
  final String? quality;
  final int? sizeBytes;

  /// Who or what offers it: a Soulseek user, a torrent's indexer.
  final String? detail;
}

/// A copy given up on, and why.
class UpgradeTried {
  const UpgradeTried({required this.copy, required this.reason});

  factory UpgradeTried.fromJson(Json json) => UpgradeTried(
    copy: UpgradeCopy.fromJson(json),
    reason: json['reason'] as String,
  );

  final UpgradeCopy copy;
  final String reason;
}

/// Where an upgrade that waits or is under way has got to.
class UpgradeStage {
  const UpgradeStage({
    required this.step,
    this.ahead,
    this.since,
    this.copy,
    this.attempt,
    this.attempts,
    this.givesUpAt,
    this.transfer,
  });

  /// `null` for a step this version of the app does not know.
  static UpgradeStage? fromJson(Object? value) {
    if (value is! Json) return null;
    final step = UpgradeStep.values.asNameMap()[value['step']];
    if (step == null) return null;
    final copy = value['copy'] as Json?;
    final transfer = value['transfer'] as Json?;
    return UpgradeStage(
      step: step,
      ahead: value['ahead'] as int?,
      since: _unixTime(value['since']),
      copy: copy == null ? null : UpgradeCopy.fromJson(copy),
      attempt: value['attempt'] as int?,
      attempts: value['attempts'] as int?,
      givesUpAt: _unixTime(value['gives_up_at']),
      transfer: transfer == null ? null : UpgradeTransfer.fromJson(transfer),
    );
  }

  final UpgradeStep step;

  /// While waiting or found: how many requests are before it.
  final int? ahead;

  /// When the step began, where known.
  final DateTime? since;

  /// While fetching or checking: the copy, which try it is of how many at
  /// most, and when its source gives up on it.
  final UpgradeCopy? copy;
  final int? attempt;
  final int? attempts;
  final DateTime? givesUpAt;

  /// While fetching: where the source says the download stands.
  final UpgradeTransfer? transfer;
}

/// How the latest request for better audio for a track stands.
class UpgradeStatus {
  const UpgradeStatus({
    this.state,
    this.error,
    this.stage,
    this.tried = const [],
    this.replaced,
    this.requestedAt,
    this.finishedAt,
    this.canStop = false,
  });

  factory UpgradeStatus.fromJson(Json json) => UpgradeStatus(
    state: UpgradeState.values.asNameMap()[json['state']],
    error: json['error'] as String?,
    stage: UpgradeStage.fromJson(json['stage']),
    // Older servers, and the album's view, say nothing of copies tried.
    tried: _list(json['tried'] ?? const <Object>[], UpgradeTried.fromJson),
    replaced: _quality(json['replaced']),
    requestedAt: _unixTime(json['requested_at']),
    finishedAt: _unixTime(json['finished_at']),
    canStop: json['can_stop'] as bool? ?? false,
  );

  /// `null` if nobody has asked, or the server said a state this version
  /// of the app does not know.
  final UpgradeState? state;

  /// Why it failed, in the server's words.
  final String? error;

  /// While it waits or is under way.
  final UpgradeStage? stage;

  /// The copies given up on, in order.
  final List<UpgradeTried> tried;

  /// Once done: the audio it replaced, as [describeQuality] puts it.
  final String? replaced;
  final DateTime? requestedAt;
  final DateTime? finishedAt;

  /// Whether this person may stop it.
  final bool canStop;

  bool get isBusy => state?.isBusy ?? false;
}

/// Something a source offered as better audio for a track.
class UpgradeOffer {
  const UpgradeOffer({
    required this.source,
    required this.sourceName,
    required this.id,
    required this.title,
    required this.better,
    required this.chosen,
    this.quality,
    this.sizeBytes,
    this.detail,
  });

  factory UpgradeOffer.fromJson(Json json) => UpgradeOffer(
    source: json['source'] as String,
    sourceName: json['source_name'] as String,
    id: json['id'] as String,
    title: json['title'] as String,
    better: json['better'] as bool,
    chosen: json['chosen'] as bool,
    sizeBytes: json['size_bytes'] as int?,
    detail: json['detail'] as String?,
    quality: _quality(json['quality']),
  );

  final String source;
  final String sourceName;
  final String id;
  final String title;

  /// Better than the track's audio now, by what the source says.
  final bool better;

  /// Being fetched, or was.
  final bool chosen;

  /// As [describeQuality] puts it.
  final String? quality;
  final int? sizeBytes;

  /// Who or what offers it.
  final String? detail;
}

/// Where looking for better audio for a track stands, and what was found.
class TrackUpgrade {
  const TrackUpgrade({
    required this.isAvailable,
    required this.offers,
    this.current,
    this.status = const UpgradeStatus(),
  });

  factory TrackUpgrade.fromJson(Json json) {
    final current = json['current'] as Json?;
    return TrackUpgrade(
      isAvailable: json['available'] as bool,
      current: current == null ? null : Rendition.fromJson(current),
      offers: _list(json['offers'], UpgradeOffer.fromJson),
      status: UpgradeStatus.fromJson(json),
    );
  }

  /// Whether the server has anywhere to look.
  final bool isAvailable;

  /// The track's best audio now.
  final Rendition? current;
  final List<UpgradeOffer> offers;
  final UpgradeStatus status;

  /// The latest request's state; `null` if nobody has asked.
  UpgradeState? get state => status.state;
  String? get error => status.error;
  bool get isBusy => status.isBusy;
}

/// How looking for better audio stands for an album's tracks.
class AlbumUpgrade {
  const AlbumUpgrade({required this.isAvailable, required this.tracks});

  factory AlbumUpgrade.fromJson(Json json) {
    final tracks = <String, UpgradeStatus>{};
    for (final item in json['tracks'] as List<dynamic>) {
      final track = item as Json;
      final status = UpgradeStatus.fromJson(track);
      // A state this version of the app does not know is not shown.
      if (status.state == null) continue;
      tracks[track['track_id'] as String] = status;
    }
    return AlbumUpgrade(isAvailable: json['available'] as bool, tracks: tracks);
  }

  final bool isAvailable;

  /// By track ID: the tracks whose latest upgrade waits, is under way,
  /// failed or was stopped.
  final Map<String, UpgradeStatus> tracks;

  /// How many are waiting or under way.
  int get waiting => tracks.values.where((track) => track.isBusy).length;
}

/// An upgrade in someone's list: the track, and how its upgrade stands.
class UpgradeItem {
  const UpgradeItem({required this.listed, required this.status});

  factory UpgradeItem.fromJson(Json json) => UpgradeItem(
    listed: ListedTrack.fromJson(json),
    status: UpgradeStatus.fromJson(json['upgrade'] as Json),
  );

  final ListedTrack listed;
  final UpgradeStatus status;

  /// The track's best audio as the server has it now, as [describeQuality]
  /// puts it. Newer than a list of tracks loaded before the upgrade ended,
  /// so what is said of how it ended comes from here.
  String? get audio => listed.track.renditions.firstOrNull?.description;
}

/// The upgrades someone asked for that wait or are under way, and those
/// that ended in the last week, newest first.
class Upgrades {
  const Upgrades({this.isAvailable = false, this.items = const []});

  factory Upgrades.fromJson(Json json) => Upgrades(
    isAvailable: json['available'] as bool? ?? false,
    items: [
      for (final item in _list(json['items'], UpgradeItem.fromJson))
        if (item.status.state != null) item,
    ],
  );

  final bool isAvailable;
  final List<UpgradeItem> items;

  /// Those waiting or under way.
  Iterable<UpgradeItem> get busy => items.where((item) => item.status.isBusy);

  /// The latest for each track, by its ID.
  UpgradeItem? of(String trackId) {
    for (final item in items) {
      if (item.listed.track.id == trackId) return item;
    }
    return null;
  }
}

/// An album to suggest: one in the library, or one from MusicBrainz that
/// can be added.
class Suggestion {
  const Suggestion({
    required this.title,
    required this.artist,
    required this.playable,
    this.catalogId,
    this.musicbrainzId,
    this.year,
    this.released,
    this.lastPlayed,
  });

  factory Suggestion.fromJson(Json json) => Suggestion(
    catalogId: json['catalog_id'] as String?,
    musicbrainzId: json['musicbrainz_id'] as String?,
    title: json['title'] as String,
    artist: json['artist'] as String,
    year: json['year'] as String?,
    released: json['released'] as String?,
    lastPlayed: json['last_played'] as int?,
    playable: json['playable'] as bool,
  );

  /// Set when the library has it.
  final String? catalogId;
  final String? musicbrainzId;
  final String title;
  final String artist;
  final String? year;

  /// The day it came out, `YYYY-MM-DD`, for a new release.
  final String? released;

  /// The last play in Unix milliseconds, for Jump back in.
  final int? lastPlayed;

  /// Whether the server has audio for any of its tracks.
  final bool playable;
}

/// An artist to suggest.
class ArtistSuggestion {
  const ArtistSuggestion({
    required this.musicbrainzId,
    required this.name,
    this.catalogId,
  });

  factory ArtistSuggestion.fromJson(Json json) => ArtistSuggestion(
    musicbrainzId: json['musicbrainz_id'] as String,
    name: json['name'] as String,
    catalogId: json['catalog_id'] as String?,
  );

  final String musicbrainzId;
  final String name;

  /// Set when the catalog has them.
  final String? catalogId;
}

class RecommendationSection {
  const RecommendationSection({
    required this.kind,
    required this.title,
    required this.albums,
    this.artists = const [],
    this.youtubeSongs = const [],
  });

  factory RecommendationSection.fromJson(Json json) => RecommendationSection(
    kind: json['kind'] as String,
    title: json['title'] as String,
    albums: _list(json['albums'], Suggestion.fromJson),
    artists: switch (json['artists']) {
      final List<dynamic> artists => _list(artists, ArtistSuggestion.fromJson),
      _ => const [],
    },
    youtubeSongs: switch (json['songs']) {
      final List<dynamic> songs => _list(songs, YoutubeMusicSong.fromJson),
      _ => const [],
    },
  );

  /// `jump_back_in`, `new_releases`, `your_artists`, `similar_artists` or
  /// `artists_to_try`.
  final String kind;
  final String title;
  final List<Suggestion> albums;

  /// For a section of artists rather than albums.
  final List<ArtistSuggestion> artists;

  /// Songs to revisit alongside recently played albums.
  final List<YoutubeMusicSong> youtubeSongs;
}

/// Someone else on the server.
class Person {
  const Person({required this.id, required this.username});

  factory Person.fromJson(Json json) =>
      Person(id: json['id'] as String, username: json['username'] as String);

  final String id;
  final String username;
}

/// Someone a playlist is shared with.
class PlaylistShare {
  const PlaylistShare({
    required this.accountId,
    required this.username,
    required this.canEdit,
  });

  factory PlaylistShare.fromJson(Json json) => PlaylistShare(
    accountId: json['account_id'] as String,
    username: json['username'] as String,
    canEdit: json['can_edit'] as bool,
  );

  final String accountId;
  final String username;
  final bool canEdit;
}

/// What the server can do for the app.
class Capabilities {
  const Capabilities({
    this.streaming = false,
    this.upgrades = false,
    this.songPages = false,
    this.topSongs = false,
    this.imports = false,
    this.listening = false,
    this.years = false,
    this.changes = false,
  });

  factory Capabilities.fromJson(Json json) => Capabilities(
    streaming: json['streaming'] as bool? ?? false,
    upgrades: json['upgrades'] as bool? ?? false,
    songPages: json['song_pages'] as bool? ?? false,
    topSongs: json['top_songs'] as bool? ?? false,
    imports: json['imports'] as bool? ?? false,
    listening: json['listening'] as bool? ?? false,
    years: json['years'] as bool? ?? false,
    changes: json['changes'] as bool? ?? false,
  );

  /// Whether tracks without audio play by streaming them from a source.
  final bool streaming;

  /// Whether better audio can be looked for.
  final bool upgrades;

  /// Whether the library's songs can be asked for a page at a time, found
  /// and ordered by the server. Older servers send them all at once.
  final bool songPages;

  /// Whether those pages can be ordered by how often the signed-in person
  /// played each song, most first.
  final bool topSongs;

  /// Whether another service's export can be brought in: its listening
  /// history, playlists, liked songs, albums and artists.
  final bool imports;

  /// Whether it says how often the signed-in person played a song, an
  /// album or an artist, and what they listened to lately.
  final bool listening;

  /// Whether it looks back at each of the signed-in person's years once it
  /// is over.
  final bool years;

  /// Whether the devices channel tells of changes made elsewhere to the
  /// favorites, library, playlists, collections and pins, and of those
  /// missed while it was closed.
  final bool changes;
}

/// A moment the server gives in milliseconds.
DateTime? _moment(Object? milliseconds) => milliseconds is int
    ? DateTime.fromMillisecondsSinceEpoch(milliseconds, isUtc: true)
    : null;

/// A day the server gives as `YYYY-MM-DD`: the listener's own day, kept as
/// that date and no particular moment of it.
DateTime? _day(Object? day) =>
    day is String ? DateTime.tryParse('${day}T00:00:00Z') : null;

/// How often the signed-in person played something, and when first and
/// last.
class Plays {
  const Plays({this.plays = 0, this.firstPlayed, this.lastPlayed});

  factory Plays.fromJson(Json json) => Plays(
    plays: json['plays'] as int? ?? 0,
    firstPlayed: _moment(json['first_played']),
    lastPlayed: _moment(json['last_played']),
  );

  final int plays;
  final DateTime? firstPlayed;
  final DateTime? lastPlayed;
}

/// An album as its songs were played, together and each.
class AlbumPlays extends Plays {
  const AlbumPlays({
    super.plays,
    super.firstPlayed,
    super.lastPlayed,
    this.tracks = const {},
  });

  factory AlbumPlays.fromJson(Json json) {
    final all = Plays.fromJson(json);
    return AlbumPlays(
      plays: all.plays,
      firstPlayed: all.firstPlayed,
      lastPlayed: all.lastPlayed,
      tracks: {
        for (final track in json['tracks'] as List<dynamic>? ?? const [])
          if (track case {
            'track_id': final String id,
            'plays': final int plays,
          })
            id: plays,
      },
    );
  }

  /// How often each of its songs was played, by track; none for a song
  /// never played.
  final Map<String, int> tracks;
}

/// A song with how often the signed-in person played it.
class HeardTrack {
  const HeardTrack({required this.listed, required this.plays});

  factory HeardTrack.fromJson(Json json) => HeardTrack(
    listed: ListedTrack.fromJson(json),
    plays: json['plays'] as int? ?? 0,
  );

  final ListedTrack listed;
  final int plays;
}

/// An artist as their songs were played, and the most played of them.
class ArtistPlays extends Plays {
  const ArtistPlays({
    super.plays,
    super.firstPlayed,
    super.lastPlayed,
    this.top = const [],
  });

  factory ArtistPlays.fromJson(Json json) {
    final all = Plays.fromJson(json);
    return ArtistPlays(
      plays: all.plays,
      firstPlayed: all.firstPlayed,
      lastPlayed: all.lastPlayed,
      top: _list(
        json['top'] as List<dynamic>? ?? const [],
        HeardTrack.fromJson,
      ),
    );
  }

  /// The person's own most played of theirs, most first: empty until they
  /// have played enough of them.
  final List<HeardTrack> top;
}

/// A song among those most played: the catalog's track where it has one,
/// and otherwise only what it is called.
class HeardSong {
  const HeardSong({
    required this.plays,
    required this.title,
    required this.artist,
    this.track,
    this.recording,
  });

  factory HeardSong.fromJson(Json json) => HeardSong(
    plays: json['plays'] as int? ?? 0,
    title: json['title'] as String? ?? '',
    artist: json['artist'] as String? ?? '',
    track: switch (json['track']) {
      final Json track => ListedTrack.fromJson(track),
      _ => null,
    },
    recording: json['recording'] as String?,
  );

  final int plays;
  final String title;
  final String artist;
  final ListedTrack? track;

  /// Its MusicBrainz recording, for one the catalog has not got.
  final String? recording;
}

/// An artist among those most played.
class HeardArtist {
  const HeardArtist({
    required this.plays,
    required this.name,
    this.artistId,
    this.musicbrainzId,
  });

  factory HeardArtist.fromJson(Json json) => HeardArtist(
    plays: json['plays'] as int? ?? 0,
    name: json['name'] as String? ?? '',
    artistId: json['artist_id'] as String?,
    musicbrainzId: json['musicbrainz_id'] as String?,
  );

  final int plays;
  final String name;
  final String? artistId;
  final String? musicbrainzId;
}

/// An album among those most played. With neither ID it has no cover and
/// leads nowhere.
class HeardAlbum {
  const HeardAlbum({
    required this.plays,
    required this.title,
    required this.artist,
    this.albumId,
    this.releaseGroup,
  });

  factory HeardAlbum.fromJson(Json json) => HeardAlbum(
    plays: json['plays'] as int? ?? 0,
    title: json['title'] as String? ?? '',
    artist: json['artist'] as String? ?? '',
    albumId: json['album_id'] as String?,
    releaseGroup: json['release_group'] as String?,
  );

  final int plays;
  final String title;
  final String artist;
  final String? albumId;
  final String? releaseGroup;
}

/// One bar of the Listening page: a day, or a week, of the window.
class ListeningBar {
  const ListeningBar({
    required this.from,
    this.days = 1,
    this.listened = Duration.zero,
    this.plays = 0,
    this.album,
  });

  static ListeningBar? fromJson(Json json) {
    final from = _day(json['from']);
    if (from == null) return null;
    return ListeningBar(
      from: from,
      days: json['days'] as int? ?? 1,
      listened: Duration(milliseconds: json['listened_ms'] as int? ?? 0),
      plays: json['plays'] as int? ?? 0,
      album: switch (json['album']) {
        final Json album => HeardAlbum.fromJson(album),
        _ => null,
      },
    );
  }

  /// Its first day, as a date.
  final DateTime from;
  final int days;
  final Duration listened;
  final int plays;

  /// The album most played in it.
  final HeardAlbum? album;
}

/// What the signed-in person listened to over the last four weeks or six
/// months.
class Listening {
  const Listening({
    required this.window,
    this.from,
    this.to,
    this.listened = Duration.zero,
    this.estimated = false,
    this.songs = 0,
    this.artists = 0,
    this.bars = const [],
    this.songsTop = const [],
    this.artistsTop = const [],
    this.albumsTop = const [],
  });

  factory Listening.fromJson(Json json) => Listening(
    window: json['window'] as String? ?? '4w',
    from: _day(json['from']),
    to: _day(json['to']),
    listened: Duration(milliseconds: json['listened_ms'] as int? ?? 0),
    estimated: json['estimated'] as bool? ?? false,
    songs: json['songs'] as int? ?? 0,
    artists: json['artists'] as int? ?? 0,
    bars: [
      for (final bar in json['bars'] as List<dynamic>? ?? const [])
        if (bar is Json) ?ListeningBar.fromJson(bar),
    ],
    songsTop: _list(
      json['songs_top'] as List<dynamic>? ?? const [],
      HeardSong.fromJson,
    ),
    artistsTop: _list(
      json['artists_top'] as List<dynamic>? ?? const [],
      HeardArtist.fromJson,
    ),
    albumsTop: _list(
      json['albums_top'] as List<dynamic>? ?? const [],
      HeardAlbum.fromJson,
    ),
  );

  /// `4w` or `6m`.
  final String window;
  final DateTime? from;
  final DateTime? to;
  final Duration listened;

  /// Whether some of [listened] is a guess, as for plays brought in from a
  /// service that does not say how long each lasted.
  final bool estimated;
  final int songs;
  final int artists;
  final List<ListeningBar> bars;
  final List<HeardSong> songsTop;
  final List<HeardArtist> artistsTop;
  final List<HeardAlbum> albumsTop;

  /// Whether nothing at all was played in it.
  bool get isEmpty => bars.every((bar) => bar.plays == 0) && songsTop.isEmpty;
}

/// What one bar of the Listening page holds: a day's listening, or a
/// week's.
class ListeningSpan {
  const ListeningSpan({
    required this.from,
    this.days = 1,
    this.listened = Duration.zero,
    this.estimated = false,
    this.plays = 0,
    this.albums = const [],
  });

  static ListeningSpan? fromJson(Json json) {
    final from = _day(json['from']);
    if (from == null) return null;
    return ListeningSpan(
      from: from,
      days: json['days'] as int? ?? 1,
      listened: Duration(milliseconds: json['listened_ms'] as int? ?? 0),
      estimated: json['estimated'] as bool? ?? false,
      plays: json['plays'] as int? ?? 0,
      albums: _list(
        json['albums'] as List<dynamic>? ?? const [],
        HeardAlbum.fromJson,
      ),
    );
  }

  final DateTime from;
  final int days;
  final Duration listened;
  final bool estimated;
  final int plays;
  final List<HeardAlbum> albums;
}

/// A song as it was lately played, with when.
class RecentPlay {
  const RecentPlay({required this.listed, required this.playedAt});

  factory RecentPlay.fromJson(Json json) => RecentPlay(
    listed: ListedTrack.fromJson(json),
    playedAt:
        _moment(json['played_at']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
  );

  final ListedTrack listed;
  final DateTime playedAt;
}

/// A year of the signed-in person's that is over and can be looked back at.
class YearOf {
  const YearOf({required this.year, this.seen = false});

  static YearOf? fromJson(Json json) => switch (json['year']) {
    final int year => YearOf(year: year, seen: json['seen'] as bool? ?? false),
    _ => null,
  };

  final int year;

  /// Whether its summary has been opened.
  final bool seen;
}

/// A year's totals.
class YearTotal {
  const YearTotal({
    this.listened = Duration.zero,
    this.estimated = false,
    this.plays = 0,
    this.songs = 0,
    this.artists = 0,
    this.days = 0,
    this.daysInYear = 365,
  });

  factory YearTotal.fromJson(Json json) => YearTotal(
    listened: Duration(milliseconds: json['listened_ms'] as int? ?? 0),
    estimated: json['estimated'] as bool? ?? false,
    plays: json['plays'] as int? ?? 0,
    songs: json['songs'] as int? ?? 0,
    artists: json['artists'] as int? ?? 0,
    days: json['days'] as int? ?? 0,
    daysInYear: json['days_in_year'] as int? ?? 365,
  );

  final Duration listened;

  /// Whether part of [listened] is a guess.
  final bool estimated;
  final int plays;
  final int songs;
  final int artists;

  /// Days with music, of [daysInYear].
  final int days;
  final int daysInYear;
}

/// The longest run of days with music.
class YearStreak {
  const YearStreak({required this.days, required this.from, required this.to});

  static YearStreak? fromJson(Json json) {
    final from = _day(json['from']);
    final to = _day(json['to']);
    if (from == null || to == null) return null;
    return YearStreak(days: json['days'] as int? ?? 0, from: from, to: to);
  }

  final int days;
  final DateTime from;
  final DateTime to;
}

/// The year's most played song, with when.
class YearTopSong {
  const YearTopSong({
    required this.song,
    this.firstPlayed,
    this.months = const [],
    this.peakMonth = 1,
  });

  static YearTopSong? fromJson(Json json) => switch (json['song']) {
    final Json song => YearTopSong(
      song: HeardSong.fromJson(song),
      firstPlayed: _moment(json['first_played']),
      months: _counts(json['months']),
      peakMonth: json['peak_month'] as int? ?? 1,
    ),
    _ => null,
  };

  final HeardSong song;
  final DateTime? firstPlayed;

  /// Its plays in each month, January first.
  final List<int> months;

  /// The month it was played most, January 1.
  final int peakMonth;
}

/// An artist of the year, with how long they were listened to.
class YearArtist {
  const YearArtist({required this.artist, this.listened = Duration.zero});

  factory YearArtist.fromJson(Json json) => YearArtist(
    artist: HeardArtist.fromJson(json),
    listened: Duration(milliseconds: json['listened_ms'] as int? ?? 0),
  );

  final HeardArtist artist;
  final Duration listened;
}

/// One month of the year: how much was listened, and its album.
class YearMonth {
  const YearMonth({this.listened = Duration.zero, this.album});

  factory YearMonth.fromJson(Json json) => YearMonth(
    listened: Duration(milliseconds: json['listened_ms'] as int? ?? 0),
    album: switch (json['album']) {
      final Json album => HeardAlbum.fromJson(album),
      _ => null,
    },
  );

  final Duration listened;

  /// The album most played in it.
  final HeardAlbum? album;
}

/// A song at a moment: the first or the last of the biggest day.
class YearMoment {
  const YearMoment({required this.title, required this.at});

  static YearMoment? fromJson(Object? json) {
    if (json is! Json) return null;
    final at = _moment(json['at']);
    if (at == null) return null;
    return YearMoment(title: json['title'] as String? ?? '', at: at);
  }

  final String title;
  final DateTime at;
}

/// A stretch of listening on the biggest day, in minutes of that day.
class YearBlock {
  const YearBlock({required this.fromMin, required this.toMin, this.album});

  factory YearBlock.fromJson(Json json) => YearBlock(
    fromMin: json['from_min'] as int? ?? 0,
    toMin: json['to_min'] as int? ?? 0,
    album: switch (json['album']) {
      final Json album => HeardAlbum.fromJson(album),
      _ => null,
    },
  );

  final int fromMin;

  /// Past 1440 where it ran into the next day.
  final int toMin;
  final HeardAlbum? album;
}

/// The day of the year most was listened on.
class YearBiggestDay {
  const YearBiggestDay({
    required this.day,
    this.listened = Duration.zero,
    this.plays = 0,
    this.first,
    this.last,
    this.blocks = const [],
    this.albums = const [],
  });

  static YearBiggestDay? fromJson(Json json) {
    final day = _day(json['day']);
    if (day == null) return null;
    return YearBiggestDay(
      day: day,
      listened: Duration(milliseconds: json['listened_ms'] as int? ?? 0),
      plays: json['plays'] as int? ?? 0,
      first: YearMoment.fromJson(json['first']),
      last: YearMoment.fromJson(json['last']),
      blocks: _list(json['blocks'] ?? const <dynamic>[], YearBlock.fromJson),
      albums: _list(json['albums'] ?? const <dynamic>[], HeardAlbum.fromJson),
    );
  }

  final DateTime day;
  final Duration listened;
  final int plays;
  final YearMoment? first;
  final YearMoment? last;
  final List<YearBlock> blocks;

  /// The albums most played that day.
  final List<HeardAlbum> albums;
}

/// The artist new in the year who was played most.
class YearStuck {
  const YearStuck({
    required this.artist,
    this.firstPlayed,
    this.months = const [],
  });

  static YearStuck? fromJson(Object? json) {
    if (json is! Json) return null;
    return switch (json['artist']) {
      final Json artist => YearStuck(
        artist: HeardArtist.fromJson(artist),
        firstPlayed: _moment(json['first_played']),
        months: _counts(json['months']),
      ),
      _ => null,
    };
  }

  final HeardArtist artist;
  final DateTime? firstPlayed;
  final List<int> months;
}

/// What was new to the person in the year.
class YearNew {
  const YearNew({
    this.artists = 0,
    this.songs = 0,
    this.stuck,
    this.also = const [],
  });

  factory YearNew.fromJson(Json json) => YearNew(
    artists: json['artists'] as int? ?? 0,
    songs: json['songs'] as int? ?? 0,
    stuck: YearStuck.fromJson(json['stuck']),
    also: _list(json['also'] ?? const <dynamic>[], HeardArtist.fromJson),
  );

  final int artists;
  final int songs;
  final YearStuck? stuck;
  final List<HeardArtist> also;
}

/// One part of how the year was listened to, as a share of a hundred.
class YearShare {
  const YearShare({required this.name, required this.share});

  final String name;
  final int share;
}

/// What the year was played from, and on what.
class YearHow {
  const YearHow({
    this.sources = const [],
    this.platforms = const [],
    this.party = Duration.zero,
  });

  factory YearHow.fromJson(Json json) => YearHow(
    sources: _list(
      json['sources'] ?? const <dynamic>[],
      (Json share) => YearShare(
        name: share['source'] as String? ?? '',
        share: share['share'] as int? ?? 0,
      ),
    ),
    platforms: _list(
      json['platforms'] ?? const <dynamic>[],
      (Json share) => YearShare(
        name: share['platform'] as String? ?? '',
        share: share['share'] as int? ?? 0,
      ),
    ),
    party: Duration(milliseconds: json['party_ms'] as int? ?? 0),
  );

  final List<YearShare> sources;
  final List<YearShare> platforms;

  /// Time heard in listen parties.
  final Duration party;
}

/// The year's playlist: its most played songs that the catalog has.
class YearPlaylist {
  const YearPlaylist({
    this.songs = 0,
    this.duration = Duration.zero,
    this.playlistId,
  });

  factory YearPlaylist.fromJson(Json json) => YearPlaylist(
    songs: json['songs'] as int? ?? 0,
    duration: Duration(milliseconds: json['duration_ms'] as int? ?? 0),
    playlistId: json['playlist_id'] as String?,
  );

  final int songs;
  final Duration duration;

  /// The playlist made of it, once it has been and while it exists.
  final String? playlistId;
}

/// A look back at one of the signed-in person's years. A part the server
/// could not tell is `null`, or empty, and is left out where it is shown.
class YearSummary {
  const YearSummary({
    required this.year,
    this.total = const YearTotal(),
    this.calendar = '',
    this.streak,
    this.topSong,
    this.songs = const [],
    this.artists = const [],
    this.albums = const [],
    this.topAlbumThrough,
    this.months = const [],
    this.clock = const [],
    this.weekdays = const [],
    this.biggestDay,
    this.fresh,
    this.how,
    this.playlist = const YearPlaylist(),
  });

  factory YearSummary.fromJson(Json json) => YearSummary(
    year: json['year'] as int? ?? 0,
    total: switch (json['total']) {
      final Json total => YearTotal.fromJson(total),
      _ => const YearTotal(),
    },
    calendar: json['calendar'] as String? ?? '',
    streak: switch (json['streak']) {
      final Json streak => YearStreak.fromJson(streak),
      _ => null,
    },
    topSong: switch (json['top_song']) {
      final Json song => YearTopSong.fromJson(song),
      _ => null,
    },
    songs: _list(json['songs'] ?? const <dynamic>[], HeardSong.fromJson),
    artists: _list(json['artists'] ?? const <dynamic>[], YearArtist.fromJson),
    albums: _list(json['albums'] ?? const <dynamic>[], HeardAlbum.fromJson),
    topAlbumThrough: json['top_album_through'] as int?,
    months: _list(json['months'] ?? const <dynamic>[], YearMonth.fromJson),
    clock: _counts(json['clock']),
    weekdays: [
      for (final ms in _counts(json['weekdays'])) Duration(milliseconds: ms),
    ],
    biggestDay: switch (json['biggest_day']) {
      final Json day => YearBiggestDay.fromJson(day),
      _ => null,
    },
    fresh: switch (json['new']) {
      final Json fresh => YearNew.fromJson(fresh),
      _ => null,
    },
    how: switch (json['how']) {
      final Json how => YearHow.fromJson(how),
      _ => null,
    },
    playlist: switch (json['playlist']) {
      final Json playlist => YearPlaylist.fromJson(playlist),
      _ => const YearPlaylist(),
    },
  );

  final int year;
  final YearTotal total;

  /// A digit for each day of the year: 0 nothing, 1 to 4 by how much.
  final String calendar;
  final YearStreak? streak;
  final YearTopSong? topSong;
  final List<HeardSong> songs;
  final List<YearArtist> artists;
  final List<HeardAlbum> albums;

  /// How often the top album was played start to finish, where known.
  final int? topAlbumThrough;

  /// Twelve, January first.
  final List<YearMonth> months;

  /// Plays begun in each hour of the listener's day, midnight first.
  final List<int> clock;

  /// How long was listened on each day of the week, Monday first.
  final List<Duration> weekdays;
  final YearBiggestDay? biggestDay;

  /// What was new in the year: `null` where nothing before it says.
  final YearNew? fresh;
  final YearHow? how;
  final YearPlaylist playlist;
}

/// Whole numbers the server gives in a list.
List<int> _counts(Object? value) => [
  for (final count in value as List<dynamic>? ?? const [])
    if (count is num) count.toInt(),
];

/// An export of another service that was brought in, as the server has it.
class Import {
  const Import({
    required this.id,
    required this.service,
    required this.state,
    required this.createdAt,
    this.plays = 0,
    this.firstPlay,
    this.lastPlay,
    this.songs = const ImportCounts(),
    this.lists = const [],
  });

  factory Import.fromJson(Json json) => Import(
    id: json['id'] as String,
    service: json['service'] as String,
    state: json['state'] as String,
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      (json['created_at'] as num?)?.toInt() ?? 0,
      isUtc: true,
    ),
    plays: (json['plays'] as num?)?.toInt() ?? 0,
    firstPlay: _moment(json['first_play']),
    lastPlay: _moment(json['last_play']),
    songs: switch (json['songs']) {
      final Json songs => ImportCounts.fromJson(songs),
      _ => const ImportCounts(),
    },
    lists: [
      for (final list in json['lists'] as List<dynamic>? ?? const [])
        ImportedListStatus.fromJson(list as Json),
    ],
  );

  static DateTime? _moment(Object? milliseconds) => switch (milliseconds) {
    final num at => DateTime.fromMillisecondsSinceEpoch(
      at.toInt(),
      isUtc: true,
    ),
    _ => null,
  };

  /// While the app is still sending it.
  static const receiving = 'receiving';

  /// While the server is finding its songs.
  static const matching = 'matching';
  static const done = 'done';

  final String id;

  /// `spotify`, `apple_music` or `youtube_music`.
  final String service;

  /// One of [receiving], [matching] and [done].
  final String state;
  final DateTime createdAt;

  /// How many listens it holds, and when the first and the last began.
  final int plays;
  final DateTime? firstPlay;
  final DateTime? lastPlay;

  /// The distinct songs its plays and lists name.
  final ImportCounts songs;
  final List<ImportedListStatus> lists;

  /// Whether the server still has work to do on it.
  bool get busy => state != done;
}

/// How many of the things an import names were found, are yet to be looked
/// for, and were not found.
class ImportCounts {
  const ImportCounts({this.found = 0, this.waiting = 0, this.missing = 0});

  factory ImportCounts.fromJson(Json json) => ImportCounts(
    found: (json['found'] as num?)?.toInt() ?? 0,
    waiting: (json['waiting'] as num?)?.toInt() ?? 0,
    missing: (json['missing'] as num?)?.toInt() ?? 0,
  );

  final int found;
  final int waiting;
  final int missing;

  int get all => found + waiting + missing;
}

/// A list of an import: a playlist, the liked songs, the albums or the
/// artists, and how far the server has got with it.
class ImportedListStatus {
  const ImportedListStatus({
    required this.id,
    required this.kind,
    this.name,
    this.items = 0,
    this.counts = const ImportCounts(),
    this.playlistId,
    this.made = false,
  });

  factory ImportedListStatus.fromJson(Json json) => ImportedListStatus(
    id: json['id'] as String,
    kind: json['kind'] as String,
    name: json['name'] as String?,
    items: (json['items'] as num?)?.toInt() ?? 0,
    counts: ImportCounts.fromJson(json),
    playlistId: json['playlist_id'] as String?,
    made: json['made'] as bool? ?? false,
  );

  final String id;

  /// `playlist`, `liked`, `albums` or `artists`.
  final String kind;

  /// A playlist's name.
  final String? name;

  /// How many things the export had in it.
  final int items;
  final ImportCounts counts;

  /// The playlist it became, once made and while it exists.
  final String? playlistId;

  /// Whether what it makes has been made: the playlist, the favorites, the
  /// library's albums or the follows.
  final bool made;
}

/// Something an import names that the server could not find.
class MissingImport {
  const MissingImport({this.title, this.artist, this.album});

  factory MissingImport.fromJson(Json json) => MissingImport(
    title: json['title'] as String?,
    artist: json['artist'] as String?,
    album: json['album'] as String?,
  );

  final String? title;
  final String? artist;
  final String? album;
}

/// A song to play after another, which may not be in the catalog yet.
/// One song of a radio station.
sealed class RadioItem {
  const RadioItem();

  factory RadioItem.fromJson(Json json) => switch (json['kind']) {
    'track' => RadioTrack(ListedTrack.fromJson(json['track'] as Json)),
    _ => RadioUpcoming(
      Upcoming.fromJson(json),
      album: switch (json['album']) {
        final Json album => TrackSearchAlbum.fromJson(album),
        _ => null,
      },
    ),
  };
}

/// A track in the catalog.
final class RadioTrack extends RadioItem {
  const RadioTrack(this.listed);

  final ListedTrack listed;
}

/// A song not in the catalog, which the server adds as it starts to play.
final class RadioUpcoming extends RadioItem {
  const RadioUpcoming(this.upcoming, {this.album});

  final Upcoming upcoming;

  /// The album it is from, as far as is known.
  final TrackSearchAlbum? album;
}

class Upcoming {
  const Upcoming({
    required this.musicbrainzId,
    required this.title,
    required this.artist,
    this.artists = const [],
    this.duration,
  });

  factory Upcoming.fromJson(Json json) {
    final durationMs = json['duration_ms'] as int?;
    return Upcoming(
      musicbrainzId: json['musicbrainz_id'] as String,
      title: json['title'] as String,
      artist: json['artist'] as String,
      artists: _creditsOf(json),
      duration: durationMs == null ? null : Duration(milliseconds: durationMs),
    );
  }

  final String musicbrainzId;
  final String title;
  final String artist;

  /// Each artist credited, to open their page by.
  final List<ArtistCredit> artists;
  final Duration? duration;
}

/// An album as adding it would bring it in, looked at without adding it.
class AlbumPreview {
  const AlbumPreview({
    required this.musicbrainzId,
    required this.title,
    required this.artist,
    required this.tracks,
    this.artists = const [],
    this.kind,
    this.firstReleaseDate,
    this.catalogId,
  });

  factory AlbumPreview.fromJson(Json json) => AlbumPreview(
    musicbrainzId: json['musicbrainz_id'] as String,
    title: json['title'] as String,
    artist: json['artist'] as String,
    artists: _creditsOf(json),
    kind: json['kind'] as String?,
    firstReleaseDate: json['first_release_date'] as String?,
    catalogId: json['catalog_id'] as String?,
    tracks: _list(json['tracks'], PreviewTrack.fromJson),
  );

  /// What to give [ServerApi.importAlbum] to add this album.
  final String musicbrainzId;
  final String title;
  final String artist;

  /// Each artist credited, to open their page by.
  final List<ArtistCredit> artists;

  /// Album, Single, EP, ... when known.
  final String? kind;

  /// `YYYY`, `YYYY-MM` or `YYYY-MM-DD`, when known.
  final String? firstReleaseDate;

  /// The album's ID in the library, if it was there when it was looked at.
  final String? catalogId;
  final List<PreviewTrack> tracks;

  String? get year {
    final date = firstReleaseDate;
    return date == null || date.length < 4 ? null : date.substring(0, 4);
  }
}

/// One track of an album looked at without adding it.
class PreviewTrack {
  const PreviewTrack({
    required this.musicbrainzId,
    required this.title,
    required this.artist,
    required this.disc,
    required this.position,
    this.artists = const [],
    this.duration,
  });

  factory PreviewTrack.fromJson(Json json) {
    final durationMs = json['duration_ms'] as int?;
    return PreviewTrack(
      musicbrainzId: json['musicbrainz_id'] as String,
      title: json['title'] as String,
      artist: json['artist'] as String,
      artists: _creditsOf(json),
      disc: json['disc'] as int,
      position: json['position'] as int,
      duration: durationMs == null ? null : Duration(milliseconds: durationMs),
    );
  }

  /// Its MusicBrainz recording, which it streams by.
  final String musicbrainzId;
  final String title;
  final String artist;

  /// Each artist credited, to open their page by.
  final List<ArtistCredit> artists;
  final int disc;
  final int position;
  final Duration? duration;

  /// As a song to play, which the server adds as it starts.
  Upcoming get upcoming => Upcoming(
    musicbrainzId: musicbrainzId,
    title: title,
    artist: artist,
    artists: artists,
    duration: duration,
  );
}

/// One line of lyrics, and when in the track it is sung.
class LyricLine {
  const LyricLine({required this.time, required this.text, this.words});

  factory LyricLine.fromJson(Json json) => LyricLine(
    time: Duration(milliseconds: json['time_ms'] as int),
    text: json['text'] as String,
    words: switch (json['words']) {
      final List<dynamic> words when words.isNotEmpty => _list(
        words,
        LyricWord.fromJson,
      ),
      _ => null,
    },
  );

  final Duration time;

  /// Empty for a pause.
  final String text;

  /// When each word is sung, where that is known: together their texts
  /// are [text]. Older servers never say.
  final List<LyricWord>? words;
}

/// One word of a line of lyrics, and when in the track it is sung.
class LyricWord {
  const LyricWord({required this.time, required this.text});

  factory LyricWord.fromJson(Json json) => LyricWord(
    time: Duration(milliseconds: json['time_ms'] as int),
    text: json['text'] as String,
  );

  final Duration time;

  /// With any space after it.
  final String text;
}

/// Where lyrics came from.
enum LyricsSource {
  /// An `.lrc` file beside the audio in the server's music folder.
  file,

  /// The audio file's own tags.
  tags,
  lrclib,
}

/// A track's lyrics.
class Lyrics {
  const Lyrics({
    required this.source,
    this.lines,
    this.plain,
    this.instrumental = false,
  });

  factory Lyrics.fromJson(Json json) => Lyrics(
    lines: switch (json['lines']) {
      final List<dynamic> lines => _list(lines, LyricLine.fromJson),
      _ => null,
    },
    plain: json['plain'] as String?,
    instrumental: json['instrumental'] as bool? ?? false,
    source:
        LyricsSource.values.asNameMap()[json['source']] ?? LyricsSource.lrclib,
  );

  /// Each line with its time, when they are timed.
  final List<LyricLine>? lines;

  /// The words, when they are not timed or as well.
  final String? plain;

  /// A track with no words.
  final bool instrumental;
  final LyricsSource source;
}

/// An artist MusicBrainz knows.
class ArtistSearchResult {
  const ArtistSearchResult({
    required this.musicbrainzId,
    required this.name,
    this.disambiguation,
    this.kind,
    this.country,
  });

  factory ArtistSearchResult.fromJson(Json json) => ArtistSearchResult(
    musicbrainzId: json['musicbrainz_id'] as String,
    name: json['name'] as String,
    disambiguation: json['disambiguation'] as String?,
    kind: json['kind'] as String?,
    country: json['country'] as String?,
  );

  final String musicbrainzId;
  final String name;

  /// What tells them apart from others of the same name.
  final String? disambiguation;

  /// Person, Group, Orchestra, ...
  final String? kind;

  /// An ISO 3166 code, such as `GB`.
  final String? country;
}

/// One release of an artist's, as their page lists it.
class ArtistRelease {
  const ArtistRelease({
    required this.musicbrainzId,
    required this.title,
    this.kind,
    this.secondaryKinds = const [],
    this.firstReleaseDate,
    this.catalogId,
  });

  factory ArtistRelease.fromJson(Json json) => ArtistRelease(
    musicbrainzId: json['musicbrainz_id'] as String,
    title: json['title'] as String,
    kind: json['kind'] as String?,
    secondaryKinds: [
      for (final kind in json['secondary_kinds'] as List<dynamic>? ?? const [])
        kind as String,
    ],
    firstReleaseDate: json['first_release_date'] as String?,
    catalogId: json['catalog_id'] as String?,
  );

  final String musicbrainzId;
  final String title;

  /// Album, Single, EP, ...
  final String? kind;

  /// Compilation, Live, Remix, ...; none for a studio release.
  final List<String> secondaryKinds;

  /// `YYYY`, `YYYY-MM` or `YYYY-MM-DD`, when known.
  final String? firstReleaseDate;

  /// The album's ID in the library, when it is there.
  final String? catalogId;

  String? get year {
    final date = firstReleaseDate;
    return date == null || date.length < 4 ? null : date.substring(0, 4);
  }
}

/// An artist's page: who they are, what they have released, and their
/// songs most played on the server.
class ArtistPage {
  const ArtistPage({
    required this.musicbrainzId,
    required this.name,
    this.disambiguation,
    this.kind,
    this.country,
    this.begin,
    this.end,
    this.catalogId,
    this.following = false,
    this.releases = const [],
    this.popular = const [],
  });

  factory ArtistPage.fromJson(Json json) => ArtistPage(
    musicbrainzId: json['musicbrainz_id'] as String,
    name: json['name'] as String,
    disambiguation: json['disambiguation'] as String?,
    kind: json['kind'] as String?,
    country: json['country'] as String?,
    begin: json['begin'] as String?,
    end: json['end'] as String?,
    catalogId: json['catalog_id'] as String?,
    following: json['following'] as bool? ?? false,
    releases: _list(json['releases'], ArtistRelease.fromJson),
    popular: _list(json['popular'], ListedTrack.fromJson),
  );

  final String musicbrainzId;
  final String name;

  /// What tells them apart from others of the same name.
  final String? disambiguation;

  /// Person, Group, Orchestra, ...
  final String? kind;

  /// An ISO 3166 code, such as `GB`.
  final String? country;

  /// When they were born or formed, and died or split up.
  final String? begin;
  final String? end;

  /// The artist's ID in the catalog, when it has them.
  final String? catalogId;

  /// Whether the signed-in person follows them.
  final bool following;

  /// Everything they have released, newest first.
  final List<ArtistRelease> releases;

  /// Their songs most played on the server, most first.
  final List<ListedTrack> popular;
}

/// A YouTube Music song from search or imported listening history.
class YoutubeMusicSong {
  const YoutubeMusicSong({
    required this.videoId,
    required this.title,
    required this.artist,
    this.album,
    this.albumLink,
    this.duration,
    this.official = false,
    this.picture,
    this.trackId,
    this.catalogAlbumId,
    this.lastPlayed,
  });

  factory YoutubeMusicSong.fromJson(Json json) => YoutubeMusicSong(
    videoId: json['video_id'] as String,
    title: json['title'] as String,
    artist: json['artist'] as String,
    album: json['album'] as String?,
    albumLink: json['album_link'] as String?,
    trackId: json['track_id'] as String?,
    catalogAlbumId: json['catalog_album_id'] as String?,
    lastPlayed: json['last_played'] as int?,
    duration: switch (json['duration_ms'] as int?) {
      final ms? => Duration(milliseconds: ms),
      null => null,
    },
    official: json['official'] as bool? ?? false,
    picture: json['picture'] as String?,
  );

  final String videoId;
  final String title;
  final String artist;
  final String? album;

  /// Its album on YouTube Music, to play or add the whole of.
  final String? albumLink;
  final Duration? duration;

  /// Released as a song, rather than uploaded as a video.
  final bool official;

  /// The catalog's track for it, if it has been played or added before.
  final String? trackId;

  /// The album of the catalog that track is on.
  final String? catalogAlbumId;

  /// The last play in Unix milliseconds, for Jump back in.
  final int? lastPlayed;

  /// Its picture's address on YouTube's own sites.
  final String? picture;

  /// The link that plays or adds it.
  String get link => 'https://music.youtube.com/watch?v=$videoId';
}

/// An album, single or EP YouTube Music has that MusicBrainz does not, as
/// a search offers it.
class YoutubeMusicAlbum {
  const YoutubeMusicAlbum({
    required this.link,
    required this.title,
    required this.artist,
    this.kind = 'Album',
    this.year,
    this.picture,
    this.catalogId,
  });

  factory YoutubeMusicAlbum.fromJson(Json json) => YoutubeMusicAlbum(
    link: json['link'] as String,
    title: json['title'] as String,
    artist: json['artist'] as String? ?? '',
    kind: json['kind'] as String? ?? 'Album',
    year: json['year'] as String?,
    picture: json['picture'] as String?,
    catalogId: json['catalog_id'] as String?,
  );

  /// Its page, which [ServerApi.previewLink] reads and [ServerApi.addLink]
  /// adds.
  final String link;
  final String title;
  final String artist;

  /// Album, Single or EP.
  final String kind;
  final String? year;

  /// Its cover's address on YouTube's own sites.
  final String? picture;

  /// The album's ID in the catalog, where it was added from YouTube Music
  /// already. Only an artist's page says.
  final String? catalogId;
}

/// An artist's page from their page on YouTube Music, for an artist some of
/// whose songs came from there: shown when MusicBrainz does not know them,
/// or lists nothing of theirs.
class ArtistOnYoutubeMusic {
  const ArtistOnYoutubeMusic({
    required this.catalogId,
    required this.name,
    this.page,
    this.picture,
    this.following = false,
    this.releases = const [],
    this.popular = const [],
  });

  factory ArtistOnYoutubeMusic.fromJson(Json json) => ArtistOnYoutubeMusic(
    catalogId: json['catalog_id'] as String,
    name: json['name'] as String,
    page: json['page'] as String?,
    picture: json['picture'] as String?,
    following: json['following'] as bool? ?? false,
    releases: _list(json['releases'], YoutubeMusicAlbum.fromJson),
    popular: _list(json['popular'], ListedTrack.fromJson),
  );

  final String catalogId;
  final String name;

  /// Their page on YouTube Music; `null` if they were not found there.
  final String? page;

  /// The wide picture at the top of that page.
  final String? picture;

  /// Whether the person follows them.
  final bool following;

  /// Their albums, then their singles and EPs, as YouTube Music orders
  /// them.
  final List<YoutubeMusicAlbum> releases;

  /// Their songs most played on the server, most first.
  final List<ListedTrack> popular;
}

/// A playlist on YouTube Music, as a search offers it.
class YoutubeMusicPlaylist {
  const YoutubeMusicPlaylist({
    required this.link,
    required this.title,
    required this.owner,
    this.featured = false,
    this.songs,
    this.views,
    this.picture,
  });

  factory YoutubeMusicPlaylist.fromJson(Json json) => YoutubeMusicPlaylist(
    link: json['link'] as String,
    title: json['title'] as String,
    owner: json['owner'] as String? ?? '',
    featured: json['featured'] as bool? ?? false,
    songs: json['songs'] as int?,
    views: json['views'] as int?,
    picture: json['picture'] as String?,
  );

  /// Its page, which [ServerApi.previewLink] reads and
  /// [ServerApi.addPlaylistLink] plays or saves.
  final String link;
  final String title;

  /// Who made it: a person's channel, or YouTube Music.
  final String owner;

  /// Whether YouTube Music made it.
  final bool featured;

  /// How many songs it has, where YouTube Music says.
  final int? songs;

  /// How often it has been played, where YouTube Music says.
  final int? views;

  /// Its picture's address on YouTube's own sites.
  final String? picture;
}

/// What a link's page has on it, as adding it would bring it in.
class LinkPreview {
  const LinkPreview({
    required this.url,
    required this.title,
    required this.artist,
    required this.kind,
    required this.tracks,
    this.year,
    this.picture,
    this.shared,
  });

  factory LinkPreview.fromJson(Json json) => LinkPreview(
    url: json['url'] as String,
    title: json['title'] as String,
    artist: json['artist'] as String,
    kind: json['kind'] as String? ?? 'Album',
    year: json['year'] as String?,
    picture: json['picture'] as String?,
    tracks: _list(json['tracks'], LinkTrack.fromJson),
    shared: switch (json['shared']) {
      final Json shared => SharedPreview.fromJson(shared),
      _ => null,
    },
  );

  final String url;
  final String title;

  /// Who it is by; for a playlist shared from this server, whose it is.
  final String artist;

  /// Album, or Single for a song on its own; Song or Playlist for one
  /// shared from this server.
  final String kind;
  final String? year;
  final String? picture;
  final List<LinkTrack> tracks;

  /// For a link to one of this server's shared pages, what in the catalog
  /// it is: then nothing is read from a page, and adding it adds that.
  final SharedPreview? shared;
}

/// What a link to one of this server's shared pages is to.
class SharedPreview {
  const SharedPreview({
    required this.kind,
    required this.id,
    required this.tracks,
    this.albumId,
    this.covers = const [],
  });

  /// `null` where the kind is one this version of the app does not know.
  static SharedPreview? fromJson(Json json) =>
      switch (ShareKind.fromJson(json['kind'])) {
        final kind? => SharedPreview(
          kind: kind,
          id: json['id'] as String,
          albumId: json['album_id'] as String?,
          covers: [
            for (final cover in json['covers'] as List<dynamic>? ?? const [])
              ?PlaylistCover.fromJson(cover as Json),
          ],
          tracks: _list(json['tracks'], ListedTrack.fromJson),
        ),
        null => null,
      };

  final ShareKind kind;

  /// The song's, album's or playlist's ID.
  final String id;

  /// The album shared, or the song's, if it is on one: what adding it to
  /// the library adds.
  final String? albumId;

  /// What it is pictured by: an album's cover, or a playlist's first few.
  final List<PlaylistCover> covers;

  final List<ListedTrack> tracks;
}

class LinkTrack {
  const LinkTrack({
    required this.position,
    required this.title,
    required this.artist,
    this.duration,
    this.source = '',
    this.picture,
  });

  factory LinkTrack.fromJson(Json json) => LinkTrack(
    position: json['position'] as int,
    title: json['title'] as String,
    artist: json['artist'] as String,
    duration: switch (json['duration_ms'] as int?) {
      final ms? => Duration(milliseconds: ms),
      null => null,
    },
    source: json['source'] as String? ?? '',
    picture: json['picture'] as String?,
  );

  final int position;
  final String title;
  final String artist;
  final Duration? duration;

  /// Where its audio is: a YouTube video's ID, or its page's address.
  final String source;

  /// Its own picture, where the page shows one: a video's frame, for a
  /// playlist's songs.
  final String? picture;
}

/// What adding a link brought in: its album, and its songs.
/// An album read again from wherever it came from.
class RefreshedAlbum {
  const RefreshedAlbum({
    required this.album,
    this.refreshed = const [],
    this.problems = const [],
    this.added = 0,
  });

  factory RefreshedAlbum.fromJson(Json json) => RefreshedAlbum(
    album: AlbumDetail.fromJson(json['album'] as Json),
    refreshed: [
      for (final source in (json['refreshed'] as List<dynamic>? ?? const []))
        source as String,
    ],
    problems: [
      for (final problem in (json['problems'] as List<dynamic>? ?? const []))
        (
          source: (problem as Json)['source'] as String,
          message: problem['message'] as String,
        ),
    ],
    added: json['added'] as int? ?? 0,
  );

  /// The album as it is now.
  final AlbumDetail album;

  /// Where it was read from again: `musicbrainz`, `music_folder`, `link`.
  final List<String> refreshed;

  /// Where it could not be, and why.
  final List<({String source, String message})> problems;

  /// How many songs it gained.
  final int added;

  /// What happened, in words: what was added, and what could not be read.
  String describe(String title) {
    final done = switch (added) {
      0 => 'Refreshed "$title".',
      1 => 'Refreshed "$title": 1 song added.',
      _ => 'Refreshed "$title": $added songs added.',
    };
    return [
      done,
      for (final problem in problems)
        '${_sourceNames[problem.source] ?? problem.source}: ${problem.message}',
    ].join(' ');
  }

  static const _sourceNames = {
    'musicbrainz': 'MusicBrainz',
    'music_folder': 'Music folder',
    'link': 'Its page',
  };
}

/// What a playlist's link brought in: its songs, each as itself, and the
/// playlist of the person's they were saved as, if they were.
class AddedPlaylist {
  const AddedPlaylist({
    required this.tracks,
    this.playlist,
    this.sources = const [],
  });

  factory AddedPlaylist.fromJson(Json json) => AddedPlaylist(
    playlist: switch (json['playlist']) {
      final Json playlist => Playlist.fromJson(playlist),
      _ => null,
    },
    tracks: _list(json['tracks'], ListedTrack.fromJson),
    sources: [
      for (final track in (json['tracks'] as List<dynamic>? ?? const []))
        (track as Json)['source'] as String? ?? '',
    ],
  );

  final Playlist? playlist;

  /// In the page's order: a song listed twice is here twice.
  final List<ListedTrack> tracks;

  /// The page (or YouTube video) each of [tracks] came from, in order.
  final List<String> sources;
}

class AddedFromLink {
  const AddedFromLink({
    required this.albumId,
    required this.tracks,
    this.sources = const [],
  });

  factory AddedFromLink.fromJson(Json json) => AddedFromLink(
    albumId: json['album_id'] as String,
    tracks: _list(json['tracks'], ListedTrack.fromJson),
    sources: [
      for (final track in (json['tracks'] as List<dynamic>? ?? const []))
        (track as Json)['source'] as String? ?? '',
    ],
  );

  final String albumId;
  final List<ListedTrack> tracks;

  /// The page (or YouTube video) each of [tracks] came from, in order.
  final List<String> sources;

  /// Where the song from [source] is among [tracks], or `null`.
  int? indexOf(String source) {
    final index = sources.indexOf(source);
    return index < 0 || index >= tracks.length ? null : index;
  }
}

/// What a share link is to.
enum ShareKind {
  song,
  album,
  playlist;

  static ShareKind? fromJson(Object? value) => switch (value) {
    'song' => song,
    'album' => album,
    'playlist' => playlist,
    _ => null,
  };
}

/// How long a share link lasts from when it is made or changed.
enum ShareLength {
  day('1d', '1 day'),
  week('7d', '7 days'),
  month('30d', '30 days'),

  /// Until it is taken back. Only an administrator may choose it.
  forever('forever', 'No end');

  const ShareLength(this.json, this.label);

  /// As the server says it.
  final String json;

  /// As a choice says it.
  final String label;
}

/// A link anyone may open, without an account, to listen to a song, an
/// album or a playlist and download its songs.
class ShareLink {
  const ShareLink({
    required this.id,
    required this.kind,
    required this.itemId,
    required this.title,
    required this.createdAt,
    this.artist,
    this.albumId,
    this.releaseGroupId,
    this.expiresAt,
    this.openedCount = 0,
    this.lastOpenedAt,
    this.owner,
    this.url,
  });

  factory ShareLink.fromJson(Json json) => ShareLink(
    id: json['id'] as String,
    kind: ShareKind.fromJson(json['kind']) ?? ShareKind.song,
    itemId: json['item_id'] as String,
    title: json['title'] as String? ?? '',
    artist: json['artist'] as String?,
    albumId: json['album_id'] as String?,
    releaseGroupId: json['release_group_id'] as String?,
    createdAt: _seconds(json['created_at'])!,
    expiresAt: _seconds(json['expires_at']),
    openedCount: json['opened_count'] as int? ?? 0,
    lastOpenedAt: _seconds(json['last_opened_at']),
    owner: json['owner'] as String?,
    url: json['url'] as String?,
  );

  static DateTime? _seconds(Object? value) => value is int
      ? DateTime.fromMillisecondsSinceEpoch(value * 1000, isUtc: true)
      : null;

  final String id;
  final ShareKind kind;

  /// The song's, album's or playlist's ID.
  final String itemId;
  final String title;

  /// Who the song or album is by; `null` for a playlist.
  final String? artist;
  final String? albumId;
  final String? releaseGroupId;
  final DateTime createdAt;

  /// `null` for a link that does not end.
  final DateTime? expiresAt;
  final int openedCount;
  final DateTime? lastOpenedAt;

  /// Whose it is, in an administrator's list of everyone's.
  final String? owner;

  /// The link itself, given only when it is made: the server keeps no copy.
  final String? url;
}

/// The address the world reaches the server at, which share links are made
/// with. For administrators.
class PublicAddress {
  const PublicAddress({this.value, this.environment, this.inUse});

  factory PublicAddress.fromJson(Json json) => PublicAddress(
    value: json['value'] as String?,
    environment: json['environment'] as String?,
    inUse: json['in_use'] as String?,
  );

  /// What has been set in Administration, if anything.
  final String? value;

  /// What MODULO_PUBLIC_URL says on the server, if it is set.
  final String? environment;

  /// What links are made with: [value] when it is set, else [environment].
  /// Where neither is, a link is made with the address the app reaches the
  /// server at.
  final String? inUse;
}
