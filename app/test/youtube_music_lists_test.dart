// What YouTube Music has besides songs: albums MusicBrainz lacks or names
// otherwise, and playlists, on their own tab.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/search/youtube_music_lists.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

const _soundtrackLink = 'https://music.youtube.com/browse/MPREb_8w6768D59yo';
const _playlistLink =
    'https://music.youtube.com/playlist?list=PLhOoH-JuJwpYbUXFOK55PsIYGDrrkhr2C';

const _soundtrack = {
  'link': _soundtrackLink,
  'title': 'The Wind Rises Soundtrack',
  'artist': 'Joe Hisaishi',
  'kind': 'Album',
  'year': '2013',
  'picture': null,
};

const _favourites = {
  'link': _playlistLink,
  'title': 'Wind Rises favourites',
  'owner': 'Denver Pascua',
  'featured': false,
  'songs': null,
  'views': 36000,
  'picture': null,
};

/// A page's songs as the server reads them: two, which the fake brings in
/// as Airbag and Paranoid Android.
Map<String, dynamic> _page(String title, String artist) => {
  'url': 'https://www.youtube.com/playlist?list=x',
  'title': title,
  'artist': artist,
  'kind': 'Album',
  'year': null,
  'picture': null,
  'tracks': [
    {
      'position': 1,
      'title': 'A Journey (A Dream of Flight)',
      'artist': 'Joe Hisaishi',
      'duration_ms': 176000,
      'source': 'RaZnFWM-C60',
      'picture': null,
    },
    {
      'position': 2,
      'title': 'A Shooting Star',
      'artist': 'Someone Else',
      'duration_ms': 98000,
      'source': 'qj9kRCH6VY0',
      'picture': 'https://i.ytimg.com/vi/qj9kRCH6VY0/hqdefault.jpg',
    },
  ],
};

