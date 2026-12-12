import 'dart:convert';

import 'fakes.dart';

/// Albums made up for the tests of what was listened to, by ID.
const inRainbowsAlbumId = 'heard-in-rainbows';
const souvlakiAlbumId = 'heard-souvlaki';
const heavenAlbumId = 'heard-heaven';
const boardsAlbumId = 'heard-boards';
const untrueAlbumId = 'heard-untrue';

/// "Weird Fishes / Arpeggi", the song of "In Rainbows" played most.
const weirdFishesTrackId = '$inRainbowsAlbumId-song-4';
const reckonerTrackId = '$inRainbowsAlbumId-song-7';

/// How often each song of "In Rainbows" was played, in album order: 318
/// plays in all. "Videotape", the last, never.
const inRainbowsPlays = [29, 24, 33, 92, 31, 18, 41, 22, 28, 0];

Map<String, dynamic> _credit(String id, String? musicbrainzId, String name) => {
  'artist_id': id,
  'musicbrainz_id': musicbrainzId,
  'name': name,
  'join_phrase': '',
};

final _radiohead = _credit(
  radioheadArtistId,
  radioheadMusicbrainzId,
  'Radiohead',
);

/// Makes up an album with audio, and puts it in the administrator's
/// library. Its songs are `<id>-song-1` on.
void _album(
  FakeServer server,
  String id,
  String title,
  Map<String, dynamic> artist,
  String year,
  List<(String, int)> songs,
) {
  server.madeUpAlbums[id] = {
    'id': id,
    'musicbrainz_id': null,
    'title': title,
    'kind': 'Album',
    'first_release_date': year,
    'artists': [artist],
    'musicbrainz_release_id': null,
    'tracks': [
      for (final (index, (name, seconds)) in songs.indexed)
        {
          'disc': 1,
          'position': index + 1,
          'id': '$id-song-${index + 1}',
          'musicbrainz_id': null,
          'title': name,
          'duration_ms': seconds * 1000,
          'artists': [artist],
          'renditions': [
            {
              'id': '$id-audio-${index + 1}',
              'provider': 'local',
              'codec': 'flac',
              'lossless': true,
              'bitrate_kbps': 900,
              'sample_rate_hz': 44100,
              'bit_depth': 16,
              'channels': 2,
              'duration_ms': seconds * 1000,
              'size_bytes': 20000000,
            },
          ],
        },
    ],
  };
  server.libraryOf('admin').insert(0, (id, 5000 + server.madeUpAlbums.length));
}

/// Gives [server] five more albums, all in the administrator's library:
/// "In Rainbows" by Radiohead, and one each by four others.
void addHeardAlbums(FakeServer server) {
  _album(
    server,
    untrueAlbumId,
    'Untrue',
    _credit('heard-burial', null, 'Burial'),
    '2007',
    const [('Archangel', 238), ('Near Dark', 234), ('Ghost Hardware', 293)],
  );
  _album(
    server,
    boardsAlbumId,
    'Music Has the Right to Children',
    _credit('heard-boards-of-canada', null, 'Boards of Canada'),
    '1998',
    const [('Roygbiv', 151), ('Olson', 91), ('Aquarius', 358)],
  );
  _album(
    server,
    heavenAlbumId,
    'Heaven or Las Vegas',
    _credit('heard-cocteau-twins', null, 'Cocteau Twins'),
    '1990',
    const [
      ('Cherry-coloured Funk', 192),
      ('Iceblink Luck', 198),
      ('Heaven or Las Vegas', 298),
    ],
  );
  _album(
    server,
    souvlakiAlbumId,
    'Souvlaki',
    _credit('heard-slowdive', null, 'Slowdive'),
    '1993',
    const [
      ('Alison', 231),
      ('Machine Gun', 268),
      ('Sing', 289),
      ('Souvlaki Space Station', 359),
      ('When the Sun Hits', 287),
    ],
  );
  _album(server, inRainbowsAlbumId, 'In Rainbows', _radiohead, '2007', const [
    ('15 Step', 238),
    ('Bodysnatchers', 242),
    ('Nude', 255),
    ('Weird Fishes / Arpeggi', 318),
    ('All I Need', 229),
    ('Faust Arp', 130),
    ('Reckoner', 290),
    ('House of Cards', 328),
    ('Jigsaw Falling into Place', 249),
    ('Videotape', 280),
  ]);
}

/// Reports [count] plays of a track to [server], the first at [first] and
/// the last at [last], the rest between.
void addPlays(
  FakeServer server,
  String trackId,
  int count, {
  required DateTime first,
  required DateTime last,
}) {
  final from = first.millisecondsSinceEpoch;
  final to = last.millisecondsSinceEpoch;
  for (var play = 0; play < count; play++) {
    server.plays.add({
      'track_id': trackId,
      'played_at': count == 1
          ? to
          : from + ((to - from) * play / (count - 1)).round(),
    });
  }
}

