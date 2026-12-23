// Home: where the app opens, with rows of covers to start from.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/home/shortcuts.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/shelf.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Map<String, dynamic> _album({
  required String title,
  required String artist,
  String? catalogId,
  String? musicbrainzId,
  String? released,
}) => {
  'catalog_id': catalogId,
  'musicbrainz_id': musicbrainzId,
  'title': title,
  'artist': artist,
  'year': released?.substring(0, 4),
  'released': ?released,
  'playable': catalogId != null,
};

Map<String, dynamic> _suggestions() => {
  'sections': [
    {
      'kind': 'jump_back_in',
      'title': 'Jump back in',
      'albums': [
        _album(
          title: 'OK Computer',
          artist: 'Radiohead',
          catalogId: okComputerAlbumId,
        ),
      ],
    },
    {
      'kind': 'new_releases',
      'title': 'New from artists you follow',
      'albums': [
        _album(
          title: 'Pablo Honey',
          artist: 'Radiohead',
          musicbrainzId: pabloHoneyMusicbrainzId,
          released: '2026-11-10',
        ),
      ],
    },
    {
      'kind': 'artists_to_try',
      'title': 'Artists you might like',
      'albums': <Object>[],
      'artists': [
        {
          'musicbrainz_id': radioheadMusicbrainzId,
          'name': 'Radiohead',
          'catalog_id': null,
        },
      ],
    },
  ],
};

/// The titles of the rows on Home, top to bottom.
List<String> _rows(WidgetTester tester) => [
  for (final element
      in find
          .byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                widget.properties.header == true &&
                widget.child is Text,
          )
          .evaluate())
    ((element.widget as Semantics).child! as Text).data!,
];

/// Scrolls Home until [finder] is on screen.
Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(finder, 200, scrollable: pageList);
  await tester.pumpAndSettle();
}

Finder _cover(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(CoverTile));

/// Suggestions to play from: an album played lately that is in the catalog
/// but not the library ([notInLibrary], "Long Player"), and a row of albums
/// like an artist's, one in the catalog and one not.
Map<String, dynamic> _toPlay(String notInLibrary) => {
  'sections': [
    {
      'kind': 'jump_back_in',
      'title': 'Jump back in',
      'albums': [
        _album(
          title: 'Long Player',
          artist: 'The Long Band',
          catalogId: notInLibrary,
        ),
      ],
    },
    {
      'kind': 'similar_artists',
      'title': 'Artists like Radiohead',
      'albums': [
        _album(
          title: 'OK Computer',
          artist: 'Radiohead',
          catalogId: okComputerAlbumId,
        ),
        _album(
          title: 'Pablo Honey',
          artist: 'Radiohead',
          musicbrainzId: pabloHoneyMusicbrainzId,
        ),
      ],
    },
  ],
};

/// A server suggesting [_toPlay], with a playlist, streaming if [streaming].
FakeServer _serverToPlay({bool streaming = false}) {
  final server = FakeServer()..streamingAvailable = streaming;
  final longPlayer = server.addLongAlbum(count: 3);
  server.libraryOf('admin').removeWhere((entry) => entry.$1 == longPlayer);
  server
    ..addPlaylist('Road Trip', [paranoidAndroidTrackId])
    ..recommendations = _toPlay(longPlayer);
  return server;
}

/// The cover titled [title] in the row titled [row].
Finder _coverIn(String row, String title) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => widget is Shelf && widget.title == row,
  ),
  matching: _cover(title),
);

/// The shortcut titled [title] at the top of Home.
Finder _shortcut(String title) => find.ancestor(
  of: find.descendant(
    of: find.byType(ShortcutGrid),
    matching: find.text(title),
  ),
  matching: find.byType(InkWell),
);

/// A mouse, out of the way until it is moved.
Future<TestGesture> _mouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  return mouse;
}

/// Points [mouse] at [target], to bring up its play button, and returns
/// the button for [title] there, if it has one.
Future<Finder> _pointAt(
  WidgetTester tester,
  TestGesture mouse,
  Finder target,
  String title,
) async {
  await _scrollTo(tester, target);
  await mouse.moveTo(tester.getCenter(target));
  await tester.pumpAndSettle();
  return find.descendant(of: target, matching: find.byTooltip('Play $title'));
}

PlaybackState _playback(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
).read(playbackProvider);

