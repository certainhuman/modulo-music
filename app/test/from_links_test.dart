// Music MusicBrainz does not have: YouTube Music's songs in a search, and
// adding from a link.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/search/from_links.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

const _demise = {
  'video_id': 'qj9kRCH6VY0',
  'title': 'DEMISE',
  'artist': 'bookworm',
  'album': 'A New Beginning',
  'duration_ms': 124000,
  'official': true,
  'picture': null,
};

/// The same, with its album's link, as YouTube Music gives it.
const _demiseOnItsAlbum = {
  ..._demise,
  'album_link': 'https://music.youtube.com/browse/MPREb_ZLw7oUkRWXD',
};

/// The row showing [text].
Finder _row(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(ListTile));

/// The heart in the row showing [text], whichever it says.
Finder _heartIn(String text) => find.descendant(
  of: _row(text),
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is IconButton &&
        (widget.tooltip == 'Add to favourites' ||
            widget.tooltip == 'Remove from favourites'),
  ),
);

Future<void> _openSearch(WidgetTester tester) async {
  await tester.tap(inNavigation('Search'));
  await tester.pumpAndSettle();
}

Future<void> _searchFor(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

PlaybackState _playback(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
).read(playbackProvider);

void main() {
  test('links to the music sites are told apart from words', () {
    expect(
      isMusicLink('https://music.youtube.com/watch?v=qj9kRCH6VY0'),
      isTrue,
    );
    expect(isMusicLink('https://c418.bandcamp.com/album/x'), isTrue);
    expect(isMusicLink('https://soundcloud.com/a/b'), isTrue);
    expect(isMusicLink('bookworm demise'), isFalse);
    expect(isMusicLink('https://example.com/song'), isFalse);
  });

  testWidgets('a search offers what YouTube Music has, and plays it', (
    tester,
  ) async {
    // Songs from YouTube Music stream from it until they are added.
    final server = FakeServer()
      ..streamingAvailable = true
      ..youtubeMusic = [_demise]
      ..nothingFound = true;
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);

    await _searchFor(tester, 'bookworm DEMISE');

    expect(find.text('From YouTube Music'), findsOneWidget);
    expect(find.text('DEMISE'), findsOneWidget);
    expect(find.text('bookworm · A New Beginning'), findsOneWidget);
    // Not "Nothing found": MusicBrainz's nothing is not all there is.
    expect(find.text('Nothing found'), findsNothing);

    await tester.tap(find.text('DEMISE'));
    await tester.pumpAndSettle();

    // Read, not added: the song comes into the catalog as it plays.
    expect(server.linksAdded, isEmpty);
    expect(server.linksListened, [
      {
        'page': 'https://www.youtube.com/watch?v=qj9kRCH6VY0',
        'source': 'qj9kRCH6VY0',
      },
    ]);
    expect(_playback(tester).current?.track.id, paranoidAndroidTrackId);
  });

  testWidgets('a song from YouTube Music is added to the library by its +', (
    tester,
  ) async {
    final server = FakeServer()
      ..youtubeMusic = [_demise]
      ..nothingFound = true;
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);
    await _searchFor(tester, 'bookworm DEMISE');

    await tester.tap(find.byTooltip('Add "DEMISE" to your library'));
    await tester.pumpAndSettle();

    expect(server.linksAdded, [
      {'url': 'https://music.youtube.com/watch?v=qj9kRCH6VY0', 'library': true},
    ]);
    expect(find.text('Added "DEMISE" to your library'), findsOneWidget);
    // The row says so now, and opens it.
    expect(find.byTooltip('Add "DEMISE" to your library'), findsNothing);
    expect(find.byTooltip('Open "DEMISE"'), findsOneWidget);
  });

  testWidgets('a song on an album plays with the rest of it, and shows as '
      'playing', (tester) async {
    // A server that reads YouTube Music streams from it too.
    final server = FakeServer()
      ..streamingAvailable = true
      ..youtubeMusic = [_demiseOnItsAlbum]
      ..nothingFound = true
      ..linkPreview = {
        'url': 'https://music.youtube.com/browse/MPREb_ZLw7oUkRWXD',
        'title': 'A New Beginning',
        'artist': 'bookworm',
        'kind': 'Album',
        'tracks': [
          {
            'position': 1,
            'title': 'Hollow',
            'artist': 'bookworm',
            'source': 'RaZnFWM-C60',
          },
          {
            'position': 2,
            'title': 'DEMISE',
            'artist': 'bookworm',
            'source': 'qj9kRCH6VY0',
          },
        ],
      };
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);
    await _searchFor(tester, 'bookworm DEMISE');

    await tester.tap(find.text('DEMISE'));
    await tester.pumpAndSettle();

    // The album was read, not added, and played from the song found,
    // which alone came into the catalog as it started.
    expect(server.linksAdded, isEmpty);
    expect(server.linksListened.map((song) => song['source']), ['qj9kRCH6VY0']);
    final playback = _playback(tester);
    expect(playback.queue.map((item) => item.track.id), [
      'link:RaZnFWM-C60',
      paranoidAndroidTrackId,
    ]);
    expect(playback.current?.track.id, paranoidAndroidTrackId);
    final row = tester.widget<TrackRow>(
      find.ancestor(of: find.text('DEMISE'), matching: find.byType(TrackRow)),
    );
    expect(row.current, isTrue);
  });

  testWidgets('a song on an album adds the album by its +', (tester) async {
    final server = FakeServer()
      ..youtubeMusic = [_demiseOnItsAlbum]
      ..nothingFound = true;
    server.librariesOf['admin'] = [(fixturesAlbumId, 2000)];
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);
    await _searchFor(tester, 'bookworm DEMISE');

    await tester.tap(find.byTooltip('Add "A New Beginning" to your library'));
    await tester.pumpAndSettle();

    expect(server.linksAdded, [
      {
        'url': 'https://music.youtube.com/browse/MPREb_ZLw7oUkRWXD',
        'library': true,
      },
    ]);
    expect(
      find.text('Added "A New Beginning" to your library'),
      findsOneWidget,
    );
    expect(find.byTooltip('Open "A New Beginning"'), findsOneWidget);
    expect(server.library, contains(okComputerAlbumId));
  });

  testWidgets('a song from YouTube Music can be a favourite before it is '
      'played', (tester) async {
    final server = FakeServer()
      ..youtubeMusic = [_demiseOnItsAlbum]
      ..nothingFound = true;
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);
    await _searchFor(tester, 'bookworm DEMISE');

    await tester.tap(_heartIn('DEMISE'));
    await tester.pumpAndSettle();

    // Brought in with its album, not into the library, then hearted.
    expect(server.linksAdded.single['library'], isFalse);
    expect(server.favourites, [paranoidAndroidTrackId]);
    expect(
      tester.widget<IconButton>(_heartIn('DEMISE')).tooltip,
      'Remove from favourites',
    );
  });

  testWidgets('a link pasted into Search is read and offered to add', (
    tester,
  ) async {
    final server = FakeServer();
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);

    await _searchFor(tester, 'https://www.youtube.com/watch?v=qj9kRCH6VY0');

    expect(find.text('From this link'), findsOneWidget);
    expect(find.text('A New Beginning'), findsOneWidget);
    expect(find.text('bookworm · 2026 · 1 song'), findsOneWidget);
    // Not searched for on MusicBrainz.
    expect(server.searches, isEmpty);

    await tester.tap(find.text('Add to your library'));
    await tester.pumpAndSettle();

    expect(
      server.linksAdded.single['url'],
      'https://www.youtube.com/watch?v=qj9kRCH6VY0',
    );
    expect(
      find.text('Added "A New Beginning" to your library'),
      findsOneWidget,
    );
  });

  testWidgets('the library\'s + adds from a link too', (tester) async {
    final server = FakeServer();
    await pumpApp(tester, desktop, server: server, sidebarFolded: false);

    // The sidebar's +.
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is PopupMenuButton &&
            widget.tooltip == 'Add to your library',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add from a link'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'https://example.com/song',
    );
    await tester.tap(find.text('Look'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Paste a link to YouTube, YouTube Music, Bandcamp or SoundCloud.',
      ),
      findsOneWidget,
    );

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'https://music.youtube.com/watch?v=qj9kRCH6VY0',
    );
    await tester.tap(find.text('Look'));
    await tester.pumpAndSettle();
    expect(find.text('A New Beginning'), findsOneWidget);
    await tester.tap(find.text('Add to your library').last);
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(server.linksAdded.single['library'], isTrue);
    expect(
      find.text('Added "A New Beginning" to your library'),
      findsOneWidget,
    );
  });
}
