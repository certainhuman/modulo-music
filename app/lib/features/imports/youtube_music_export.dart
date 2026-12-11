import 'package:modulo/features/imports/csv_rows.dart';
import 'package:modulo/features/imports/export_models.dart';
import 'package:modulo/features/imports/reading_parts.dart';

/// What an export says of one YouTube video that is a song.
typedef YoutubeSong = ({String? title, String? artist, String? album});

/// What was read of the watch history.
typedef YoutubeHistory = ({
  List<ImportedPlay> plays,

  /// The songs it names, by video ID: what a playlist's bare IDs are
  /// looked up in.
  Map<String, YoutubeSong> songs,

  /// Records left out as ordinary YouTube's, not YouTube Music's.
  int others,
});

/// Reads YouTube Music's part of a Google Takeout.
///
/// The history says when each song was started and nothing of how long it
/// played. A playlist's file holds only video IDs; the names come from the
/// history and the library's songs, where those have them.
abstract final class YoutubeMusicExport {
  /// What YouTube Music's own records are headed in the history.
  static const header = 'YouTube Music';

  static const _videoId = ['Video ID', 'Video Id', 'VideoId'];

  /// The plays in `watch-history.json`. Only records headed
  /// "YouTube Music" are kept; a video since removed has no address and is
  /// left out.
  static YoutubeHistory watchHistory(Object? json) {
    final plays = <ImportedPlay>[];
    final songs = <String, YoutubeSong>{};
    var others = 0;
    for (final record in mapsIn(json)) {
      if (textOf(record['header']) != header) {
        others++;
        continue;
      }
      final id = videoId(textOf(record['titleUrl']));
      final at = timeOf(record['time']);
      final title = _watched(textOf(record['title']));
      if (id == null || at == null || title == null) continue;
      final channel = mapsIn(record['subtitles']).firstOrNull;
      final artist = _artist(textOf(channel?['name']));
      songs[id] = (title: title, artist: artist, album: null);
      plays.add(
        ImportedPlay(
          at: at,
          utcOffset: offsetHere(at),
          title: title,
          artist: artist ?? '',
          extId: id,
        ),
      );
    }
    return (plays: plays, songs: songs, others: others);
  }

  /// A record's title without the "Watched " it begins with.
  static String? _watched(String? title) {
    if (title == null) return null;
    const watched = 'Watched ';
    final name = title.startsWith(watched)
        ? title.substring(watched.length).trim()
        : title;
    return name.isEmpty ? null : name;
  }

  /// A channel's name as an artist's: YouTube's own channels for an
  /// artist's songs are named "Artist - Topic".
  static String? _artist(String? channel) {
    if (channel == null) return null;
    const topic = ' - Topic';
    final name = channel.endsWith(topic)
        ? channel.substring(0, channel.length - topic.length).trim()
        : channel;
    return name.isEmpty ? null : name;
  }

  /// The video a YouTube or YouTube Music address is of.
  static String? videoId(String? address) {
    if (address == null) return null;
    final url = Uri.tryParse(address);
    if (url == null) return null;
    final id = url.host.endsWith('youtu.be')
        ? url.pathSegments.firstOrNull
        : url.queryParameters['v'];
    return id != null && _isVideoId(id) ? id : null;
  }

  static bool _isVideoId(String id) =>
      RegExp(r'^[A-Za-z0-9_-]{6,20}$').hasMatch(id);

  /// One playlist's file, given as its rows: its songs as bare video IDs,
  /// each with when it was added, and the playlist's name where the file
  /// itself says it (older exports do; newer ones name the file after it).
  static Future<({String? name, List<ImportedItem> items})> playlist(
    Stream<List<String>> rows,
  ) async {
    final items = <ImportedItem>[];
    String? name;
    int? title;
    int? id, added;
    var named = false;
    await for (final row in rows) {
      if (row.isEmpty) continue;
      if (id == null) {
        final header = CsvHeader(row);
        id = header.column(_videoId);
        if (id != null) {
          added = header.column(const [
            'Playlist Video Creation Timestamp',
            'Time Added',
            'Added At',
            'Timestamp',
          ]);
        } else if (title == null) {
          // The older shape opens with a line about the playlist itself.
          title = header.column(const ['Title', 'Playlist Title (Original)']);
        } else if (!named) {
          name = csvField(row, title);
          named = true;
        }
        continue;
      }
      final video = csvField(row, id);
      if (video == null || !_isVideoId(video)) continue;
      items.add(
        ImportedItem(extId: video, addedAt: _when(csvField(row, added))),
      );
    }
    return (name: name, items: items);
  }

  /// `music library songs.csv`, given as its rows: what each video ID in
  /// the library is, to name a playlist's songs by.
  static Future<Map<String, YoutubeSong>> librarySongs(
    Stream<List<String>> rows,
  ) async {
    final songs = <String, YoutubeSong>{};
    int? id, title, album, artist;
    var headed = false;
    await for (final row in rows) {
      if (row.isEmpty) continue;
      if (!headed) {
        final header = CsvHeader(row);
        id = header.column(_videoId);
        if (id == null) continue;
        headed = true;
        title = header.column(const ['Song Title', 'Title', 'Song Name']);
        album = header.column(const ['Album Title', 'Album', 'Album Name']);
        artist = header.column(const [
          'Artist Name 1',
          'Artist Names',
          'Artist Name',
          'Artist',
        ]);
        continue;
      }
      final video = csvField(row, id);
      if (video == null) continue;
      songs[video] = (
        title: csvField(row, title),
        artist: csvField(row, artist),
        album: csvField(row, album),
      );
    }
    return songs;
  }

  /// `subscriptions.csv`, given as its rows: the channels followed, as
  /// artists by name. Most are not artists; the server follows only those
  /// a song brought in is by.
  static Future<List<ImportedItem>> subscriptions(
    Stream<List<String>> rows,
  ) async {
    final artists = <ImportedItem>[];
    int? id, title;
    var headed = false;
    await for (final row in rows) {
      if (row.isEmpty) continue;
      if (!headed) {
        final header = CsvHeader(row);
        title = header.column(const ['Channel Title', 'Channel Name']);
        if (title == null) continue;
        headed = true;
        id = header.column(const ['Channel Id', 'Channel ID']);
        continue;
      }
      final name = _artist(csvField(row, title));
      if (name == null) continue;
      artists.add(ImportedItem(artist: name, extId: csvField(row, id)));
    }
    return artists;
  }

  /// [items] with the names [songs] has for their video IDs filled in.
  static List<ImportedItem> named(
    List<ImportedItem> items,
    Map<String, YoutubeSong> songs,
  ) => [
    for (final item in items)
      switch (songs[item.extId]) {
        final song? when item.title == null => ImportedItem(
          title: song.title,
          artist: song.artist,
          album: song.album,
          extId: item.extId,
          duration: item.duration,
          addedAt: item.addedAt,
        ),
        _ => item,
      },
  ];

  /// A moment as Takeout writes one: ISO 8601, or `2021-03-04 05:06:07 UTC`.
  static DateTime? _when(String? text) {
    if (text == null) return null;
    const utc = ' UTC';
    return timeOf(
      text.endsWith(utc)
          ? '${text.substring(0, text.length - utc.length).replaceFirst(' ', 'T')}Z'
          : text,
    );
  }
}
