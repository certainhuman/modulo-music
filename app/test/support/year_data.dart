import 'fakes.dart';
import 'listening_data.dart';

/// An album the catalog has not, known to MusicBrainz: its cover is found
/// by its release group.
const dummyReleaseGroup = 'year-dummy-release-group';

/// Artists new in the made-up year, by the IDs their pictures go by.
const talkTalkMusicbrainzId = 'year-talk-talk';
const nickDrakeMusicbrainzId = 'year-nick-drake';

const _hour = 3600000;

Map<String, dynamic> _artist(
  int plays,
  String name, {
  String? artistId,
  String? musicbrainzId,
}) => {
  'plays': plays,
  'name': name,
  'artist_id': artistId,
  'musicbrainz_id': musicbrainzId,
};

Map<String, dynamic> _inRainbows(int plays) =>
    heardAlbum(plays, 'In Rainbows', 'Radiohead', albumId: inRainbowsAlbumId);
Map<String, dynamic> _boards(int plays) => heardAlbum(
  plays,
  'Music Has the Right to Children',
  'Boards of Canada',
  albumId: boardsAlbumId,
);
Map<String, dynamic> _heaven(int plays) => heardAlbum(
  plays,
  'Heaven or Las Vegas',
  'Cocteau Twins',
  albumId: heavenAlbumId,
);
Map<String, dynamic> _untrue(int plays) =>
    heardAlbum(plays, 'Untrue', 'Burial', albumId: untrueAlbumId);
Map<String, dynamic> _souvlaki(int plays) =>
    heardAlbum(plays, 'Souvlaki', 'Slowdive', albumId: souvlakiAlbumId);
Map<String, dynamic> _okComputer(int plays) =>
    heardAlbum(plays, 'OK Computer', 'Radiohead', albumId: okComputerAlbumId);

/// Known by its release group alone.
Map<String, dynamic> _dummy(int plays) => {
  ...heardAlbum(plays, 'Dummy', 'Portishead'),
  'release_group': dummyReleaseGroup,
};

/// Known by nothing but its name.
Map<String, dynamic> _discovery(int plays) =>
    heardAlbum(plays, 'Discovery', 'Daft Punk');

/// The first day of [year], which runs from 1 December to 30 November,
/// and the day after its last.
DateTime _start(int year) => DateTime.utc(year - 1, 12);
DateTime _end(int year) => DateTime.utc(year, 12);

/// A digit for each day of [year], from its 1 December: music on all but
/// 47 of them, every day from 3 May to 5 July, and most of all on 17 July.
String _calendar(int year) {
  final first = _start(year);
  final days = _end(year).difference(first).inDays;
  final runFrom = DateTime.utc(year, 5, 3).difference(first).inDays;
  final runTo = DateTime.utc(year, 7, 5).difference(first).inDays;
  final biggest = DateTime.utc(year, 7, 17).difference(first).inDays;
  final digits = StringBuffer();
  var silent = 0;
  for (var day = 0; day < days; day++) {
    final inRun = day >= runFrom && day <= runTo;
    if (!inRun && day != biggest && day % 6 == 4 && silent < days - 318) {
      silent++;
      digits.write(0);
    } else if (day == biggest) {
      digits.write(4);
    } else {
      digits.write(1 + (day * 7 + day ~/ 3) % 3);
    }
  }
  return digits.toString();
}

