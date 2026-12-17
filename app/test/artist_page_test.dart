// An artist's page: each of their releases plays from the button that
// comes up over its cover, as albums do elsewhere, and their popular songs
// name only who else is on them.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/track_row.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

const _radiohead = {
  'artist_id': radioheadArtistId,
  'musicbrainz_id': radioheadMusicbrainzId,
  'name': 'Radiohead',
};

Map<String, dynamic> _credit(
  Map<String, dynamic> artist, [
  String joinPhrase = '',
]) => {...artist, 'join_phrase': joinPhrase};

Map<String, dynamic> _someone(String id, String name) => {
  'artist_id': id,
  'musicbrainz_id': null,
  'name': name,
};

/// Makes up an album of songs each credited as given, with audio, and
/// returns their IDs in turn.
List<String> _songsCredited(
  FakeServer server,
  List<List<Map<String, dynamic>>> credits,
) {
  final id = 'made-up-${server.madeUpAlbums.length + 1}';
  server.madeUpAlbums[id] = {
    'id': id,
    'musicbrainz_id': null,
    'title': 'Collaborations',
    'kind': 'Album',
    'first_release_date': '2020',
    'artists': credits.first,
    'musicbrainz_release_id': null,
    'tracks': [
      for (final (index, credit) in credits.indexed)
        {
          'disc': 1,
          'position': index + 1,
          'id': '$id-song-${index + 1}',
          'musicbrainz_id': null,
          'title': 'Together ${index + 1}',
          'duration_ms': 180000,
          'artists': credit,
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
              'duration_ms': 180000,
              'size_bytes': 20000000,
            },
          ],
        },
    ],
  };
  return [for (var n = 1; n <= credits.length; n++) '$id-song-$n'];
}

Future<void> _openRadiohead(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tapOnText(find.textRange.ofSubstring('Radiohead').first);
  await tester.pumpAndSettle();
}

/// The page of The Long Band, whom MusicBrainz does not know.
Future<void> _openLongBand(WidgetTester tester) async {
  await scrollTo(tester, find.text('Long Player'));
  await tester.tap(find.text('Long Player'));
  await tester.pumpAndSettle();
  await tester.tapOnText(find.textRange.ofSubstring('The Long Band').first);
  await tester.pumpAndSettle();
}

/// Every release of the kind shown, as covers.
Future<void> _showAll(WidgetTester tester) async {
  await tester.tap(find.text('Show all'));
  await tester.pumpAndSettle();
}

/// A mouse, to point at covers with.
Future<TestGesture> _mouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  return mouse;
}

/// Points [mouse] at the cover titled [title], so that its play button
/// comes up.
Future<void> _pointAt(
  WidgetTester tester,
  TestGesture mouse,
  String title,
) async {
  final cover = find.ancestor(
    of: find.text(title),
    matching: find.byType(CoverTile),
  );
  await scrollTo(tester, cover);
  await mouse.moveTo(tester.getCenter(cover));
  await tester.pumpAndSettle();
}

/// Plays the release titled [title] from the button over its cover.
Future<void> _play(WidgetTester tester, TestGesture mouse, String title) async {
  await _pointAt(tester, mouse, title);
  await tester.tap(find.byTooltip('Play $title'));
  await tester.pumpAndSettle();
}

PlaybackState _playback(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
).read(playbackProvider);

/// The row of the song titled [title].
Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(TrackRow));

/// What the row of [title] says under it, if anything.
String? _secondLine(WidgetTester tester, String title) {
  final tile = tester.widget<ListTile>(
    find.descendant(of: _row(title), matching: find.byType(ListTile)),
  );
  final subtitle = tile.subtitle;
  if (subtitle == null) return null;
  final texts = find.descendant(
    of: find.byWidget(subtitle),
    matching: find.byType(RichText),
  );
  return tester.widget<RichText>(texts.first).text.toPlainText();
}

