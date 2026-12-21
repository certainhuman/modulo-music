import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/features/imports/apple_music_export.dart';
import 'package:modulo/features/imports/csv_rows.dart';
import 'package:modulo/features/imports/export_models.dart';
import 'package:modulo/features/imports/export_reader.dart';
import 'package:modulo/features/imports/reading_parts.dart';
import 'package:modulo/features/imports/spotify_export.dart';
import 'package:modulo/features/imports/youtube_music_export.dart';

ChosenFile _text(String name, String text) =>
    ChosenFile.bytes(name, utf8.encode(text));

ChosenFile _json(String name, Object json) => _text(name, jsonEncode(json));

/// A zip of [files], each a name and its text.
List<int> _zip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final MapEntry(:key, :value) in files.entries) {
    archive.addFile(ArchiveFile.bytes(key, value));
  }
  return ZipEncoder().encode(archive);
}

Stream<List<String>> _rows(String csv) => Stream.fromIterable(csvRowsOf(csv));

const _extended = [
  {
    'ts': '2023-03-04T12:05:18Z',
    'platform': 'Android OS',
    'ms_played': 318000,
    'conn_country': 'AU',
    'ip_addr_decrypted': '203.0.113.9',
    'master_metadata_track_name': 'Weird Fishes / Arpeggi',
    'master_metadata_album_artist_name': 'Radiohead',
    'master_metadata_album_album_name': 'In Rainbows',
    'spotify_track_uri': 'spotify:track:fishes',
    'episode_name': null,
    'spotify_episode_uri': null,
    'reason_start': 'clickrow',
    'reason_end': 'trackdone',
    'skipped': false,
  },
  {
    'ts': '2023-03-04T12:06:00Z',
    'platform': 'Android OS',
    'ms_played': 42000,
    'master_metadata_track_name': 'Roygbiv',
    'master_metadata_album_artist_name': 'Boards of Canada',
    'master_metadata_album_album_name': 'Music Has the Right to Children',
    'spotify_track_uri': 'spotify:track:roygbiv',
    'reason_end': 'fwdbtn',
  },
  // A podcast.
  {
    'ts': '2023-03-04T13:00:00Z',
    'ms_played': 1800000,
    'master_metadata_track_name': null,
    'episode_name': 'An episode',
    'spotify_episode_uri': 'spotify:episode:one',
    'reason_end': 'endplay',
  },
  // A song Spotify no longer names.
  {
    'ts': '2023-03-04T14:00:00Z',
    'ms_played': 1000,
    'master_metadata_track_name': null,
    'spotify_track_uri': null,
  },
  {
    'ts': '2023-03-05T09:00:00Z',
    'platform': 'Windows 10',
    'ms_played': 9000,
    'master_metadata_track_name': 'Archangel',
    'master_metadata_album_artist_name': 'Burial',
    'master_metadata_album_album_name': 'Untrue',
    'spotify_track_uri': 'spotify:track:archangel',
    'reason_end': 'something-new',
  },
  'not a record at all',
];

