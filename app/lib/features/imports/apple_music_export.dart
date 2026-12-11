import 'package:modulo/features/imports/csv_rows.dart';
import 'package:modulo/features/imports/export_models.dart';
import 'package:modulo/features/imports/reading_parts.dart';

/// What was read of Apple Music's play activity.
typedef ApplePlays = ({
  List<ImportedPlay> plays,

  /// Why nothing could be read, in a sentence, when nothing could.
  String? problem,

  /// Rows that named a play and could not be read as one.
  int unreadable,
});

/// What was read of Apple Music's library files.
typedef AppleLibrary = ({
  List<ImportedList> lists,

  /// What could not be read, each in a sentence.
  List<String> problems,
});

/// Reads Apple Music's export ("Apple Media Services information").
///
/// Apple publishes no description of these files, so columns and keys are
/// found by name, under each of the spellings seen described, and a file
/// that has none of them is said to be unreadable rather than guessed at.
abstract final class AppleMusicExport {
  static const _title = [
    'Song Name',
    'Content Name',
    'Track Name',
    'Item Name',
    'Title',
  ];
  static const _artist = ['Artist Name', 'Song Artist Name', 'Artist'];
  static const _album = ['Album Name', 'Container Album Name', 'Album'];
  static const _start = [
    'Event Start Timestamp',
    'Start Timestamp',
    'Event Start Time',
  ];
  static const _end = [
    'Event End Timestamp',
    'End Timestamp',
    'Event End Time',
  ];
  static const _when = [
    'Event Timestamp',
    'Event Received Timestamp',
    'Activity Date Time',
  ];
  static const _played = [
    'Play Duration Milliseconds',
    'Play Duration In Milliseconds',
    'Play Duration',
  ];
  static const _length = [
    'Media Duration In Milliseconds',
    'Media Duration Milliseconds',
    'Media Duration',
  ];
  static const _reason = ['End Reason Type', 'End Reason'];
  static const _event = ['Event Type'];
  static const _offset = ['UTC Offset In Seconds', 'UTC Offset'];
  static const _device = [
    'Device Type',
    'Client Device Name',
    'Device Name',
    'Client Platform',
    'Device OS Name',
  ];

  /// The plays in `Apple Music Play Activity.csv`, given as its rows, the
  /// header first. Read row by row: the file can be very large.
  ///
  /// Only the rows that say a play ended count; the others say that one
  /// began, or that lyrics were shown.
  static Future<ApplePlays> playActivity(Stream<List<String>> rows) async {
    final plays = <ImportedPlay>[];
    CsvHeader? header;
    int? title, artist, album, start, end, when, played, length;
    int? reason, event, offset, device;
    var unreadable = 0;
    await for (final row in rows) {
      if (row.isEmpty) continue;
      if (header == null) {
        header = CsvHeader(row);
        title = header.column(_title);
        artist = header.column(_artist);
        album = header.column(_album);
        start = header.column(_start);
        end = header.column(_end);
        when = header.column(_when);
        played = header.column(_played);
        length = header.column(_length);
        reason = header.column(_reason);
        event = header.column(_event);
        offset = header.column(_offset);
        device = header.column(_device);
        if (title == null) {
          return (
            plays: plays,
            problem: 'It has no column for the name of each song.',
            unreadable: 0,
          );
        }
        if (start == null && end == null && when == null) {
          return (
            plays: plays,
            problem: 'It has no column for when each song played.',
            unreadable: 0,
          );
        }
        continue;
      }
      if (!_isPlayEnd(csvField(row, event))) continue;
      final name = csvField(row, title);
      if (name == null) continue;
      final heard = _milliseconds(csvField(row, played));
      final began = timeOf(csvField(row, start));
      final ended = timeOf(csvField(row, end));
      final at =
          began ??
          (ended != null && heard != null ? ended.subtract(heard) : null) ??
          ended ??
          timeOf(csvField(row, when));
      if (at == null) {
        unreadable++;
        continue;
      }
      final seconds = int.tryParse(csvField(row, offset) ?? '');
      plays.add(
        ImportedPlay(
          at: at,
          listened: heard,
          ended: endedAs(csvField(row, reason)),
          utcOffset: seconds == null ? null : Duration(seconds: seconds),
          platform: csvField(row, device),
          title: name,
          artist: csvField(row, artist) ?? '',
          album: csvField(row, album),
          duration: _milliseconds(csvField(row, length)),
        ),
      );
    }
    if (header == null) {
      return (plays: plays, problem: 'It is empty.', unreadable: 0);
    }
    return (plays: plays, problem: null, unreadable: unreadable);
  }

  /// Whether a row of [type] says a play ended. One that does not say what
  /// it is counts: older exports have no such column.
  static bool _isPlayEnd(String? type) =>
      type == null || CsvHeader.plain(type).contains('playend');