void main() {
  testWidgets('the app opens on Home', (tester) async {
    await pumpApp(tester, desktop, start: Destination.home);

    expect(currentSection(tester).index, Destination.home.index);
    expect(find.text('Recently added'), findsOneWidget);
  });

  testWidgets('Home uses YouTube metadata in its regular shortcuts', (
    tester,
  ) async {
    const cover = 'https://lh3.googleusercontent.com/song-cover';
    final server = FakeServer()
      ..streamingAvailable = true
      ..linkSongs = [(paranoidAndroidTrackId, 'abcdefghijk')]
      ..linkPreview = {
        'url': 'https://www.youtube.com/watch?v=abcdefghijk',
        'title': 'An album from YouTube',
        'artist': 'Artist from YouTube',
        'kind': 'Album',
        'year': '2026',
        'picture': cover,
        'tracks': [
          {
            'position': 1,
            'title': 'Song from YouTube',
            'artist': 'Artist from YouTube',
            'duration_ms': 180000,
            'source': 'abcdefghijk',
          },
        ],
      }
      ..recommendations = {
        'sections': [
          {
            'kind': 'jump_back_in',
            'title': 'Jump back in',
            'albums': [
              _album(
                title: 'OK Computer',
                artist: 'Radiohead',
                catalogId: okComputerAlbumId,
              )..['last_played'] = 1000,
            ],
            'songs': [
              {
                'video_id': 'abcdefghijk',
                'title': 'An imported song',
                'artist': 'An imported artist',
                'last_played': 2000,
              },
            ],
          },
        ],
      };
    await pumpApp(tester, desktop, server: server, start: Destination.home);

    final grid = tester.widget<ShortcutGrid>(find.byType(ShortcutGrid));
    final recent = grid.shortcuts
        .map((shortcut) => shortcut.title)
        .where(
          (title) => title == 'Song from YouTube' || title == 'OK Computer',
        );
    expect(recent, ['Song from YouTube', 'OK Computer']);
    expect(find.text('From your YouTube Music history'), findsNothing);
    final song = grid.shortcuts.firstWhere(
      (item) => item.title == 'Song from YouTube',
    );
    expect((song.art as CoverArt).source, const ArtSource.remote(cover));
    final page = song.place as LinkPlace;
    expect(page.title, 'An album from YouTube');
    expect(page.artist, 'Artist from YouTube');
    expect(page.year, '2026');
    song.play!();
    await tester.pumpAndSettle();
    expect(_playback(tester).current?.track.id, paranoidAndroidTrackId);
  });

  testWidgets(
    'Home keeps the imported song and video thumbnail if YouTube is unavailable',
    (tester) async {
      final server = FakeServer()
        ..streamingAvailable = true
        ..linkRefusal = (503, 'unavailable', 'Try again later')
        ..recommendations = {
          'sections': [
            {
              'kind': 'jump_back_in',
              'title': 'Jump back in',
              'albums': [],
              'songs': [
                {
                  'video_id': 'abcdefghijk',
                  'title': 'An imported song',
                  'artist': 'An imported artist',
                  'last_played': 2000,
                },
              ],
            },
          ],
        };
      await pumpApp(tester, desktop, server: server, start: Destination.home);

      final grid = tester.widget<ShortcutGrid>(find.byType(ShortcutGrid));
      final song = grid.shortcuts.firstWhere(
        (item) => item.title == 'An imported song',
      );
      expect(
        (song.art as CoverArt).source,
        const ArtSource.remote(
          'https://i.ytimg.com/vi/abcdefghijk/hqdefault.jpg',
        ),
      );
      expect((song.place as LinkPlace).artist, 'An imported artist');
    },
  );

  testWidgets('shortcuts, then rows: new, added lately, and to try', (
    tester,
  ) async {
    final server = FakeServer()..recommendations = _suggestions();
    await pumpApp(tester, desktop, server: server, start: Destination.home);

    // What was played lately is among the shortcuts at the top.
    expect(
      find.descendant(
        of: find.byType(ShortcutGrid),
        matching: find.text('OK Computer'),
      ),
      findsOneWidget,
    );
    // Then what is new, then what was added.
    expect(_rows(tester).take(2), [
      'New from artists you follow',
      'Recently added',
    ]);
    await _scrollTo(tester, find.text('Artists you might like'));
    expect(_rows(tester).last, 'Artists you might like');
    expect(find.text('Radiohead · 2026-11-10'), findsOneWidget);
    final radiohead = tester.widget<CoverTile>(
      find.byWidgetPredicate(
        (widget) => widget is CoverTile && widget.title == 'Radiohead',
      ),
    );
    expect(radiohead.circle, isTrue);
  });

  testWidgets('recently added is the library, most lately added first', (
    tester,
  ) async {
    await pumpApp(tester, desktop, start: Destination.home);

    final fixtures = tester.getTopLeft(_cover('Fixtures'));
    final okComputer = tester.getTopLeft(_cover('OK Computer'));
    expect(fixtures.dy, okComputer.dy);
    expect(fixtures.dx, lessThan(okComputer.dx));
  });

  testWidgets('an album opens in Home, as the library has it or as it is', (
    tester,
  ) async {
    final server = FakeServer()..recommendations = _suggestions();
    await pumpApp(tester, desktop, server: server, start: Destination.home);

    await tester.tap(_cover('OK Computer').first);
    await tester.pumpAndSettle();
    expect(find.text('Paranoid Android'), findsOneWidget);
    expect(server.previews, isEmpty);
    expect(currentSection(tester).index, Destination.home.index);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await _scrollTo(tester, _cover('Pablo Honey'));
    await tester.tap(_cover('Pablo Honey'));
    await tester.pumpAndSettle();
    expect(server.previews, [pabloHoneyMusicbrainzId]);
    expect(find.text('Creep'), findsOneWidget);
  });

  testWidgets('an artist to try opens their page', (tester) async {
    final server = FakeServer()..recommendations = _suggestions();
    await pumpApp(tester, desktop, server: server, start: Destination.home);
    await _scrollTo(tester, find.text('Artists you might like'));

    await tester.tap(find.text('Radiohead').last);
    await tester.pumpAndSettle();

    expect(server.artistPages, [radioheadMusicbrainzId]);
    expect(find.text('Group · GB · Since 1991'), findsOneWidget);
  });

  testWidgets('with nothing yet, says how it fills up', (tester) async {
    final server = FakeServer()..librariesOf['admin'] = [];
    await pumpApp(tester, desktop, server: server, start: Destination.home);

    expect(find.text('Nothing here yet'), findsOneWidget);
  });

  testWidgets('without the server, shows what it last suggested', (
    tester,
  ) async {
    final online = FakeServer()..recommendations = _suggestions();
    final first = await pumpApp(
      tester,
      desktop,
      server: online,
      start: Destination.home,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    await pumpApp(
      tester,
      desktop,
      server: FakeServer()..unreachable = true,
      start: Destination.home,
      prepare: (app) async =>
          app.offline.documents.addAll(first.offline.documents),
    );

    expect(find.textContaining('Offline.'), findsOneWidget);
    expect(find.byType(ShortcutGrid), findsOneWidget);
    expect(find.text('New from artists you follow'), findsOneWidget);
    expect(find.text('Recently added'), findsOneWidget);
  });

  testWidgets('on a phone, it is first in the bottom bar, and fits', (
    tester,
  ) async {
    final server = FakeServer()..recommendations = _suggestions();
    await pumpApp(tester, phone, server: server, start: Destination.home);

    expect(tester.takeException(), isNull);
    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.selectedIndex, 0);
    expect(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Home'),
      ),
      findsOneWidget,
    );
  });

  group('covers play from the button over them, as albums do elsewhere', () {
    testWidgets('one suggested from the catalog plays as it has it', (
      tester,
    ) async {
      final app = await pumpApp(
        tester,
        desktop,
        server: _serverToPlay(),
        start: Destination.home,
      );
      final mouse = await _mouse(tester);

      final play = await _pointAt(
        tester,
        mouse,
        _coverIn('Artists like Radiohead', 'OK Computer'),
        'OK Computer',
      );
      expect(play, findsOneWidget);
      await tester.tap(play);
      await tester.pumpAndSettle();

      expect(app.engine.queue, isNotEmpty);
      // From the first that has audio, without leaving Home.
      expect(_playback(tester).current?.track.id, paranoidAndroidTrackId);
      expect(find.text('Artists like Radiohead'), findsOneWidget);
      // One not in the catalog only streams, which this server cannot do.
      expect(
        await _pointAt(
          tester,
          mouse,
          _coverIn('Artists like Radiohead', 'Pablo Honey'),
          'Pablo Honey',
        ),
        findsNothing,
      );
    });

    testWidgets('one not in the catalog streams as its page plays it', (
      tester,
    ) async {
      final server = _serverToPlay(streaming: true);
      await pumpApp(tester, desktop, server: server, start: Destination.home);
      final mouse = await _mouse(tester);

      await tester.tap(
        await _pointAt(
          tester,
          mouse,
          _coverIn('Artists like Radiohead', 'Pablo Honey'),
          'Pablo Honey',
        ),
      );
      await tester.pumpAndSettle();

      expect(server.previews, [pabloHoneyMusicbrainzId]);
      expect(server.readyChecks, hasLength(1));
      final playback = _playback(tester);
      expect(playback.current?.track.title, 'You');
      expect(playback.queue.map((item) => item.track.title), contains('Creep'));
      expect(find.text('Artists like Radiohead'), findsOneWidget);
    });

    testWidgets('a shortcut to an album not in the library, or a playlist', (
      tester,
    ) async {
      await pumpApp(
        tester,
        desktop,
        server: _serverToPlay(),
        start: Destination.home,
      );
      final mouse = await _mouse(tester);

      await tester.tap(
        await _pointAt(tester, mouse, _shortcut('Long Player'), 'Long Player'),
      );
      await tester.pumpAndSettle();
      expect(_playback(tester).current?.track.title, 'Song 001');

      await tester.tap(
        await _pointAt(tester, mouse, _shortcut('Road Trip'), 'Road Trip'),
      );
      await tester.pumpAndSettle();
      expect(_playback(tester).current?.track.id, paranoidAndroidTrackId);
      expect(find.byType(ShortcutGrid), findsOneWidget);
    });
  });
}