void main() {
  group('CSV', () {
    test('a quoted field keeps its commas, line breaks and quotes', () {
      expect(
        csvRowsOf(
          'Song Name,Artist\r\n'
          '"Hello, Goodbye","The ""Fab"" Four"\r\n'
          '"Two\nLines",Someone\n'
          '\n'
          'Last,One',
        ),
        [
          ['Song Name', 'Artist'],
          ['Hello, Goodbye', 'The "Fab" Four'],
          ['Two\nLines', 'Someone'],
          <String>[],
          ['Last', 'One'],
        ],
      );
    });

    test('rows come out the same however the text is cut up', () {
      const text =
          '﻿a,"b,1",c\r\n"quoted ""x""\r\nacross lines",,\rlast,"",end\n';
      final whole = csvRowsOf(text);
      expect(whole, [
        ['a', 'b,1', 'c'],
        ['quoted "x"\r\nacross lines', '', ''],
        ['last', '', 'end'],
      ]);
      for (var size = 1; size < 7; size++) {
        final splitter = CsvSplitter();
        final rows = <List<String>>[];
        for (var at = 0; at < text.length; at += size) {
          final end = at + size > text.length ? text.length : at + size;
          rows.addAll(splitter.add(text.substring(at, end)));
        }
        rows.addAll(splitter.close());
        expect(rows, whole, reason: 'in pieces of $size');
      }
    });

    test('columns are found by name, whatever the case and spacing', () {
      final header = CsvHeader([
        'Song Name',
        'ARTIST_NAME',
        'utc offset in seconds',
      ]);
      expect(header.column(['Content Name', 'Song Name']), 0);
      expect(header.column(['Artist Name']), 1);
      expect(header.column(['UTC Offset In Seconds']), 2);
      expect(header.column(['Album Name']), isNull);
    });
  });

  group('Spotify', () {
    test('a play began when its stream ended, less what was played', () {
      final plays = SpotifyExport.extendedPlays(_extended);

      expect(plays, hasLength(3));
      final first = plays.first;
      // Ended 12:05:18 after 5:18 of it.
      expect(first.at, DateTime.utc(2023, 3, 4, 12));
      expect(first.listened, const Duration(seconds: 318));
      expect(first.ended, Ended.finished);
      expect(first.platform, 'Android OS');
      expect(first.title, 'Weird Fishes / Arpeggi');
      expect(first.artist, 'Radiohead');
      expect(first.album, 'In Rainbows');
      expect(first.extId, 'spotify:track:fishes');
      expect(first.duration, isNull);
      // No zone in the export: this device's own, at that moment.
      expect(first.utcOffset, offsetHere(first.at));
      expect(first.toJson(), {
        'at': DateTime.utc(2023, 3, 4, 12).millisecondsSinceEpoch,
        'listened_ms': 318000,
        'ended': 'finished',
        'utc_offset_min': offsetHere(first.at).inMinutes,
        'platform': 'Android OS',
        'title': 'Weird Fishes / Arpeggi',
        'artist': 'Radiohead',
        'album': 'In Rainbows',
        'ext_id': 'spotify:track:fishes',
        'duration_ms': null,
      });
    });

    test('podcasts and nameless songs are left out, and how each ended is '
        'read', () {
      final plays = SpotifyExport.extendedPlays(_extended);

      expect(
        [for (final play in plays) play.title],
        ['Weird Fishes / Arpeggi', 'Roygbiv', 'Archangel'],
      );
      expect(
        [for (final play in plays) play.ended],
        [Ended.finished, Ended.skipped, null],
      );
      expect(SpotifyExport.endedAs('endplay'), Ended.stopped);
      expect(
        SpotifyExport.endedAs('unexpected-exit-while-paused'),
        Ended.stopped,
      );
      expect(SpotifyExport.endedAs('backbtn'), Ended.skipped);
      expect(SpotifyExport.endedAs(null), isNull);
    });

    test('what is not a history at all gives nothing', () {
      expect(SpotifyExport.extendedPlays({'not': 'a list'}), isEmpty);
      expect(SpotifyExport.extendedPlays(null), isEmpty);
      expect(SpotifyExport.accountPlays('text'), isEmpty);
      expect(SpotifyExport.playlists(42), isEmpty);
      expect(SpotifyExport.library(const []), isEmpty);
    });

    test('the account data’s history is read to the minute', () {
      final plays = SpotifyExport.accountPlays([
        {
          'endTime': '2024-01-05 13:45',
          'artistName': 'Slowdive',
          'trackName': 'Alison',
          'msPlayed': 231000,
        },
        {'endTime': 'whenever', 'trackName': 'Nothing'},
      ]);

      expect(plays, hasLength(1));
      expect(plays.single.at, DateTime.utc(2024, 1, 5, 13, 41, 9));
      expect(plays.single.artist, 'Slowdive');
      expect(plays.single.album, isNull);
      expect(plays.single.ended, isNull);
    });

    test('playlists keep their order and when each song was added', () {
      final lists = SpotifyExport.playlists({
        'playlists': [
          {
            'name': 'Road Trip',
            'lastModifiedDate': '2023-06-01',
            'items': [
              {
                'track': {
                  'trackName': 'Teardrop',
                  'artistName': 'Massive Attack',
                  'albumName': 'Mezzanine',
                  'trackUri': 'spotify:track:teardrop',
                },
                'episode': null,
                'addedDate': '2021-05-03',
              },
              // An episode, and a file of the person's own.
              {
                'track': null,
                'episode': {'episodeName': 'x'},
              },
              {
                'track': null,
                'localTrack': {'uri': 'spotify:local:x'},
              },
              {
                'track': {'trackName': 'Glory Box', 'artistName': 'Portishead'},
              },
            ],
          },
          {'name': 'Empty', 'items': []},
        ],
      }, first: 3);

      expect(
        [for (final list in lists) (list.key, list.name)],
        [('playlist:3', 'Road Trip'), ('playlist:4', 'Empty')],
      );
      final items = lists.first.items;
      expect([for (final item in items) item.title], ['Teardrop', 'Glory Box']);
      expect(items.first.addedAt, DateTime.utc(2021, 5, 3));
      expect(items.first.toJson(), {
        'title': 'Teardrop',
        'artist': 'Massive Attack',
        'album': 'Mezzanine',
        'ext_id': 'spotify:track:teardrop',
        'duration_ms': null,
        'added_at': DateTime.utc(2021, 5, 3).millisecondsSinceEpoch,
      });
      expect(items.last.addedAt, isNull);
    });

    test('the library gives liked songs, albums and artists', () {
      final lists = SpotifyExport.library({
        'tracks': [
          {
            'artist': 'Burial',
            'album': 'Untrue',
            'track': 'Archangel',
            'uri': 'spotify:track:archangel',
          },
        ],
        'albums': [
          {'artist': 'Slowdive', 'album': 'Souvlaki', 'uri': 'spotify:album:s'},
        ],
        'artists': [
          {'name': 'Cocteau Twins', 'uri': 'spotify:artist:ct'},
        ],
        'shows': [
          {'name': 'A podcast'},
        ],
      });

      expect(
        [for (final list in lists) (list.key, list.kind)],
        [
          ('liked', ImportedListKind.liked),
          ('albums', ImportedListKind.albums),
          ('artists', ImportedListKind.artists),
        ],
      );
      expect(lists[0].items.single.title, 'Archangel');
      expect(lists[1].items.single.title, 'Souvlaki');
      expect(lists[1].items.single.artist, 'Slowdive');
      expect(lists[2].items.single.title, isNull);
      expect(lists[2].items.single.artist, 'Cocteau Twins');
    });
  });

  group('Apple Music', () {
    const activity =
        'Album Name,Artist Name,Song Name,End Reason Type,Event Type,'
        'Event Start Timestamp,Event End Timestamp,'
        'Media Duration In Milliseconds,Play Duration Milliseconds,'
        'UTC Offset In Seconds,Device Type\n'
        'In Rainbows,Radiohead,Reckoner,NATURAL_END_OF_TRACK,PLAY_END,'
        '2022-08-01T09:00:00.000Z,2022-08-01T09:04:50.000Z,290000,290000,'
        '36000,iPhone\n'
        // A name with a comma and a line break in it.
        'Untrue,Burial,"Near Dark, or\nthereabouts",TRACK_SKIPPED_FORWARDS,'
        'PLAY_END,2022-08-01T09:05:00Z,2022-08-01T09:05:20Z,234000,20000,'
        '-18000,MacBook\n'
        // Not the end of a play.
        'Untrue,Burial,Archangel,,LYRIC_DISPLAY,2022-08-01T09:06:00Z,,238000,,'
        '36000,iPhone\n'
        'Souvlaki,Slowdive,Alison,PLAYBACK_MANUALLY_PAUSED,PLAY_END,,'
        '2022-08-01T10:03:51Z,231000,231000,,\n'
        // Says no time at all.
        'Souvlaki,Slowdive,Sing,NATURAL_END_OF_TRACK,PLAY_END,,,,,,\n';

    test('plays are read by what the columns are called', () async {
      final read = await AppleMusicExport.playActivity(_rows(activity));

      expect(read.problem, isNull);
      expect(read.unreadable, 1);
      expect(
        [for (final play in read.plays) play.title],
        ['Reckoner', 'Near Dark, or\nthereabouts', 'Alison'],
      );
      final reckoner = read.plays.first;
      expect(reckoner.at, DateTime.utc(2022, 8, 1, 9));
      expect(reckoner.listened, const Duration(seconds: 290));
      expect(reckoner.duration, const Duration(seconds: 290));
      expect(reckoner.utcOffset, const Duration(hours: 10));
      expect(reckoner.ended, Ended.finished);
      expect(reckoner.platform, 'iPhone');
      expect(reckoner.album, 'In Rainbows');
      expect(reckoner.extId, isNull);

      expect(read.plays[1].ended, Ended.skipped);
      expect(read.plays[1].utcOffset, const Duration(hours: -5));

      // With no start, it began its length before it ended.
      final alison = read.plays[2];
      expect(alison.at, DateTime.utc(2022, 8, 1, 10));
      expect(alison.ended, Ended.stopped);
      expect(alison.utcOffset, isNull);
      expect(alison.platform, isNull);
    });

    test('another spelling of a column is found too', () async {
      final read = await AppleMusicExport.playActivity(
        _rows(
          'content name,ARTIST NAME,Event_Start_Timestamp\n'
          'Sing,Slowdive,2022-08-01T10:00:00Z\n',
        ),
      );

      expect(read.problem, isNull);
      expect(read.plays.single.title, 'Sing');
      expect(read.plays.single.artist, 'Slowdive');
      expect(read.plays.single.listened, isNull);
    });

    test('a file without the columns needed says so, and gives nothing', () async {
      final noTitle = await AppleMusicExport.playActivity(
        _rows(
          'Artist Name,Event Start Timestamp\nSlowdive,2022-08-01T10:00:00Z\n',
        ),
      );
      expect(noTitle.plays, isEmpty);
      expect(noTitle.problem, contains('name of each song'));

      final noTime = await AppleMusicExport.playActivity(
        _rows('Song Name,Artist Name\nSing,Slowdive\n'),
      );
      expect(noTime.plays, isEmpty);
      expect(noTime.problem, contains('when each song played'));

      final empty = await AppleMusicExport.playActivity(const Stream.empty());
      expect(empty.problem, isNotNull);
    });

    test('the library’s playlists name their songs through its tracks', () {
      final library = AppleMusicExport.library(
        tracks: [
          {
            'Title': 'Alison',
            'Artist': 'Slowdive',
            'Album': 'Souvlaki',
            'Track Identifier': 11,
            'Date Added To Library': '2021-02-03T04:05:06Z',
            'Track Like Rating': 'LIKED',
          },
          {'Title': 'Sing', 'Artist': 'Slowdive', 'Track Identifier': 12},
          {'Nothing': 'useful'},
        ],
        playlists: [
          {
            'Container Type': 'Playlist',
            'Container Identifier': 5,
            'Title': 'Evenings',
            // One it has no track for.
            'Playlist Item Identifiers': [12, 11, 99],
          },
          {'Container Type': 'Folder', 'Title': 'A folder'},
        ],
      );

      expect(library.problems, isEmpty);
      expect(
        [for (final list in library.lists) (list.key, list.kind, list.name)],
        [
          ('playlist:0', ImportedListKind.playlist, 'Evenings'),
          ('liked', ImportedListKind.liked, null),
        ],
      );
      expect(
        [for (final item in library.lists.first.items) item.title],
        ['Sing', 'Alison'],
      );
      expect(
        library.lists.last.items.single.addedAt,
        DateTime.utc(2021, 2, 3, 4, 5, 6),
      );
    });

    test('library files of another shape are said to be, not guessed at', () {
      final library = AppleMusicExport.library(
        tracks: {'tracks': 'elsewhere'},
        playlists: [
          {'what': 'is this'},
        ],
      );

      expect(library.lists, isEmpty);
      expect(library.problems, hasLength(2));
    });
  });

  group('YouTube Music', () {
    const history = [
      {
        'header': 'YouTube Music',
        'title': 'Watched Cherry-coloured Funk',
        'titleUrl': 'https://music.youtube.com/watch?v=aaaaaaaaaaa',
        'subtitles': [
          {
            'name': 'Cocteau Twins - Topic',
            'url': 'https://www.youtube.com/channel/UC1',
          },
        ],
        'time': '2024-07-17T09:10:00.123Z',
        'products': ['YouTube'],
        'activityControls': ['YouTube watch history'],
      },
      // Ordinary YouTube.
      {
        'header': 'YouTube',
        'title': 'Watched How to tile a bathroom',
        'titleUrl': 'https://www.youtube.com/watch?v=bbbbbbbbbbb',
        'subtitles': [
          {'name': 'Tiles', 'url': 'https://www.youtube.com/channel/UC2'},
        ],
        'time': '2024-07-17T10:00:00Z',
      },
      // Since removed: no address.
      {
        'header': 'YouTube Music',
        'title': 'Watched a video that has been removed',
        'time': '2024-07-17T11:00:00Z',
      },
      {
        'header': 'YouTube Music',
        'title': 'Watched Olson',
        'titleUrl': 'https://music.youtube.com/watch?v=ccccccccccc',
        'time': '2024-07-18T01:25:00Z',
      },
    ];

    test('only YouTube Music’s own records are plays, with no length', () {
      final read = YoutubeMusicExport.watchHistory(history);

      expect(read.others, 1);
      expect(
        [for (final play in read.plays) (play.title, play.artist, play.extId)],
        [
          ('Cherry-coloured Funk', 'Cocteau Twins', 'aaaaaaaaaaa'),
          ('Olson', '', 'ccccccccccc'),
        ],
      );
      final first = read.plays.first;
      expect(first.at, DateTime.utc(2024, 7, 17, 9, 10, 0, 123));
      expect(first.listened, isNull);
      expect(first.ended, isNull);
      expect(first.duration, isNull);
      expect(first.utcOffset, offsetHere(first.at));
      expect(read.songs['aaaaaaaaaaa'], (
        title: 'Cherry-coloured Funk',
        artist: 'Cocteau Twins',
        album: null,
      ));
    });

    /// A record as Takeout's page writes one.
    String cell(
      String product,
      String address,
      String title,
      String when, {
      String? channel,
    }) =>
        '<div class="outer-cell mdl-cell mdl-cell--12-col mdl-shadow--2dp">'
        '<div class="mdl-grid"><div class="header-cell mdl-cell mdl-cell--12-col">'
        '<p class="mdl-typography--title">$product<br></p></div>'
        '<div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1">'
        'Watched <a href="$address">$title</a><br>'
        '${channel == null ? '' : '<a href="https://www.youtube.com/channel/UC1">$channel</a><br>'}'
        '$when<br></div><div class="content-cell mdl-cell mdl-cell--6-col '
        'mdl-typography--body-1 mdl-typography--text-right"></div>'
        '<div class="content-cell mdl-cell mdl-cell--12-col mdl-typography--caption">'
        '<b>Products:</b><br>&emsp;YouTube<br></div></div></div>';

    test('the history as a web page is read as the JSON is', () {
      final page =
          '<html><body>'
          '${cell('YouTube Music', 'https://music.youtube.com/watch?v=aaaaaaaaaaa', 'Cherry-coloured Funk', 'Jul 17, 2024, 9:10:00 PM EST', channel: 'Cocteau Twins - Topic')}'
          '${cell('YouTube', 'https://www.youtube.com/watch?v=bbbbbbbbbbb', 'How to fold a map', 'Jul 17, 2024, 9:20:00 PM EST', channel: 'Maps &amp; More')}'
          '${cell('YouTube Music', 'https://music.youtube.com/watch?v=ccccccccccc', 'Rock &amp; Roll &#39;94', 'Jan 2, 2025, 12:05:09 AM GMT+10:30')}'
          '${cell('YouTube Music', 'https://music.youtube.com/watch?v=ddddddddddd', 'Olson', '17 juil. 2024, 21:10:00 UTC')}'
          '</body></html>';

      final read = YoutubeMusicExport.watchHistoryPage(page);

      expect(read.undated, 1);
      expect(read.history.others, 1);
      expect(
        [
          for (final play in read.history.plays)
            (play.title, play.artist, play.extId, play.at),
        ],
        [
          (
            'Cherry-coloured Funk',
            'Cocteau Twins',
            'aaaaaaaaaaa',
            DateTime.utc(2024, 7, 18, 2, 10),
          ),
          (
            "Rock & Roll '94",
            '',
            'ccccccccccc',
            DateTime.utc(2025, 1, 1, 13, 35, 9),
          ),
        ],
      );
      expect(read.history.plays.first.listened, isNull);
      // An ordinary video is no play, but is named for a playlist's sake.
      expect(read.history.songs['bbbbbbbbbbb'], (
        title: 'How to fold a map',
        artist: 'Maps & More',
        album: null,
      ));
    });

    test('an ordinary YouTube record names a video without being a play', () {
      final read = YoutubeMusicExport.watchHistory(history);

      expect(read.plays.any((play) => play.extId == 'bbbbbbbbbbb'), isFalse);
      expect(read.songs['bbbbbbbbbbb']?.title, isNotNull);
    });

    test('a web-page history alone is read, and one with times it cannot '
        'read says to ask for JSON', () async {
      final good = await readExport([
        _text(
          'watch-history.html',
          cell(
            'YouTube Music',
            'https://music.youtube.com/watch?v=aaaaaaaaaaa',
            'Cherry-coloured Funk',
            'Jul 17, 2024, 9:10:00 PM EST',
          ),
        ),
      ]);
      expect(good.service, ExportService.youtubeMusic);
      expect(good.plays.single.title, 'Cherry-coloured Funk');
      expect(good.unread, isEmpty);

      final other = await readExport([
        _text(
          'watch-history.html',
          cell(
            'YouTube Music',
            'https://music.youtube.com/watch?v=aaaaaaaaaaa',
            'Cherry-coloured Funk',
            '17 juil. 2024, 21:10:00 UTC',
          ),
        ),
      ]);
      expect(other.plays, isEmpty);
      expect(other.unread.single.why, contains('JSON'));
    });

    test('a video’s ID is read from either kind of address', () {
      expect(
        YoutubeMusicExport.videoId(
          'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=3',
        ),
        'dQw4w9WgXcQ',
      );
      expect(
        YoutubeMusicExport.videoId('https://youtu.be/dQw4w9WgXcQ'),
        'dQw4w9WgXcQ',
      );
      expect(YoutubeMusicExport.videoId('https://music.youtube.com/'), isNull);
      expect(YoutubeMusicExport.videoId(null), isNull);
    });

    test(
      'a playlist’s file gives bare video IDs and when they were added',
      () async {
        final read = await YoutubeMusicExport.playlist(
          _rows(
            'Video ID,Playlist Video Creation Timestamp\n'
            'aaaaaaaaaaa,2023-05-01T10:20:30+00:00\n'
            ' ccccccccccc ,2023-05-02T10:20:30+00:00\n'
            ',\n',
          ),
        );

        expect(read.name, isNull);
        expect(
          [for (final item in read.items) item.extId],
          ['aaaaaaaaaaa', 'ccccccccccc'],
        );
        expect(read.items.first.title, isNull);
        expect(read.items.first.addedAt, DateTime.utc(2023, 5, 1, 10, 20, 30));
      },
    );

    test(
      'an older playlist file names the playlist before its songs',
      () async {
        final read = await YoutubeMusicExport.playlist(
          _rows(
            'Playlist Id,Channel Id,Time Created,Time Updated,Title,Description,Visibility\n'
            'PL1,UC1,2021-01-01 00:00:00 UTC,2021-02-01 00:00:00 UTC,Late nights,,Private\n'
            '\n'
            'Video Id,Time Added\n'
            'aaaaaaaaaaa,2021-03-04 05:06:07 UTC\n',
          ),
        );

        expect(read.name, 'Late nights');
        expect(read.items.single.extId, 'aaaaaaaaaaa');
        expect(read.items.single.addedAt, DateTime.utc(2021, 3, 4, 5, 6, 7));
      },
    );

    test('the library’s songs and the subscriptions are read', () async {
      final songs = await YoutubeMusicExport.librarySongs(
        _rows(
          'Video ID,Song Title,Album Title,Artist Name 1,Artist Name 2\n'
          'ccccccccccc,Olson,Music Has the Right to Children,Boards of Canada,\n',
        ),
      );
      expect(songs['ccccccccccc'], (
        title: 'Olson',
        artist: 'Boards of Canada',
        album: 'Music Has the Right to Children',
      ));

      final artists = await YoutubeMusicExport.subscriptions(
        _rows(
          'Channel Id,Channel Url,Channel Title\n'
          'UC1,http://www.youtube.com/channel/UC1,Cocteau Twins - Topic\n'
          'UC2,http://www.youtube.com/channel/UC2,Tiles\n',
        ),
      );
      expect(
        [for (final artist in artists) (artist.artist, artist.extId)],
        [('Cocteau Twins', 'UC1'), ('Tiles', 'UC2')],
      );

      final named = YoutubeMusicExport.named(const [
        ImportedItem(extId: 'ccccccccccc'),
        ImportedItem(extId: 'zzzzzzzzzzz'),
      ], songs);
      expect(named.first.title, 'Olson');
      expect(named.first.album, 'Music Has the Right to Children');
      expect(named.last.title, isNull);
    });
  });

  group('what was chosen', () {
    test('a zip with the files in a folder is read as one export', () async {
      final zip = _zip({
        'my_spotify_data/Spotify Extended Streaming History/'
            'Streaming_History_Audio_2023_1.json': utf8.encode(
          jsonEncode(_extended),
        ),
        'my_spotify_data/Spotify Extended Streaming History/'
            'Streaming_History_Audio_2022_0.json': utf8.encode(
          jsonEncode([
            {
              'ts': '2022-01-01T00:03:00Z',
              'ms_played': 180000,
              'master_metadata_track_name': 'Olson',
              'master_metadata_album_artist_name': 'Boards of Canada',
              'reason_end': 'trackdone',
            },
          ]),
        ),
        'my_spotify_data/Spotify Extended Streaming History/ReadMeFirst.pdf': [
          1,
          2,
          3,
        ],
        'my_spotify_data/Spotify Account Data/Playlist1.json': utf8.encode(
          jsonEncode({
            'playlists': [
              {
                'name': 'Road Trip',
                'items': [
                  {
                    'track': {
                      'trackName': 'Teardrop',
                      'artistName': 'Massive Attack',
                    },
                  },
                ],
              },
            ],
          }),
        ),
        // Has the same plays, less exactly.
        'my_spotify_data/Spotify Account Data/StreamingHistory_music_0.json':
            utf8.encode(
              jsonEncode([
                {
                  'endTime': '2023-03-04 12:05',
                  'artistName': 'Radiohead',
                  'trackName': 'Weird Fishes / Arpeggi',
                  'msPlayed': 318000,
                },
              ]),
            ),
        'my_spotify_data/Spotify Account Data/StreamingHistory_podcast_0.json':
            utf8.encode('[]'),
      });

      final reading = await readExportHere([
        ChosenFile.bytes('my_spotify_data.zip', zip),
      ]);

      expect(reading.service, ExportService.spotify);
      // Oldest first, across the files.
      expect(
        [for (final play in reading.plays) play.title],
        ['Olson', 'Weird Fishes / Arpeggi', 'Roygbiv', 'Archangel'],
      );
      expect(reading.firstPlay, DateTime.utc(2022, 1, 1));
      expect(reading.lastPlay, DateTime.utc(2023, 3, 5, 8, 59, 51));
      expect(reading.playlists.single.name, 'Road Trip');
      expect(reading.parts, {ExportPart.plays, ExportPart.playlists});
      expect(
        reading.unread.single.name,
        endsWith('StreamingHistory_music_0.json'),
      );
      expect(reading.unread.single.why, contains('extended history'));
      expect(reading.read, hasLength(3));
      expect(reading.isEmpty, isFalse);
    });

    test('a ranged zip skips the video entries in a Takeout', () async {
      final bytes = Uint8List.fromList(
        _zip({
          'Takeout/YouTube and YouTube Music/videos/Video.mp4': List.filled(
            65536,
            42,
          ),
          'Takeout/YouTube and YouTube Music/history/watch-history.json': utf8
              .encode(
                jsonEncode([
                  {
                    'header': 'YouTube Music',
                    'title': 'Watched Cherry-coloured Funk',
                    'titleUrl': 'https://music.youtube.com/watch?v=aaaaaaaaaaa',
                    'time': '2024-07-17T09:10:00Z',
                  },
                ]),
              ),
        }),
      );
      // The second local header starts where the video's compressed data ends.
      final media = ByteData.sublistView(bytes);
      final mediaEnd =
          30 +
          media.getUint16(26, Endian.little) +
          media.getUint16(28, Endian.little) +
          media.getUint32(18, Endian.little);
      final requests = <int>[];
      final reading = await readExportHere([
        ChosenFile(
          name: 'takeout.zip',
          size: bytes.length,
          open: () => throw StateError('The whole archive was requested.'),
          readRange: (start, end) async {
            requests.add(start);
            return Uint8List.sublistView(bytes, start, end);
          },
        ),
      ]);

      expect(requests, isNotEmpty);
      expect(requests, everyElement(greaterThanOrEqualTo(mediaEnd)));
      expect(reading.unread, isEmpty);
      expect(reading.plays.single.title, 'Cherry-coloured Funk');
    });

    test('a zip inside a zip is opened, as Apple’s is', () async {
      final inner = _zip({
        'Apple Music Activity/Apple Music Play Activity.csv': utf8.encode(
          'Song Name,Artist Name,Event Start Timestamp,Event Type\n'
          'Alison,Slowdive,2022-08-01T10:00:00Z,PLAY_END\n',
        ),
        'Apple Music Activity/Apple Music - Favorites.csv': utf8.encode(
          'a,b\n',
        ),
        'Apple Music Activity/Something else.csv': utf8.encode('a,b\n'),
      });
      final outer = _zip({
        'Apple Media Services information/Apple_Media_Services.zip': inner,
        'Apple Media Services information/Other data.zip': [0, 1, 2],
      });

      final reading = await readExportHere([
        ChosenFile.bytes('Apple Media Services information.zip', outer),
      ]);

      expect(reading.service, ExportService.appleMusic);
      expect(reading.plays.single.title, 'Alison');
      expect(
        reading.unread.single.name,
        endsWith('Apple Music - Favorites.csv'),
      );
    });

    test('a large file in a zip is unpacked to disk and read from there, '
        'then cleared away', () async {
      bool scratch(FileSystemEntity entry) =>
          entry.path.contains('modulo-import-$pid-');
      final before = Directory.systemTemp.listSync().where(scratch).length;
      final rows = [
        'Song Name,Artist Name,Event Start Timestamp,Event Type',
        for (var n = 0; n < 500; n++)
          '"Song $n, take ""two""",Someone,'
              '2022-08-01T10:${'${n ~/ 60}'.padLeft(2, '0')}:'
              '${'${n % 60}'.padLeft(2, '0')}Z,PLAY_END',
      ];
      final zip = _zip({
        'Apple Music Activity/Apple Music Play Activity.csv': utf8.encode(
          rows.join('\r\n'),
        ),
      });

      final reading = await readExportHere([
        ChosenFile.bytes('Apple_Media_Services.zip', zip),
      ], unpackOver: 1024);

      expect(reading.service, ExportService.appleMusic);
      expect(reading.plays, hasLength(500));
      expect(reading.plays.last.title, 'Song 499, take "two"');
      expect(reading.unread, isEmpty);
      expect(Directory.systemTemp.listSync().where(scratch).length, before);
    });

    test('a zip on this device is read off the main thread', () async {
      final folder = await Directory.systemTemp.createTemp(
        'modulo-import-test',
      );
      addTearDown(() => folder.delete(recursive: true));
      final file = File('${folder.path}/my_spotify_data.zip');
      await file.writeAsBytes(
        _zip({
          'Spotify Extended Streaming History/Streaming_History_Audio_2023_1.json':
              utf8.encode(jsonEncode(_extended)),
        }),
      );

      final reading = await readExport([ChosenFile.at(file.path)]);

      expect(reading.service, ExportService.spotify);
      expect(reading.plays, hasLength(3));
    });

    test(
      'loose YouTube Music files name a playlist’s songs between them',
      () async {
        final reading = await readExportHere([
          _json('watch-history.json', const [
            {
              'header': 'YouTube Music',
              'title': 'Watched Cherry-coloured Funk',
              'titleUrl': 'https://music.youtube.com/watch?v=aaaaaaaaaaa',
              'subtitles': [
                {'name': 'Cocteau Twins - Topic'},
              ],
              'time': '2024-07-17T09:10:00Z',
            },
            {
              'header': 'YouTube',
              'title': 'Watched Something else',
              'titleUrl': 'https://www.youtube.com/watch?v=bbbbbbbbbbb',
              'time': '2024-07-17T10:00:00Z',
            },
          ]),
          _text(
            'music library songs.csv',
            'Video ID,Song Title,Album Title,Artist Name 1\n'
                'ccccccccccc,Olson,Music Has the Right to Children,Boards of Canada\n',
          ),
          _text(
            'Road Trip-videos.csv',
            'Video ID,Playlist Video Creation Timestamp\n'
                'ccccccccccc,2023-05-01T10:20:30+00:00\n'
                'aaaaaaaaaaa,2023-05-02T10:20:30+00:00\n'
                'ddddddddddd,2023-05-03T10:20:30+00:00\n',
          ),
          _text(
            'Liked music-videos.csv',
            'Video ID,Playlist Video Creation Timestamp\n'
                'aaaaaaaaaaa,2023-06-01T00:00:00+00:00\n',
          ),
          _text(
            'Watch later-videos.csv',
            'Video ID,Playlist Video Creation Timestamp\n'
                'bbbbbbbbbbb,2023-06-01T00:00:00+00:00\n',
          ),
          // Renamed, but still a playlist by what it holds.
          _text(
            'my list.csv',
            'Video ID,Playlist Video Creation Timestamp\n'
                'aaaaaaaaaaa,2023-06-01T00:00:00+00:00\n',
          ),
          _text(
            'playlists.csv',
            'Playlist ID,Playlist Title (Original)\nPL1,Road Trip\n',
          ),
          _text('watch-history.html', '<html></html>'),
          _text('notes.txt', 'nothing to do with it'),
        ]);

        expect(reading.service, ExportService.youtubeMusic);
        expect(reading.plays.single.title, 'Cherry-coloured Funk');
        expect(
          [for (final list in reading.lists) (list.key, list.kind, list.name)],
          [
            ('liked', ImportedListKind.liked, null),
            ('playlist:0', ImportedListKind.playlist, 'my list'),
            ('playlist:1', ImportedListKind.playlist, 'Road Trip'),
          ],
        );
        final trip = reading.lists.last.items;
        expect(
          [for (final item in trip) (item.extId, item.title, item.artist)],
          [
            ('ccccccccccc', 'Olson', 'Boards of Canada'),
            ('aaaaaaaaaaa', 'Cherry-coloured Funk', 'Cocteau Twins'),
            // Named nowhere in the export: its ID alone.
            ('ddddddddddd', null, null),
          ],
        );
        expect(trip.first.album, 'Music Has the Right to Children');
        expect(reading.liked, 1);
        // The same history as a page is passed over for the JSON.
        expect(reading.unread, isEmpty);
      },
    );

    test(
      'a Takeout playlist with no video of YouTube Music’s is left '
      'out, and what was liked on all of YouTube keeps only the songs',
      () async {
        const head = 'Video ID,Playlist Video Creation Timestamp\n';
        const when = ',2023-06-01T00:00:00+00:00\n';
        final reading = await readExport([
          _json('watch-history.json', const [
            {
              'header': 'YouTube Music',
              'title': 'Watched Cherry-coloured Funk',
              'titleUrl': 'https://music.youtube.com/watch?v=aaaaaaaaaaa',
              'subtitles': [
                {'name': 'Cocteau Twins - Topic', 'url': 'x'},
              ],
              'time': '2024-07-17T09:10:00Z',
            },
            {
              'header': 'YouTube',
              'title': 'Watched How to tile a bathroom',
              'titleUrl': 'https://www.youtube.com/watch?v=bbbbbbbbbbb',
              'subtitles': [
                {'name': 'Tiling', 'url': 'x'},
              ],
              'time': '2024-07-17T10:10:00Z',
            },
            {
              // A song, though watched on ordinary YouTube.
              'header': 'YouTube',
              'title': 'Watched Olson',
              'titleUrl': 'https://www.youtube.com/watch?v=ccccccccccc',
              'subtitles': [
                {'name': 'Boards of Canada - Topic', 'url': 'x'},
              ],
              'time': '2024-07-17T11:10:00Z',
            },
          ]),
          _text('How to-videos.csv', '${head}bbbbbbbbbbb$when'),
          _text(
            'Mixed-videos.csv',
            '${head}bbbbbbbbbbb${when}aaaaaaaaaaa$when',
          ),
          _text('Topic only-videos.csv', '${head}ccccccccccc$when'),
          _text(
            'Liked videos-videos.csv',
            '${head}bbbbbbbbbbb${when}aaaaaaaaaaa$when',
          ),
        ]);

        expect(
          {
            for (final list in reading.playlists)
              list.name: [for (final item in list.items) item.extId],
          },
          {
            // One of music is kept whole.
            'Mixed': ['bbbbbbbbbbb', 'aaaaaaaaaaa'],
            'Topic only': ['ccccccccccc'],
          },
        );
        final liked = reading.lists.singleWhere(
          (list) => list.kind == ImportedListKind.liked,
        );
        expect([for (final item in liked.items) item.extId], ['aaaaaaaaaaa']);
        expect([for (final unread in reading.unread) unread.name], ['How to']);
        expect(reading.unread.single.why, contains('YouTube Music'));
      },
    );

    test('with no history or library to tell music by, Takeout’s '
        'playlists are all kept', () async {
      final reading = await readExport([
        _text(
          'Anything-videos.csv',
          'Video ID,Playlist Video Creation Timestamp\n'
              'bbbbbbbbbbb,2023-06-01T00:00:00+00:00\n',
        ),
      ]);

      expect(reading.playlists.single.name, 'Anything');
      expect(reading.unread, isEmpty);
    });

    test('files of two services are read as the one most are from', () async {
      final reading = await readExportHere([
        _json('Streaming_History_Audio_2023_1.json', _extended),
        _json('YourLibrary.json', const {
          'tracks': [
            {'artist': 'Burial', 'track': 'Archangel'},
          ],
        }),
        _json('watch-history.json', const []),
      ]);

      expect(reading.service, ExportService.spotify);
      expect(reading.liked, 1);
      expect(reading.unread.single.name, 'watch-history.json');
      expect(reading.unread.single.why, contains('YouTube Music'));
    });

    test(
      'a file that is not what its name says is noted, not thrown over',
      () async {
        final reading = await readExportHere([
          _text('Streaming_History_Audio_2023_1.json', 'this is not JSON'),
          _json('Playlist1.json', const {'playlists': 7}),
          ChosenFile.bytes('broken.zip', const [1, 2, 3, 4]),
        ]);

        expect(reading.service, ExportService.spotify);
        expect(reading.isEmpty, isTrue);
        expect(
          [for (final file in reading.unread) file.name],
          ['broken.zip', 'Streaming_History_Audio_2023_1.json'],
        );
      },
    );

    test('files that are no export give nothing, and no service', () async {
      final reading = await readExportHere([
        _text('holiday.csv', 'day,place\n1,here\n'),
        _text('readme.txt', 'hello'),
      ]);

      expect(reading.service, isNull);
      expect(reading.isEmpty, isTrue);
      expect(reading.parts, isEmpty);
    });
  });
}