  /// How a play ended, from Apple's "End Reason Type".
  static String? endedAs(String? reason) {
    if (reason == null) return null;
    final plain = CsvHeader.plain(reason);
    if (plain.contains('naturalend')) return Ended.finished;
    if (plain.contains('skip') || plain.contains('manuallyselected')) {
      return Ended.skipped;
    }
    if (plain == 'notapplicable' || plain == 'unknown') return null;
    return Ended.stopped;
  }

  /// The playlists and liked songs in `Apple Music Library Tracks.json` and
  /// `Apple Music Library Playlists.json`, each given as decoded JSON or
  /// `null` if it was not among the files. They are read only if they have
  /// the shape expected: tracks with a title and an identifier, playlists
  /// with a title and the identifiers of what is in them.
  static AppleLibrary library({Object? tracks, Object? playlists}) {
    final problems = <String>[];
    final lists = <ImportedList>[];
    final byId = <String, ImportedItem>{};
    final liked = <ImportedItem>[];
    if (tracks != null) {
      for (final map in mapsIn(tracks)) {
        final track = _Keyed(map);
        final title = track.text(_title);
        final id = track.scalar(const [
          'Track Identifier',
          'Identifier',
          'Apple Music Track Identifier',
          'Track Id',
        ]);
        if (title == null || id == null) continue;
        final item = ImportedItem(
          title: title,
          artist:
              track.text(const ['Artist', 'Artist Name', 'Track Artist']) ?? '',
          album: track.text(_album),
          addedAt: timeOf(
            track.text(const [
              'Date Added To Library',
              'Date Added',
              'Added Date',
            ]),
          ),
        );
        byId[id] = item;
        if (track.liked) liked.add(item);
      }
      if (byId.isEmpty) {
        problems.add(
          'The library’s tracks are not in a shape this version reads.',
        );
      }
    }
    if (playlists != null) {
      var read = 0;
      for (final map in mapsIn(playlists)) {
        final playlist = _Keyed(map);
        final kind = playlist.text(const ['Container Type']);
        if (kind != null && CsvHeader.plain(kind) != 'playlist') continue;
        final name = playlist.text(const [
          'Title',
          'Name',
          'Playlist Title',
          'Container Name',
        ]);
        final ids = playlist.list(const [
          'Playlist Item Identifiers',
          'Item Identifiers',
          'Track Identifiers',
        ]);
        if (name == null || ids == null) continue;
        read++;
        lists.add(
          ImportedList(
            key: 'playlist:${lists.length}',
            kind: ImportedListKind.playlist,
            name: name,
            items: [for (final id in ids) ?byId['$id']],
          ),
        );
      }
      if (read == 0) {
        problems.add(
          'The library’s playlists are not in a shape this version reads.',
        );
      } else if (byId.isEmpty) {
        problems.add(
          'The playlists name their songs by number only: choose '
          '“Apple Music Library Tracks.json” with them.',
        );
      }
    }
    if (liked.isNotEmpty) {
      lists.add(
        ImportedList(key: 'liked', kind: ImportedListKind.liked, items: liked),
      );
    }
    return (
      lists: [
        for (final list in lists)
          if (list.items.isNotEmpty) list,
      ],
      problems: problems,
    );
  }

  /// A number of milliseconds written as text, if it is one and is not
  /// less than nothing.
  static Duration? _milliseconds(String? text) {
    if (text == null) return null;
    return millisecondsOf(num.tryParse(text));
  }
}

/// A JSON object whose keys are found whatever their case and spacing.
final class _Keyed {
  _Keyed(Map<Object?, Object?> map)
    : _values = {
        for (final MapEntry(:key, :value) in map.entries)
          if (key is String) CsvHeader.plain(key): value,
      };

  final Map<String, Object?> _values;

  Object? _first(List<String> names) {
    for (final name in names) {
      final value = _values[CsvHeader.plain(name)];
      if (value != null) return value;
    }
    return null;
  }

  String? text(List<String> names) => textOf(_first(names));

  /// A value that is text or a number, as text.
  String? scalar(List<String> names) => switch (_first(names)) {
    final String text => textOf(text),
    final num number => '$number',
    _ => null,
  };

  List<Object?>? list(List<String> names) => switch (_first(names)) {
    final List<Object?> list => list,
    _ => null,
  };

  /// Whether any key that speaks of liking or favorites says yes.
  bool get liked {
    for (final MapEntry(:key, :value) in _values.entries) {
      if (!key.contains('like') && !key.contains('favorite')) continue;
      if (key.contains('dislike') || key.contains('date')) continue;
      if (value == true) return true;
      if (value is String) {
        final plain = CsvHeader.plain(value);
        if (plain == 'liked' || plain == 'favorited' || plain == 'true') {
          return true;
        }
      }
    }
    return false;
  }
}