/// Plays "In Rainbows" as [inRainbowsPlays] has it: first on [first], last
/// on [last], its most played song at both ends.
void playInRainbows(
  FakeServer server, {
  required DateTime first,
  required DateTime last,
}) {
  for (final (index, count) in inRainbowsPlays.indexed) {
    if (count == 0) continue;
    final most = index == 3;
    addPlays(
      server,
      '$inRainbowsAlbumId-song-${index + 1}',
      count,
      // The others within, so the album's first and last are that song's.
      first: most ? first : first.add(const Duration(days: 1)),
      last: most ? last : last.subtract(const Duration(days: 1)),
    );
  }
}

/// How often each song of "OK Computer" was played, in album order: 334
/// plays in all, "Let Down" the most, and "Fitter Happier" never.
const okComputerPlays = [30, 30, 29, 30, 38, 30, 0, 29, 29, 30, 30, 29];

/// Plays "OK Computer" as [okComputerPlays] has it, between [first] and
/// [last]. With [playInRainbows], Radiohead has 652 plays.
void playOkComputer(
  FakeServer server, {
  required DateTime first,
  required DateTime last,
}) {
  final album =
      jsonDecode(fixture('album_ok_computer.json')) as Map<String, dynamic>;
  final tracks = (album['tracks'] as List<dynamic>)
      .cast<Map<String, dynamic>>();
  for (final (index, count) in okComputerPlays.indexed) {
    if (count == 0) continue;
    addPlays(
      server,
      tracks[index]['id'] as String,
      count,
      first: first,
      last: last,
    );
  }
}

String _day(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}-'
    '${day.month.toString().padLeft(2, '0')}-'
    '${day.day.toString().padLeft(2, '0')}';

/// A song among those most played, as the server says it: one of the
/// catalog's by its track's ID, or with none only its name.
Map<String, dynamic> heardSong(
  FakeServer server,
  int plays, {
  String? trackId,
  String? title,
  String? artist,
}) {
  final listed = trackId == null ? null : server.listedJson(trackId);
  return {
    'plays': plays,
    'title': title ?? listed!['title'],
    'artist':
        artist ??
        ((listed!['artists'] as List<dynamic>).first
            as Map<String, dynamic>)['name'],
    'track': listed,
    'recording': null,
  };
}

/// An album among those most played, as the server says it.
Map<String, dynamic> heardAlbum(
  int plays,
  String title,
  String artist, {
  String? albumId,
}) => {
  'plays': plays,
  'title': title,
  'artist': artist,
  'album_id': albumId,
  'release_group': null,
};

Map<String, dynamic> _souvlaki(int plays) =>
    heardAlbum(plays, 'Souvlaki', 'Slowdive', albumId: souvlakiAlbumId);
Map<String, dynamic> _heaven(int plays) => heardAlbum(
  plays,
  'Heaven or Las Vegas',
  'Cocteau Twins',
  albumId: heavenAlbumId,
);
Map<String, dynamic> _boards(int plays) => heardAlbum(
  plays,
  'Music Has the Right to Children',
  'Boards of Canada',
  albumId: boardsAlbumId,
);
Map<String, dynamic> _rainbows(int plays) =>
    heardAlbum(plays, 'In Rainbows', 'Radiohead', albumId: inRainbowsAlbumId);
Map<String, dynamic> _untrue(int plays) =>
    heardAlbum(plays, 'Untrue', 'Burial', albumId: untrueAlbumId);

/// The most played of a window: ten songs, the fifth one the catalog has
/// not got; five artists, the last unknown to the catalog; six albums, the
/// last unknown to it too.
Map<String, dynamic> _tops(FakeServer server) => {
  'songs_top': [
    heardSong(server, 31, trackId: '$souvlakiAlbumId-song-1'),
    heardSong(server, 27, trackId: '$souvlakiAlbumId-song-5'),
    heardSong(server, 22, trackId: '$heavenAlbumId-song-1'),
    heardSong(server, 18, trackId: '$boardsAlbumId-song-1'),
    heardSong(server, 17, title: 'Teardrop', artist: 'Massive Attack'),
    heardSong(server, 14, trackId: weirdFishesTrackId),
    heardSong(server, 13, trackId: '$heavenAlbumId-song-2'),
    heardSong(server, 11, trackId: '$untrueAlbumId-song-1'),
    heardSong(server, 9, trackId: '$souvlakiAlbumId-song-4'),
    heardSong(server, 8, trackId: reckonerTrackId),
  ],
  'artists_top': [
    {
      'plays': 131,
      'name': 'Slowdive',
      'artist_id': 'heard-slowdive',
      'musicbrainz_id': null,
    },
    {
      'plays': 88,
      'name': 'Cocteau Twins',
      'artist_id': 'heard-cocteau-twins',
      'musicbrainz_id': null,
    },
    {
      'plays': 52,
      'name': 'Boards of Canada',
      'artist_id': 'heard-boards-of-canada',
      'musicbrainz_id': null,
    },
    {
      'plays': 41,
      'name': 'Radiohead',
      'artist_id': radioheadArtistId,
      'musicbrainz_id': radioheadMusicbrainzId,
    },
    {
      'plays': 17,
      'name': 'Massive Attack',
      'artist_id': null,
      'musicbrainz_id': null,
    },
  ],
  'albums_top': [
    _souvlaki(131),
    _heaven(88),
    _boards(52),
    _rainbows(41),
    _untrue(33),
    heardAlbum(17, 'Mezzanine', 'Massive Attack'),
  ],
};