/// Gives [server] a year to look back at, with the figures the mockups of
/// the story show: 612 hours over 318 days, "Weird Fishes / Arpeggi" 147
/// times, Radiohead first of five artists, and every card's worth of the
/// rest. It runs from 1 December of the year before to 30 November, and
/// its months are sent in that order, December first. Its albums are those of [addHeardAlbums], which it adds if they
/// are not there, one known by its release group alone, and one by name.
void giveYear(FakeServer server, {int year = 2027, bool seen = false}) {
  if (!server.madeUpAlbums.containsKey(inRainbowsAlbumId)) {
    addHeardAlbums(server);
  }
  int at(int month, int day, [int hour = 0, int minute = 0]) =>
      DateTime.utc(year, month, day, hour, minute).millisecondsSinceEpoch;
  final top = [
    heardSong(server, 147, trackId: weirdFishesTrackId),
    heardSong(server, 121, trackId: '$boardsAlbumId-song-1'),
    heardSong(server, 113, trackId: '$heavenAlbumId-song-1'),
    heardSong(server, 104, trackId: '$untrueAlbumId-song-1'),
    heardSong(server, 98, trackId: '$souvlakiAlbumId-song-1'),
  ];
  final slowdive = _artist(318, 'Slowdive', artistId: 'heard-slowdive');
  // December, then January to November.
  const monthHours = [56, 38, 44, 52, 47, 41, 58, 63, 49, 55, 61, 48];
  final monthAlbums = [
    _souvlaki(81),
    _inRainbows(96),
    _untrue(88),
    _boards(104),
    _okComputer(71),
    _dummy(64),
    _discovery(92),
    _heaven(118),
    _souvlaki(92),
    _inRainbows(84),
    _untrue(90),
    _boards(77),
  ];
  server.years[year] = {
    'year': year,
    'total': {
      'listened_ms': 612 * _hour,
      'estimated': false,
      'plays': 9480,
      'songs': 2140,
      'artists': 412,
      'days': 318,
      'days_in_year': _end(year).difference(_start(year)).inDays,
    },
    'calendar': _calendar(year),
    'streak': {'days': 64, 'from': '$year-05-03', 'to': '$year-07-05'},
    'top_song': {
      'song': top.first,
      // In the year's first month, the December before its January.
      'first_played': DateTime.utc(
        year - 1,
        12,
        9,
        20,
        14,
      ).millisecondsSinceEpoch,
      'months': [9, 6, 9, 12, 10, 8, 11, 14, 12, 31, 15, 10],
      'peak_month': 9,
    },
    'songs': top,
    'artists': [
      {
        ..._artist(
          1012,
          'Radiohead',
          artistId: radioheadArtistId,
          musicbrainzId: radioheadMusicbrainzId,
        ),
        'listened_ms': 71 * _hour,
      },
      {
        ..._artist(640, 'Boards of Canada', artistId: 'heard-boards-of-canada'),
        'listened_ms': 44 * _hour,
      },
      {
        ..._artist(462, 'Cocteau Twins', artistId: 'heard-cocteau-twins'),
        'listened_ms': 29 * _hour,
      },
      {
        ..._artist(402, 'Burial', artistId: 'heard-burial'),
        'listened_ms': 31 * _hour,
      },
      {...slowdive, 'listened_ms': 25 * _hour},
    ],
    'albums': [
      _inRainbows(486),
      _boards(402),
      _heaven(371),
      _untrue(366),
      _souvlaki(304),
    ],
    'top_album_through': 31,
    'months': [
      for (final (index, hours) in monthHours.indexed)
        {'listened_ms': hours * _hour, 'album': monthAlbums[index]},
    ],
    'clock': [
      22, 12, 5, 2, 1, 2, 6, 18, 34, 41, 38, 36, 40, 44, 39, 37, 42, 48, 55, //
      61, 72, 88, 100, 58,
    ],
    'weekdays': [
      for (final hours in const [74, 70, 78, 81, 88, 96, 125]) hours * _hour,
    ],
    'biggest_day': {
      'day': '$year-07-17',
      'listened_ms': 9 * _hour + 42 * 60000,
      'plays': 148,
      'first': {'title': 'Cherry-coloured Funk', 'at': at(7, 17, 9, 10)},
      'last': {'title': 'Olson', 'at': at(7, 18, 1, 25)},
      'blocks': [
        {'from_min': 550, 'to_min': 690, 'album': _heaven(34)},
        {'from_min': 714, 'to_min': 774, 'album': _discovery(14)},
        {'from_min': 816, 'to_min': 960, 'album': _souvlaki(30)},
        {'from_min': 984, 'to_min': 1056, 'album': _heaven(16)},
        {'from_min': 1140, 'to_min': 1230, 'album': _souvlaki(13)},
        {'from_min': 1260, 'to_min': 1386, 'album': _heaven(19)},
        {'from_min': 1416, 'to_min': 1525, 'album': _boards(22)},
      ],
      'albums': [_heaven(69), _souvlaki(43), _boards(22)],
    },
    'new': {
      'artists': 87,
      'songs': 640,
      'stuck': {
        'artist': slowdive,
        'first_played': at(7, 2, 18, 30),
        'months': [0, 0, 0, 0, 0, 0, 0, 92, 78, 61, 48, 39],
      },
      'also': [
        _artist(96, 'Talk Talk', musicbrainzId: talkTalkMusicbrainzId),
        _artist(81, 'Nick Drake', musicbrainzId: nickDrakeMusicbrainzId),
        _artist(77, 'Fiona Apple'),
        _artist(64, 'Joni Mitchell'),
      ],
    },
    'how': {
      'sources': [
        {'source': 'album', 'share': 54},
        {'source': 'playlist', 'share': 21},
        {'source': 'radio', 'share': 14},
        {'source': 'favorites', 'share': 11},
      ],
      'platforms': [
        {'platform': 'phone', 'share': 58},
        {'platform': 'computer', 'share': 39},
        {'platform': 'web', 'share': 3},
      ],
      'party_ms': 14 * _hour,
    },
    'playlist': {'songs': 50, 'duration_ms': 12480000, 'playlist_id': null},
  };
  server.yearSongs[year] = [
    for (final song in top)
      (song['track'] as Map<String, dynamic>)['id'] as String,
  ];
  if (seen) server.yearsSeen.add(year);
}

/// Gives [server] a year with little to tell, as one brought in from a
/// service that keeps little: how long, as a guess, and whom. No song, no
/// album, no day, nothing new and nothing of how. Three cards.
void giveThinYear(FakeServer server, {int year = 2026, bool seen = false}) {
  final days = _end(year).difference(_start(year)).inDays;
  // Three weeks of its last month, November.
  final from = DateTime.utc(year, 11, 3).difference(_start(year)).inDays;
  server.years[year] = {
    'year': year,
    'total': {
      'listened_ms': 40 * _hour,
      'estimated': true,
      'plays': 640,
      'songs': 310,
      'artists': 94,
      'days': 21,
      'days_in_year': days,
    },
    'calendar': [
      for (var day = 0; day < days; day++)
        day >= from && day < from + 21 ? 2 : 0,
    ].join(),
    'streak': null,
    'top_song': null,
    'songs': <dynamic>[],
    'artists': [
      {..._artist(118, 'Portishead'), 'listened_ms': 12 * _hour},
      {..._artist(64, 'Daft Punk'), 'listened_ms': 5 * _hour},
    ],
    'albums': <dynamic>[],
    'top_album_through': null,
    'months': [
      for (var month = 0; month < 12; month++)
        {'listened_ms': month == 11 ? 40 * _hour : 0, 'album': null},
    ],
    'clock': List.filled(24, 0),
    'weekdays': List.filled(7, 0),
    'biggest_day': null,
    'new': null,
    'how': null,
    'playlist': {'songs': 0, 'duration_ms': 0, 'playlist_id': null},
  };
  if (seen) server.yearsSeen.add(year);
}