Future<void> _searchFor(WidgetTester tester, String text) async {
  await tester.tap(inNavigation('Search'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), text);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

Future<void> _show(WidgetTester tester, String kind) async {
  await tester.tap(chip(kind));
  await tester.pumpAndSettle();
}

PlaybackState _playback(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
).read(playbackProvider);

void main() {
  test('counts are written as YouTube writes them', () {
    expect(formatCount(950), '950');
    expect(formatCount(1000), '1K');
    expect(formatCount(1300), '1.3K');
    expect(formatCount(36000), '36K');
    expect(formatCount(2100000), '2.1M');
  });

  group('albums from YouTube Music', () {
    testWidgets('are offered under MusicBrainz\'s, and open to their songs, '
        'which play', (tester) async {
      final server = FakeServer()
        ..streamingAvailable = true
        ..nothingFound = true
        ..youtubeMusicAlbums = [_soundtrack]
        ..linkPreview = _page('The Wind Rises Soundtrack', 'Joe Hisaishi');
      await pumpApp(tester, desktop, server: server);
      await _searchFor(tester, 'the wind rises');
      await _show(tester, 'Albums');

      expect(find.text('From YouTube Music'), findsOneWidget);
      expect(find.text('Joe Hisaishi · 2013 · Album'), findsOneWidget);

      await tester.tap(find.text('The Wind Rises Soundtrack'));
      await tester.pumpAndSettle();

      expect(find.text('Album · YouTube Music'), findsOneWidget);
      expect(
        find.textContaining(
          'Joe Hisaishi · 2013 · 2 songs',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(find.text('A Journey (A Dream of Flight)'), findsOneWidget);
      // An artist other than the album's is said.
      expect(find.text('Someone Else'), findsOneWidget);
      expect(find.byTooltip('Add to your library'), findsOneWidget);

      await tester.tap(find.text('A Shooting Star'));
      await tester.pumpAndSettle();

      // Nothing is added to play it: each song comes into the catalog as
      // it starts, the one tapped now, the one before it only if it plays.
      expect(server.linksAdded, isEmpty);
      expect(server.linksListened, [
        {
          'page': 'https://www.youtube.com/playlist?list=x',
          'source': 'qj9kRCH6VY0',
        },
      ]);
      final playback = _playback(tester);
      expect(playback.queue.map((item) => item.track.id), [
        'link:RaZnFWM-C60',
        paranoidAndroidTrackId,
      ]);
      expect(playback.current?.track.id, paranoidAndroidTrackId);
      // Until it is added, a song shows the album's cover, from the site.
      expect(playback.queue.first.albumTitle, 'The Wind Rises Soundtrack');
    });

    testWidgets('are added to the library by their +', (tester) async {
      final server = FakeServer()
        ..nothingFound = true
        ..youtubeMusicAlbums = [_soundtrack];
      await pumpApp(tester, desktop, server: server);
      await _searchFor(tester, 'the wind rises');
      await _show(tester, 'Albums');

      await tester.tap(
        find.byTooltip('Add "The Wind Rises Soundtrack" to your library'),
      );
      await tester.pumpAndSettle();

      expect(server.linksAdded, [
        {'url': _soundtrackLink, 'library': true},
      ]);
      expect(
        find.text('Added "The Wind Rises Soundtrack" to your library'),
        findsOneWidget,
      );
      expect(
        find.byTooltip('Open "The Wind Rises Soundtrack"'),
        findsOneWidget,
      );
    });

    testWidgets('are added from their page too', (tester) async {
      final server = FakeServer()
        ..nothingFound = true
        ..youtubeMusicAlbums = [_soundtrack]
        ..linkPreview = _page('The Wind Rises Soundtrack', 'Joe Hisaishi');
      await pumpApp(tester, desktop, server: server);
      await _searchFor(tester, 'the wind rises');
      await _show(tester, 'Albums');
      await tester.tap(find.text('The Wind Rises Soundtrack'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Add to your library'));
      await tester.pumpAndSettle();

      expect(server.linksAdded, [
        {'url': _soundtrackLink, 'library': true},
      ]);
      expect(find.text('Open'), findsWidgets);
      expect(find.byTooltip('Remove from your library'), findsOneWidget);
    });

    testWidgets('have a shelf of their own among everything found, which '
        'does not ask for playlists', (tester) async {
      final server = FakeServer()..youtubeMusicAlbums = [_soundtrack];
      await pumpApp(tester, desktop, server: server);
      await _searchFor(tester, 'the wind rises');

      await tester.dragUntilVisible(
        find.text('Albums on YouTube Music'),
        find.ancestor(
          of: find.text('Top result'),
          matching: find.byType(ListView),
        ),
        const Offset(0, -300),
      );

      expect(find.text('Albums on YouTube Music'), findsOneWidget);
      expect(
        server.searches.where((search) => search.startsWith('playlists')),
        isEmpty,
      );
    });
  });

  group('playlists from YouTube Music', () {
    testWidgets('have a tab of their own, and are saved as a playlist of '
        'the person\'s', (tester) async {
      final server = FakeServer()
        ..youtubeMusicPlaylists = [_favourites]
        ..linkPreview = _page('Wind Rises favourites', 'Denver Pascua');
      await pumpApp(tester, desktop, server: server);
      await _searchFor(tester, 'the wind rises');

      await _show(tester, 'Playlists');

      expect(server.searches, contains('playlists: the wind rises'));
      expect(find.text('Wind Rises favourites'), findsOneWidget);
      expect(find.text('Denver Pascua · 36K plays'), findsOneWidget);

      await tester.tap(
        find.byTooltip('Save "Wind Rises favourites" to your playlists'),
      );
      await tester.pumpAndSettle();

      expect(server.playlistLinks, [
        {'url': _playlistLink, 'save': true},
      ]);
      expect(
        find.text('Saved "Wind Rises favourites" to your playlists'),
        findsOneWidget,
      );
      // Once only: the row opens it now.
      expect(find.byTooltip('Open "Wind Rises favourites"'), findsOneWidget);
      final saved = server.playlists.single;
      expect(saved.name, 'Wind Rises favourites');
      expect(saved.trackIds, [airbagTrackId, paranoidAndroidTrackId]);
    });

    testWidgets('open to their songs, and play from the one tapped', (
      tester,
    ) async {
      final server = FakeServer()
        ..streamingAvailable = true
        ..youtubeMusicPlaylists = [_favourites]
        ..linkPreview = _page('Wind Rises favourites', 'Denver Pascua');
      await pumpApp(tester, desktop, server: server);
      await _searchFor(tester, 'the wind rises');
      await _show(tester, 'Playlists');

      await tester.tap(find.text('Wind Rises favourites'));
      await tester.pumpAndSettle();

      expect(find.text('Playlist · YouTube Music'), findsOneWidget);
      expect(
        find.textContaining('By Denver Pascua', findRichText: true),
        findsOneWidget,
      );
      expect(find.byTooltip('Save as playlist'), findsOneWidget);

      await tester.tap(find.text('A Shooting Star'));
      await tester.pumpAndSettle();

      // Played, not saved, and only the song that plays comes in.
      expect(server.playlistLinks, isEmpty);
      expect(server.linksListened.map((song) => song['source']), [
        'qj9kRCH6VY0',
      ]);
      expect(server.playlists, isEmpty);
      expect(_playback(tester).current?.track.id, paranoidAndroidTrackId);
    });

    testWidgets('say so when the server does not search YouTube Music', (
      tester,
    ) async {
      final server = FakeServer()..youtubeMusicOff = true;
      await pumpApp(tester, desktop, server: server);
      await _searchFor(tester, 'the wind rises');

      await _show(tester, 'Playlists');

      expect(
        find.textContaining('which this server does not search'),
        findsOneWidget,
      );
    });
  });
}