/// How long was listened on each of 28 days, in minutes, oldest first:
/// two of them not at all.
const _dayMinutes = [
  62, 118, 41, 96, 150, 132, 74, //
  0, 88, 35, 124, 210, 171, 60, //
  93, 47, 0, 138, 82, 190, 143, //
  66, 104, 29, 77, 186, 162, 128,
];

/// How long was listened in each of 26 weeks, in hours, oldest first.
const _weekHours = [
  9, 12, 7, 14, 11, 16, 0, 13, 10, 15, 12, 18, 9, //
  11, 14, 8, 17, 13, 10, 12, 15, 11, 14, 9, 13, 12,
];

/// Gives [server] what the Listening page shows of the four weeks ending
/// on [today]: 48 hours over 28 days, each day's bar in the color of one
/// of the albums [addHeardAlbums] made up, which must have been added.
/// The day two before [today] is opened to "3 h 6 min · 44 songs" over
/// four albums; a day asked for otherwise has nothing in it.
void giveFourWeeks(
  FakeServer server,
  DateTime today, {
  bool estimated = false,
}) {
  final start = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).subtract(const Duration(days: 27));
  final albums = [_souvlaki, _heaven, _boards, _rainbows, _untrue];
  server.listeningWindows['4w'] = {
    'window': '4w',
    'from': _day(start),
    'to': _day(start.add(const Duration(days: 27))),
    'listened_ms': 48 * 3600000,
    'estimated': estimated,
    'songs': 412,
    'artists': 58,
    'bars': [
      for (final (index, minutes) in _dayMinutes.indexed)
        {
          'from': _day(start.add(Duration(days: index))),
          'days': 1,
          'listened_ms': minutes * 60000,
          'plays': minutes ~/ 4,
          'album': minutes == 0
              ? null
              : albums[(index * 3 + index ~/ 4) % albums.length](minutes ~/ 8),
        },
    ],
    ..._tops(server),
  };
  final chosen = start.add(const Duration(days: 25));
  server.listeningSpans['${_day(chosen)}/1'] = {
    'from': _day(chosen),
    'days': 1,
    'listened_ms': 186 * 60000,
    'estimated': estimated,
    'plays': 44,
    'albums': [_souvlaki(24), _heaven(11), _boards(6), _rainbows(3)],
  };
}

/// Gives [server] what the Listening page shows of the six months ending
/// on [today]: 26 weeks, the last of them ending today, and that week
/// opened to "13 h 5 min · 212 songs" over three albums.
void giveSixMonths(FakeServer server, DateTime today) {
  final last = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).subtract(const Duration(days: 6));
  final albums = [_rainbows, _souvlaki, _untrue, _heaven, _boards];
  server.listeningWindows['6m'] = {
    'window': '6m',
    'from': _day(last.subtract(const Duration(days: 25 * 7))),
    'to': _day(last.add(const Duration(days: 6))),
    'listened_ms': 305 * 3600000,
    'estimated': false,
    'songs': 1840,
    'artists': 236,
    'bars': [
      for (final (index, hours) in _weekHours.indexed)
        {
          'from': _day(last.subtract(Duration(days: (25 - index) * 7))),
          'days': 7,
          'listened_ms': hours * 3600000,
          'plays': hours * 16,
          'album': hours == 0
              ? null
              : albums[(index * 2 + index ~/ 3) % albums.length](hours * 5),
        },
    ],
    ..._tops(server),
  };
  server.listeningSpans['${_day(last)}/7'] = {
    'from': _day(last),
    'days': 7,
    'listened_ms': 785 * 60000,
    'estimated': false,
    'plays': 212,
    'albums': [_souvlaki(74), _rainbows(41), _heaven(38)],
  };
}
