import 'package:modulo/server/models.dart' show Json;

/// A service whose export can be brought in.
enum ExportService {
  spotify('spotify', 'Spotify'),
  appleMusic('apple_music', 'Apple Music'),
  youtubeMusic('youtube_music', 'YouTube Music');

  const ExportService(this.wire, this.label);

  /// As the server names it.
  final String wire;

  /// As the person is told of it.
  final String label;

  static ExportService? named(String? wire) {
    for (final service in values) {
      if (service.wire == wire) return service;
    }
    return null;
  }
}

/// How a play ended, as the server takes it.
abstract final class Ended {
  static const finished = 'finished';
  static const skipped = 'skipped';
  static const stopped = 'stopped';
}

/// One listen an export tells of.
final class ImportedPlay {
  const ImportedPlay({
    required this.at,
    required this.title,
    required this.artist,
    this.listened,
    this.ended,
    this.utcOffset,
    this.platform,
    this.album,
    this.extId,
    this.duration,
  });

  /// When it began.
  final DateTime at;

  /// How much was heard: `null` where the export does not say.
  final Duration? listened;

  /// One of [Ended]'s, or `null` where the export does not say.
  final String? ended;

  /// How far the listener's clock was from UTC then.
  final Duration? utcOffset;

  /// The device or app it played on, in the export's own words.
  final String? platform;
  final String title;
  final String artist;
  final String? album;

  /// The service's own name for the song: a Spotify URI, a YouTube video's
  /// ID.
  final String? extId;

  /// The song's own length, where the export says.
  final Duration? duration;

  /// As the server takes it.
  Json toJson() => {
    'at': at.millisecondsSinceEpoch,
    'listened_ms': listened?.inMilliseconds,
    'ended': ended,
    'utc_offset_min': utcOffset?.inMinutes,
    'platform': platform,
    'title': title,
    'artist': artist,
    'album': album,
    'ext_id': extId,
    'duration_ms': duration?.inMilliseconds,
  };
}

/// What kind of list an export holds.
enum ImportedListKind {
  /// A playlist, which becomes one here.
  playlist('playlist'),

  /// Songs marked as liked, which become favorites.
  liked('liked'),

  /// Albums saved, which go to the library.
  albums('albums'),

  /// Artists followed.
  artists('artists');

  const ImportedListKind(this.wire);

  final String wire;

  static ImportedListKind? named(String? wire) {
    for (final kind in values) {
      if (kind.wire == wire) return kind;
    }
    return null;
  }
}

/// One thing in a list: a song, or an album or an artist by name.
final class ImportedItem {
  const ImportedItem({
    this.title,
    this.artist,
    this.album,
    this.extId,
    this.duration,
    this.addedAt,
  });

  /// A song's title, or an album's in a list of albums. `null` for an
  /// artist, and for a song known only by [extId].
  final String? title;
  final String? artist;
  final String? album;
  final String? extId;
  final Duration? duration;

  /// When it was added to the list.
  final DateTime? addedAt;

  /// As the server takes it.
  Json toJson() => {
    'title': title,
    'artist': artist,
    'album': album,
    'ext_id': extId,
    'duration_ms': duration?.inMilliseconds,
    'added_at': addedAt?.millisecondsSinceEpoch,
  };
}

/// A list an export holds, in its order.
final class ImportedList {
  const ImportedList({
    required this.key,
    required this.kind,
    required this.items,
    this.name,
  });

  /// What names it within one reading, and so within the import made of
  /// it: `playlist:3`, `liked`.
  final String key;
  final ImportedListKind kind;

  /// A playlist's name.
  final String? name;
  final List<ImportedItem> items;
}

/// A file of an export that could not be read, or was left out, and why.
final class UnreadFile {
  const UnreadFile(this.name, this.why);

  final String name;

  /// A sentence for the person.
  final String why;

  @override
  String toString() => '$name: $why';
}

/// A part of an export, which the person brings in or leaves.
enum ExportPart { plays, playlists, liked, albums, artists }

/// What was found in the files someone chose, before any of it is sent.
final class ExportReading {
  const ExportReading({
    required this.service,
    this.plays = const [],
    this.lists = const [],
    this.unread = const [],
    this.read = const [],
  });

  /// Whose export it is: `null` when nothing in the files was one.
  final ExportService? service;

  /// Every listen, oldest first.
  final List<ImportedPlay> plays;
  final List<ImportedList> lists;

  /// The files that looked like part of an export and could not be used.
  final List<UnreadFile> unread;

  /// The files that were read, by name.
  final List<String> read;

  DateTime? get firstPlay => plays.firstOrNull?.at;

  DateTime? get lastPlay => plays.lastOrNull?.at;

  List<ImportedList> get playlists => [
    for (final list in lists)
      if (list.kind == ImportedListKind.playlist) list,
  ];

  /// How many things lists of [kind] hold between them.
  int count(ImportedListKind kind) => [
    for (final list in lists)
      if (list.kind == kind) list.items.length,
  ].fold(0, (sum, length) => sum + length);

  int get liked => count(ImportedListKind.liked);

  int get albums => count(ImportedListKind.albums);

  int get artists => count(ImportedListKind.artists);

  /// The parts there is something of.
  Set<ExportPart> get parts => {
    if (plays.isNotEmpty) ExportPart.plays,
    if (playlists.isNotEmpty) ExportPart.playlists,
    if (liked > 0) ExportPart.liked,
    if (albums > 0) ExportPart.albums,
    if (artists > 0) ExportPart.artists,
  };

  /// Whether there is nothing in it to bring in.
  bool get isEmpty => plays.isEmpty && lists.every((l) => l.items.isEmpty);
}

/// The part a list of [kind] belongs to.
ExportPart partOf(ImportedListKind kind) => switch (kind) {
  ImportedListKind.playlist => ExportPart.playlists,
  ImportedListKind.liked => ExportPart.liked,
  ImportedListKind.albums => ExportPart.albums,
  ImportedListKind.artists => ExportPart.artists,
};
