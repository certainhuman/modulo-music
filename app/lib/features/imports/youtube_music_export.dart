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

  /// The videos that are YouTube Music's: played there, or from one of
  /// YouTube's own channels for an artist's songs ("Artist - Topic"),
  /// wherever they were watched. What tells a playlist of music from one of
  /// ordinary videos.
  Set<String> music,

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
    final music = <String>{};
    var others = 0;
    for (final record in mapsIn(json)) {
      final id = videoId(textOf(record['titleUrl']));
      final title = _watched(textOf(record['title']));
      final channel = mapsIn(record['subtitles']).firstOrNull;
      final artist = _artist(textOf(channel?['name']));
      if (id != null && _isTopic(textOf(channel?['name']))) music.add(id);
      if (textOf(record['header']) != header) {
        others++;
        // Not a play of YouTube Music's, but it names the video, which a
        // playlist may hold by its ID alone.
        if (id != null && title != null) {
          songs.putIfAbsent(
            id,
            () => (title: title, artist: artist, album: null),
          );
        }
        continue;
      }
      if (id != null) music.add(id);
      final at = timeOf(record['time']);
      if (id == null || at == null || title == null) continue;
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
    return (plays: plays, songs: songs, music: music, others: others);
  }

  /// The plays in `watch-history.html`, which is what Takeout writes
  /// unless asked for JSON: the same records as a page, each a cell headed
  /// by the product, with the song as a link, the channel as another, and
  /// then when, in words ("Dec 10, 2026, 8:35:47 PM EST").
  ///
  /// [undated] counts YouTube Music's records whose time is not in that
  /// form, as an account in another language writes it: those are left
  /// out, and the JSON has to be asked for instead.
  static ({YoutubeHistory history, int undated}) watchHistoryPage(String page) {
    final plays = <ImportedPlay>[];
    final songs = <String, YoutubeSong>{};
    final music = <String>{};
    var others = 0;
    var undated = 0;
    for (final cell in _cell.allMatches(page)) {
      final inMusic = _unescaped(cell[1]!).trim() == header;
      if (!inMusic) others++;
      final watched = _watchedLink.firstMatch(cell[2]!);
      if (watched == null) continue;
      final id = videoId(_unescaped(watched[1]!));
      final title = _unescaped(watched[2]!).trim();
      if (id == null || title.isEmpty) continue;
      final channel = switch (watched[3]) {
        final channel? => _unescaped(channel).trim(),
        null => null,
      };
      final artist = _artist(channel);
      if (inMusic || _isTopic(channel)) music.add(id);
      if (!inMusic) {
        // As in the JSON: it names the video for a playlist that holds it.
        songs.putIfAbsent(
          id,
          () => (title: title, artist: artist, album: null),
        );
        continue;
      }
      final at = _spoken(_unescaped(watched[4]!));
      if (at == null) {
        undated++;
        continue;
      }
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
    return (
      history: (plays: plays, songs: songs, music: music, others: others),
      undated: undated,
    );
  }

  /// One record of the page: what heads it, and what it says.
  static final _cell = RegExp(
    r'mdl-typography--title">([^<]*)<.*?'
    r'mdl-typography--body-1">(.*?)</div>',
    dotAll: true,
  );

  /// "Watched", the video as a link, the channel as another where it is
  /// named, and the time.
  static final _watchedLink = RegExp(
    r'<a href="([^"]*)">(.*?)</a><br>'
    r'(?:<a href="[^"]*">(.*?)</a><br>)?'
    r'([^<]+)<br>',
    dotAll: true,
  );

  static final _entity = RegExp('&(#x?[0-9A-Fa-f]+|[A-Za-z]+);');

  /// [text] with what the page wrote as entities put back.
  static String _unescaped(String text) =>
      text.replaceAllMapped(_entity, (match) {
        final name = match[1]!;
        if (name.startsWith('#')) {
          final code = name[1] == 'x' || name[1] == 'X'
              ? int.tryParse(name.substring(2), radix: 16)
              : int.tryParse(name.substring(1));
          return code == null ? match[0]! : String.fromCharCode(code);
        }
        return const {
              'amp': '&',
              'lt': '<',
              'gt': '>',
              'quot': '"',
              'apos': "'",
              'nbsp': ' ',
            }[name] ??
            match[0]!;
      });

  static final _spokenTime = RegExp(
    r'^([A-Za-z]{3})[a-z]*\.? (\d{1,2}), (\d{4}), '
    r'(\d{1,2}):(\d{2}):(\d{2})[\s\u00a0\u202f]*([AaPp][Mm]) (\S+)$',
  );

  static const _months = [
    'jan', 'feb', 'mar', 'apr', 'may', 'jun', //
    'jul', 'aug', 'sep', 'oct', 'nov', 'dec',
  ];

  /// How far the zones the page names by a short word are from UTC, in
  /// minutes. Only words that mean one thing: "IST" and "CST" elsewhere do
  /// not, and a page that uses one of those is not read.
  static const _zones = {
    'UTC': 0, 'GMT': 0, 'WET': 0, 'WEST': 60, 'BST': 60, //
    'CET': 60, 'CEST': 120, 'EET': 120, 'EEST': 180, 'MSK': 180,
    'EST': -300, 'EDT': -240, 'CDT': -300, 'MST': -420, 'MDT': -360,
    'PST': -480, 'PDT': -420, 'AKST': -540, 'AKDT': -480, 'HST': -600,
    'AEST': 600, 'AEDT': 660, 'ACST': 570, 'ACDT': 630, 'AWST': 480,
    'NZST': 720, 'NZDT': 780, 'JST': 540, 'KST': 540, 'SGT': 480,
    'HKT': 480,
  };

  static final _zoneByHours = RegExp(
    r'^(?:GMT|UTC)([+-])(\d{1,2})(?::?(\d{2}))?$',
  );

  /// The moment a time written in words names, or `null` for one in a
  /// form or a zone this does not know.
  static DateTime? _spoken(String text) {
    final said = _spokenTime.firstMatch(text.trim());
    if (said == null) return null;
    final month = _months.indexOf(said[1]!.toLowerCase()) + 1;
    if (month == 0) return null;
    final zone = said[8]!;
    var offset = _zones[zone];
    if (offset == null) {
      final byHours = _zoneByHours.firstMatch(zone);
      if (byHours == null) return null;
      final minutes =
          int.parse(byHours[2]!) * 60 + int.parse(byHours[3] ?? '0');
      offset = byHours[1] == '-' ? -minutes : minutes;
    }
    var hour = int.parse(said[4]!) % 12;
    if (said[7]!.toLowerCase() == 'pm') hour += 12;
    return DateTime.utc(
      int.parse(said[3]!),
      month,
      int.parse(said[2]!),
      hour,
      int.parse(said[5]!),
      int.parse(said[6]!),
    ).subtract(Duration(minutes: offset));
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

  /// Whether a channel is one of YouTube's own for an artist's songs.
  static bool _isTopic(String? channel) =>
      channel != null && channel.endsWith(' - Topic');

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
