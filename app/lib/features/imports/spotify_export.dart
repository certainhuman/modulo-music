import 'package:modulo/features/imports/export_models.dart';
import 'package:modulo/features/imports/reading_parts.dart';

/// Reads Spotify's exports: the extended streaming history, and the
/// "account data" with its year of history, playlists and library.
///
/// Each function takes a file as decoded JSON and reads what it can of it.
/// Anything that is not the shape expected is left out, never thrown over.
abstract final class SpotifyExport {
  /// The plays in one file of the extended streaming history
  /// (`Streaming_History_Audio_….json`, or the older `endsong_….json`).
  ///
  /// A record's `ts` is when the stream ended, so a play began that long
  /// less what was played. Podcast episodes, and records naming no song,
  /// are left out.
  static List<ImportedPlay> extendedPlays(Object? json) {
    final plays = <ImportedPlay>[];
    for (final record in mapsIn(json)) {
      final title = textOf(record['master_metadata_track_name']);
      if (title == null) continue;
      if (textOf(record['spotify_episode_uri']) != null ||
          textOf(record['episode_name']) != null) {
        continue;
      }
      final ended = timeOf(record['ts']);
      if (ended == null) continue;
      final played = millisecondsOf(record['ms_played']);
      final at = ended.subtract(played ?? Duration.zero);
      plays.add(
        ImportedPlay(
          at: at,
          listened: played,
          ended: endedAs(textOf(record['reason_end'])),
          utcOffset: offsetHere(at),
          platform: textOf(record['platform']),
          title: title,
          artist: textOf(record['master_metadata_album_artist_name']) ?? '',
          album: textOf(record['master_metadata_album_album_name']),
          extId: textOf(record['spotify_track_uri']),
        ),
      );
    }
    return plays;
  }

  /// How a play ended, from Spotify's `reason_end`.
  static String? endedAs(String? reason) => switch (reason) {
    'trackdone' => Ended.finished,
    'fwdbtn' || 'backbtn' => Ended.skipped,
    'endplay' ||
    'logout' ||
    'unexpected-exit' ||
    'unexpected-exit-while-paused' => Ended.stopped,
    _ => null,
  };

  /// The plays in one file of the account data's history
  /// (`StreamingHistory_music_….json`): a year of it, to the minute, with
  /// no album and no word on how each ended.
  static List<ImportedPlay> accountPlays(Object? json) {
    final plays = <ImportedPlay>[];
    for (final record in mapsIn(json)) {
      final title = textOf(record['trackName']);
      final ended = _minute(record['endTime']);
      if (title == null || ended == null) continue;
      final played = millisecondsOf(record['msPlayed']);
      final at = ended.subtract(played ?? Duration.zero);
      plays.add(
        ImportedPlay(
          at: at,
          listened: played,
          utcOffset: offsetHere(at),
          title: title,
          artist: textOf(record['artistName']) ?? '',
        ),
      );
    }
    return plays;
  }

  /// The playlists in one `Playlist….json`, keyed from [first] on.
  /// Episodes and files of the person's own in a playlist are left out.
  static List<ImportedList> playlists(Object? json, {int first = 0}) {
    final lists = <ImportedList>[];
    final found = json is Map ? json['playlists'] : json;
    for (final playlist in mapsIn(found)) {
      final items = <ImportedItem>[];
      for (final entry in mapsIn(playlist['items'])) {
        final track = entry['track'];
        if (track is! Map) continue;
        final title = textOf(track['trackName']);
        if (title == null) continue;
        items.add(
          ImportedItem(
            title: title,
            artist: textOf(track['artistName']) ?? '',
            album: textOf(track['albumName']),
            extId: textOf(track['trackUri']),
            addedAt: _day(entry['addedDate']),
          ),
        );
      }
      lists.add(
        ImportedList(
          key: 'playlist:${first + lists.length}',
          kind: ImportedListKind.playlist,
          name: textOf(playlist['name']) ?? 'Playlist',
          items: items,
        ),
      );
    }
    return lists;
  }

  /// The liked songs, saved albums and followed artists of
  /// `YourLibrary.json`. Lists with nothing in them are left out.
  static List<ImportedList> library(Object? json) {
    if (json is! Map) return const [];
    final liked = [
      for (final track in mapsIn(json['tracks']))
        if (textOf(track['track']) case final title?)
          ImportedItem(
            title: title,
            artist: textOf(track['artist']) ?? '',
            album: textOf(track['album']),
            extId: textOf(track['uri']),
          ),
    ];
    final albums = [
      for (final album in mapsIn(json['albums']))
        if (textOf(album['album']) case final title?)
          ImportedItem(
            title: title,
            artist: textOf(album['artist']) ?? '',
            extId: textOf(album['uri']),
          ),
    ];
    final artists = [
      for (final artist in mapsIn(json['artists']))
        if (textOf(artist['name']) case final name?)
          ImportedItem(artist: name, extId: textOf(artist['uri'])),
    ];
    return [
      if (liked.isNotEmpty)
        ImportedList(key: 'liked', kind: ImportedListKind.liked, items: liked),
      if (albums.isNotEmpty)
        ImportedList(
          key: 'albums',
          kind: ImportedListKind.albums,
          items: albums,
        ),
      if (artists.isNotEmpty)
        ImportedList(
          key: 'artists',
          kind: ImportedListKind.artists,
          items: artists,
        ),
    ];
  }

  /// `2023-01-05 13:45`, in UTC.
  static DateTime? _minute(Object? value) {
    final text = textOf(value);
    if (text == null) return null;
    final match = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?',
    ).firstMatch(text);
    if (match == null) return timeOf(text);
    return DateTime.utc(
      int.parse(match[1]!),
      int.parse(match[2]!),
      int.parse(match[3]!),
      int.parse(match[4]!),
      int.parse(match[5]!),
      int.parse(match[6] ?? '0'),
    );
  }

  /// `2021-05-03`, as the start of that day in UTC.
  static DateTime? _day(Object? value) {
    final text = textOf(value);
    if (text == null) return null;
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(text);
    if (match == null) return null;
    return DateTime.utc(
      int.parse(match[1]!),
      int.parse(match[2]!),
      int.parse(match[3]!),
    );
  }
}