void main() {
  group('releases play from their cover', () {
    testWidgets("an album MusicBrainz lists, as the catalog has it", (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      final mouse = await _mouse(tester);
      await _openRadiohead(tester);
      await _showAll(tester);
      await _play(tester, mouse, 'OK Computer');

      expect(app.engine.queue, isNotEmpty);
      // From the first that has audio, without leaving the page.
      expect(_playback(tester).current?.track.id, paranoidAndroidTrackId);
      expect(find.text('Discography'), findsOneWidget);
    });

    testWidgets('one not in the catalog, streamed as its page plays it', (
      tester,
    ) async {
      final server = FakeServer()..streamingAvailable = true;
      await pumpApp(tester, desktop, server: server);
      final mouse = await _mouse(tester);
      await _openRadiohead(tester);
      await _showAll(tester);

      await _play(tester, mouse, 'Pablo Honey');

      expect(server.previews, [pabloHoneyMusicbrainzId]);
      expect(server.readyChecks, hasLength(1));
      final playback = _playback(tester);
      expect(playback.current?.track.title, 'You');
      expect(playback.queue.map((item) => item.track.title), contains('Creep'));
      expect(find.text('Discography'), findsOneWidget);
    });

    testWidgets('one not in the catalog has none where nothing streams', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      final mouse = await _mouse(tester);
      await _openRadiohead(tester);
      await _showAll(tester);

      await _pointAt(tester, mouse, 'Pablo Honey');
      expect(find.byTooltip('Play Pablo Honey'), findsNothing);
      await _pointAt(tester, mouse, 'OK Computer');
      expect(find.byTooltip('Play OK Computer'), findsOneWidget);
    });

    testWidgets('a single on a shelf, as albums are', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      await pumpApp(tester, desktop, server: server);
      final mouse = await _mouse(tester);
      await _openRadiohead(tester);
      await tapChip(tester, 'Singles and EPs');
      await tester.pumpAndSettle();

      await _pointAt(tester, mouse, 'Man of War');

      expect(find.byTooltip('Play Man of War'), findsOneWidget);
    });

    testWidgets('a release from YouTube Music, streamed as its page plays it', (
      tester,
    ) async {
      final server = FakeServer()
        ..streamingAvailable = true
        ..musicBrainzListsNothing = true
        ..onYoutubeMusic[radioheadArtistId] = {
          'page': 'https://music.youtube.com/channel/UCq19-LqvG35A-30oyAiPiqA',
          'picture': null,
          'releases': [
            {
              'link': 'https://music.youtube.com/browse/MPREb_astoria00001',
              'title': 'Live at the Astoria',
              'artist': 'Radiohead',
              'kind': 'Album',
              'year': '1994',
              'picture': null,
              'catalog_id': null,
            },
            {
              'link': 'https://music.youtube.com/browse/MPREb_oknotok0001',
              'title': 'OKNOTOK',
              'artist': 'Radiohead',
              'kind': 'Album',
              'year': '2017',
              'picture': null,
              'catalog_id': okComputerAlbumId,
            },
          ],
        };
      await pumpApp(tester, desktop, server: server);
      final mouse = await _mouse(tester);
      await _openRadiohead(tester);

      await _play(tester, mouse, 'Live at the Astoria');

      // Read, not added: the song comes into the catalog as it plays.
      expect(server.linksAdded, isEmpty);
      expect(server.linksListened.map((song) => song['source']), [
        'qj9kRCH6VY0',
      ]);
      expect(_playback(tester).current?.track.id, paranoidAndroidTrackId);
      expect(_playback(tester).queue, hasLength(1));

      // One the catalog has plays as the catalog has it: from its start,
      // as what has no audio streams here.
      await _play(tester, mouse, 'OKNOTOK');

      final playback = _playback(tester);
      expect(playback.current?.track.id, airbagTrackId);
      expect(
        playback.queue.map((item) => item.track.id),
        containsAllInOrder([airbagTrackId, paranoidAndroidTrackId]),
      );
    });

    testWidgets("an album of theirs in the library, where it is all there "
        'is of them', (tester) async {
      final server = FakeServer()..addLongAlbum(count: 3);
      await pumpApp(tester, desktop, server: server);
      final mouse = await _mouse(tester);
      await _openLongBand(tester);
      expect(find.text('In your library'), findsOneWidget);

      await _play(tester, mouse, 'Long Player');

      expect(_playback(tester).current?.track.title, 'Song 001');
      expect(find.text('In your library'), findsOneWidget);
    });
  });

  group('popular songs name only who else is on them', () {
    FakeServer withCollaborations() {
      final server = FakeServer();
      final songs = _songsCredited(server, [
        [
          _credit(_radiohead, ' feat. '),
          _credit(_someone('thom', 'Thom Yorke'), ' & '),
          _credit(_someone('jonny', 'Jonny Greenwood')),
        ],
        [_credit(_someone('bjork', 'Björk'), ' & '), _credit(_radiohead)],
        [
          _credit(_radiohead, ', '),
          _credit(_someone('a', 'Ann'), ', '),
          _credit(_someone('b', 'Bea'), ' & '),
          _credit(_someone('c', 'Cy')),
        ],
      ]);
      server
        ..playCounts[songs[0]] = 5
        ..playCounts[songs[1]] = 4
        ..playCounts[songs[2]] = 3
        ..playCounts[paranoidAndroidTrackId] = 2;
      return server;
    }

    for (final (name, size) in [
      ('on a desktop', desktop),
      ('on a phone', phone),
    ]) {
      testWidgets(name, (tester) async {
        await pumpApp(tester, size, server: withCollaborations());
        await _openRadiohead(tester);
        expect(find.text('Popular here'), findsOneWidget);

        expect(
          _secondLine(tester, 'Together 1'),
          'ft. Thom Yorke & Jonny Greenwood',
        );
        expect(_secondLine(tester, 'Together 2'), 'ft. Björk');
        expect(_secondLine(tester, 'Together 3'), 'ft. Ann, Bea & Cy');
        // Theirs alone: nothing under it. On a phone it is under the
        // screen's foot, past the room the header keeps for their plays.
        await scrollTo(tester, find.text('Paranoid Android'));
        expect(_secondLine(tester, 'Paranoid Android'), isNull);
        expect(
          find.descendant(
            of: _row('Paranoid Android'),
            matching: find.textContaining('Radiohead', findRichText: true),
          ),
          findsNothing,
        );
        // On a wide screen the album keeps its column.
        expect(
          find.descendant(
            of: _row('Paranoid Android'),
            matching: find.textContaining('OK Computer', findRichText: true),
          ),
          size == desktop ? findsOneWidget : findsNothing,
        );
      });
    }

    testWidgets('each named leads to their page', (tester) async {
      final app = await pumpApp(tester, desktop, server: withCollaborations());
      await _openRadiohead(tester);

      await tester.tapOnText(find.textRange.ofSubstring('Björk'));
      await tester.pumpAndSettle();

      expect(app.server.youtubeMusicArtists, contains('bjork'));
      expect(find.text('Björk'), findsWidgets);
    });

    testWidgets('on a page from YouTube Music too', (tester) async {
      final server = FakeServer();
      final album = server.addLongAlbum(count: 3);
      final tracks = server.madeUpAlbums[album]!['tracks'] as List<dynamic>;
      (tracks[0] as Map<String, dynamic>)['artists'] = [
        _credit(_someone('long-band', 'The Long Band'), ' with '),
        _credit(_someone('guest', 'A Guest')),
      ];
      server
        ..playCounts['$album-song-1'] = 3
        ..playCounts['$album-song-2'] = 2
        ..onYoutubeMusic['long-band'] = {
          'name': 'The Long Band',
          'page': 'https://music.youtube.com/channel/UCwq4KnUVZ3SR2NHaZ8GShDA',
          'picture': null,
          'releases': [
            {
              'link': 'https://music.youtube.com/browse/MPREb_lift00000001',
              'title': 'Lift',
              'artist': 'The Long Band',
              'kind': 'Single',
              'year': '2017',
              'picture': null,
              'catalog_id': null,
            },
          ],
        };
      await pumpApp(tester, desktop, server: server);
      await _openLongBand(tester);
      expect(find.text('Popular here'), findsOneWidget);

      expect(_secondLine(tester, 'Song 001'), 'ft. A Guest');
      expect(_secondLine(tester, 'Song 002'), isNull);
    });
  });
}
