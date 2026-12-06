// Each person's own library: its albums, artists and songs, put in order,
// filtered and shown as covers or a list; adding to it and taking out of
// it; and following artists.

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/drag_shelf.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/track_row.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

/// The titles of the library's covers or rows, top to bottom and left to
/// right.
List<String> _shown(WidgetTester tester) {
  final covers = tester.widgetList<CoverTile>(find.byType(CoverTile));
  if (covers.isNotEmpty) return [for (final cover in covers) cover.title];
  return [
    for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
      (tile.title! as Text).data!,
  ];
}

Future<void> _show(WidgetTester tester, String view) async {
  await tapChip(tester, view);
  await tester.pumpAndSettle();
}

/// Picks [item] from the menu of the cover titled [title].
Future<void> _fromMenu(WidgetTester tester, String title, String item) async {
  await tester.tap(
    find.descendant(
      of: find.ancestor(of: find.text(title), matching: find.byType(CoverTile)),
      matching: find.byTooltip('Album options'),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

Future<void> _order(WidgetTester tester, String order) async {
  await openLibraryOrder(tester);
  await tester.tap(find.text(order).last);
  await tester.pumpAndSettle();
}

/// The titles of the songs listed, top to bottom, as far as they are built.
List<String> _songs(WidgetTester tester) => [
  for (final tile in tester.widgetList<ListedTrackTile>(
    find.byType(ListedTrackTile),
  ))
    tile.listed.track.title,
];

/// What scrolls the songs.
Finder _songList(WidgetTester tester) => find
    .ancestor(
      of: find.byType(ListedTrackTile).first,
      matching: find.byType(Scrollable),
    )
    .first;

bool _isAllSongs(Uri url) => url.path == '/api/v1/me/songs';

bool _isSongPage(Uri url) => url.path == '/api/v1/me/songs/page';

/// Where each page of songs asked of the server started.
List<String?> _offsetsAsked(FakeServer server) => [
  for (final url in server.songPagesAsked)
    if (url.queryParameters['limit'] == '100') url.queryParameters['offset'],
];

Future<void> _filter(WidgetTester tester, String words) async {
  await filterLibrary(tester, words);
  // Songs are found by the server once typing pauses.
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpAndSettle();
}

/// The titles over the parts of the library shown together.
List<String> _parts(WidgetTester tester) => [
  for (final title in tester.widgetList<SectionTitle>(
    find.byType(SectionTitle, skipOffstage: false),
  ))
    title.title,
];

/// The titles of the covers in the part of the library titled [part], on
/// screen or just under it.
List<String> _shelf(WidgetTester tester, String part) => [
  for (final cover in tester.widgetList<CoverTile>(
    find.descendant(
      of: find.widgetWithText(Shelf, part, skipOffstage: false),
      matching: find.byType(CoverTile, skipOffstage: false),
    ),
  ))
    cover.title,
];

void main() {
  group('all of it together', () {
    testWidgets('is where a device not used before starts: a little of each '
        'list, each leading to the rest', (tester) async {
      final server = FakeServer()
        ..favorites.add(airbagTrackId)
        ..addPlaylist('Mix', [nightDriveTrackId]);
      final app = await pumpApp(
        tester,
        phone,
        server: server,
        libraryView: null,
      );

      // The songs further down, built once scrolled to.
      expect(_parts(tester).take(3), ['Playlists', 'Albums', 'Artists']);
      expect(_shelf(tester, 'Playlists'), ['Favorite songs', 'Mix']);
      expect(_shelf(tester, 'Albums'), ['Fixtures', 'OK Computer']);
      expect(_shelf(tester, 'Artists'), contains('Radiohead'));
      await scrollTo(tester, find.widgetWithText(SectionTitle, 'Top songs'));
      expect(_parts(tester).last, 'Top songs');
      expect(
        find.byType(ListedTrackTile, skipOffstage: false),
        findsNWidgets(5),
      );
      expect(tester.takeException(), isNull);

      await scrollTo(tester, find.text('Mix'), up: true);
      await tester.tap(find.text('Mix'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      final showArtists = find.descendant(
        of: find.widgetWithText(Shelf, 'Artists'),
        matching: find.text('Show all'),
      );
      await scrollTo(tester, showArtists);
      await tester.tap(showArtists);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Artists'))
            .selected,
        isTrue,
      );
      // And chosen, it is where the library starts here from now on.
      expect(
        app.preferences.getString(SelectedLibraryView.preference),
        'artists',
      );
    });

    testWidgets('are filtered together, songs as well', (tester) async {
      final app = await pumpApp(tester, phone, libraryView: null);

      await _filter(tester, 'radiohead');
      expect(_shelf(tester, 'Albums'), ['OK Computer']);
      expect(_shelf(tester, 'Artists'), ['Radiohead']);
      expect(_parts(tester), ['Albums', 'Artists', 'Top songs']);

      await _filter(tester, 'paranoid');
      expect(_parts(tester), ['Top songs']);
      expect(_songs(tester), ['Paranoid Android']);
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      expect(
        app.engine.queue.single.path,
        '/api/v1/catalog/tracks/$paranoidAndroidTrackId/stream',
      );

      await _filter(tester, 'nothing like this');
      expect(find.text('Nothing matches "nothing like this"'), findsOneWidget);
    });

    testWidgets('have the songs played most, by this person anywhere, and '
        'all of them in that order', (tester) async {
      Map<String, dynamic> play(String track, int at) => {
        'track_id': track,
        'played_at': at,
        'listened_ms': 120000,
      };
      final server = FakeServer()
        ..plays.addAll([
          play(karmaPoliceTrackId, 1000),
          play(airbagTrackId, 2000),
          play(karmaPoliceTrackId, 3000),
        ]);
      final app = await pumpApp(
        tester,
        phone,
        server: server,
        libraryView: null,
      );
      final top = find.widgetWithText(SectionTitle, 'Top songs');
      await scrollTo(tester, top);
      expect(_songs(tester).take(2), ['Karma Police', 'Airbag']);

      // Played more since, as the server is told.
      server.plays.addAll([
        play(nightDriveTrackId, 4000),
        play(nightDriveTrackId, 5000),
        play(nightDriveTrackId, 6000),
      ]);
      _container(tester).read(playsHeardProvider.notifier).more();
      await tester.pumpAndSettle();
      expect(_songs(tester).take(3), ['Night Drive', 'Karma Police', 'Airbag']);

      await tester.tap(
        find.descendant(of: top, matching: find.text('Show all')),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Songs'))
            .selected,
        isTrue,
      );
      expect(app.preferences.getString('library_song_order'), 'plays');
      expect(_songs(tester).take(3), ['Night Drive', 'Karma Police', 'Airbag']);
    });

    testWidgets('have the first songs instead, from a server that does not '
        'count plays', (tester) async {
      final server = FakeServer()..topSongsAvailable = false;
      await pumpApp(tester, phone, server: server, libraryView: null);

      await scrollTo(tester, find.widgetWithText(SectionTitle, 'Songs'));
      expect(_parts(tester).last, 'Songs');

      await tapChip(tester, 'Songs');
      await tester.pumpAndSettle();
      await openLibraryOrder(tester);
      expect(find.text('Recently added'), findsOneWidget);
      expect(find.text('Most played'), findsNothing);
    });

    testWidgets('fit on a phone, and on its side', (tester) async {
      await pumpApp(tester, phone, libraryView: null);
      expect(tester.takeException(), isNull);
      await pumpApp(tester, const Size(800, 400), libraryView: null);
      expect(tester.takeException(), isNull);
      expect(_parts(tester), contains('Albums'));
    });
  });

  group('albums', () {
    testWidgets('are covers, the most recently added first', (tester) async {
      await pumpApp(tester, desktop);

      expect(_shown(tester), ['Fixtures', 'OK Computer']);
      expect(find.text('Radiohead'), findsOneWidget);
    });

    testWidgets('are put in order, and the order is remembered', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);

      await _order(tester, 'Year');

      // Undated last.
      expect(_shown(tester), ['OK Computer', 'Fixtures']);
      expect(app.preferences.getString('library_album_order'), 'year');
    });

    testWidgets('can be a list instead, which is remembered', (tester) async {
      final app = await pumpApp(tester, desktop);

      await tester.tap(find.byTooltip('Show as a list'));
      await tester.pumpAndSettle();

      expect(find.byType(CoverTile), findsNothing);
      expect(find.text('Radiohead · 1997'), findsOneWidget);
      expect(app.preferences.getBool('library_album_grid'), isFalse);
      expect(find.byTooltip('Show as covers'), findsOneWidget);
    });

    testWidgets('on a phone, open their menus when held, with no button for '
        'it', (tester) async {
      await pumpApp(tester, phone);
      expect(find.byTooltip('Album options'), findsNothing);
      expect(
        tester.getSemantics(find.text('OK Computer')),
        isSemantics(hasLongPressAction: true),
      );

      await tester.longPress(find.text('OK Computer'));
      await tester.pumpAndSettle();
      expect(find.text('Go to artist'), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      await useLibraryButton(tester, 'Show as a list');
      expect(find.byTooltip('Album options'), findsNothing);
      expect(
        tester.getSemantics(find.text('OK Computer')),
        isSemantics(hasLongPressAction: true),
      );
      await tester.longPress(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Go to artist'));
      await tester.pumpAndSettle();
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);
    });

    testWidgets('in a narrow window on a desktop, keep their buttons', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      expect(find.byTooltip('Album options'), findsWidgets);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('are filtered by title or artist', (tester) async {
      await pumpApp(tester, desktop);

      await _filter(tester, 'radio');
      expect(_shown(tester), ['OK Computer']);

      await _filter(tester, 'placeholders fix');
      expect(_shown(tester), ['Fixtures']);

      await _filter(tester, 'nothing like this');
      expect(find.text('Nothing matches "nothing like this"'), findsOneWidget);

      await tester.tap(find.byTooltip('Clear filter'));
      await tester.pumpAndSettle();
      expect(_shown(tester), ['Fixtures', 'OK Computer']);
    });

    testWidgets('one added is first', (tester) async {
      await pumpApp(tester, desktop);
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      await tapChip(tester, 'Albums');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'radiohead');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.ancestor(
            of: find.text('Pablo Honey'),
            matching: find.byType(ListTile),
          ),
          matching: find.byTooltip('Add "Pablo Honey" to your library'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();

      expect(_shown(tester), ['Pablo Honey', 'Fixtures', 'OK Computer']);
    });

    testWidgets('one taken out can be put back', (tester) async {
      final app = await pumpApp(tester, desktop);

      await _fromMenu(tester, 'OK Computer', 'Remove from library');

      expect(_shown(tester), ['Fixtures']);
      expect(app.server.libraryChanges, ['remove $okComputerAlbumId']);
      expect(
        find.text('Removed "OK Computer" from your library.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(app.server.libraryChanges, [
        'remove $okComputerAlbumId',
        'save $okComputerAlbumId',
      ]);
      expect(_shown(tester), contains('OK Computer'));
    });

    testWidgets('say one was taken out for a while, with time to undo it', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await tester.longPress(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from library'));
      await tester.pumpAndSettle();
      final toast = find.text('Removed "OK Computer" from your library.');
      expect(toast, findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      expect(toast, findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(toast, findsNothing);
    });

    testWidgets('say one was taken out until it is swiped away', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await tester.longPress(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from library'));
      await tester.pumpAndSettle();
      final toast = find.text('Removed "OK Computer" from your library.');
      expect(toast, findsOneWidget);

      await tester.fling(toast, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();

      expect(toast, findsNothing);
    });

    testWidgets('say one was taken out until it is put back, by any way', (
      tester,
    ) async {
      final app = await pumpApp(tester, phone);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove from your library'));
      await tester.pumpAndSettle();
      final toast = find.text('Removed "OK Computer" from your library.');
      expect(toast, findsOneWidget);

      // Not by its button, but as it was first added.
      await tester.tap(find.byTooltip('Add to your library'));
      await tester.pumpAndSettle();

      expect(app.server.libraryChanges, [
        'remove $okComputerAlbumId',
        'save $okComputerAlbumId',
      ]);
      expect(toast, findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('one taken out goes off the device too', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _fromMenu(tester, 'OK Computer', 'Download');
      expect(app.offline.audio, isNotEmpty);
      expect(
        find.descendant(
          of: find.ancestor(
            of: find.text('OK Computer'),
            matching: find.byType(CoverTile),
          ),
          matching: find.byIcon(Icons.download_done),
        ),
        findsOneWidget,
      );

      await _fromMenu(tester, 'OK Computer', 'Remove from library');

      expect(app.offline.audio, isEmpty);
      expect(
        find.text('Removed "OK Computer" from your library and this device.'),
        findsOneWidget,
      );
    });

    testWidgets('play from their menu, shuffled or not', (tester) async {
      final app = await pumpApp(tester, desktop);

      await _fromMenu(tester, 'OK Computer', 'Play');

      // From the first track that has audio: "Airbag" has none.
      expect(app.engine.queue, isNotEmpty);
      expect(
        app.engine.queue.first.path,
        '/api/v1/catalog/tracks/$paranoidAndroidTrackId/stream',
      );

      await _fromMenu(tester, 'Fixtures', 'Shuffle');
      expect(app.engine.queue, hasLength(1));
    });

    testWidgets('lead to their artists from their menu', (tester) async {
      final app = await pumpApp(tester, desktop);

      await _fromMenu(tester, 'OK Computer', 'Go to artist');

      expect(app.server.artistPages, [radioheadMusicbrainzId]);
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);
    });

    testWidgets('only those downloaded to the device, when asked', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _fromMenu(tester, 'OK Computer', 'Download');
      expect(app.offline.audio, isNotEmpty);

      await tester.tap(find.byTooltip('Only downloads'));
      await tester.pumpAndSettle();

      expect(_shown(tester), ['OK Computer']);
    });

    testWidgets('offline, only those downloaded to the device', (tester) async {
      await pumpApp(tester, desktop);
      _container(tester).read(onlineProvider.notifier).set(online: false);
      await tester.pumpAndSettle();

      expect(find.text('No downloads'), findsOneWidget);
    });

    testWidgets('are each person\'s own', (tester) async {
      final server = FakeServer()..librariesOf['admin'] = [];
      await pumpApp(tester, desktop, server: server);

      expect(find.text('Your library is empty'), findsOneWidget);
    });
  });

  group('artists', () {
    testWidgets('are those of the albums, by name', (tester) async {
      await pumpApp(tester, desktop);

      await _show(tester, 'Artists');

      expect(_shown(tester), ['Radiohead', 'The Placeholders']);
      expect(find.text('1 album'), findsNWidgets(2));
      final radiohead = tester.widget<CoverTile>(
        find.ancestor(
          of: find.text('Radiohead'),
          matching: find.byType(CoverTile),
        ),
      );
      expect(radiohead.circle, isTrue);
    });

    testWidgets('open their pages', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _show(tester, 'Artists');

      await tester.tap(find.text('Radiohead'));
      await tester.pumpAndSettle();

      expect(app.server.artistPages, [radioheadMusicbrainzId]);
      expect(find.byTooltip('Back'), findsOneWidget);
    });

    testWidgets('are followed and unfollowed from their pages', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _show(tester, 'Artists');
      await tester.tap(find.text('Radiohead'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Follow'));
      await tester.pumpAndSettle();

      expect(app.server.libraryChanges, ['follow $radioheadArtistId']);
      expect(find.text('Following'), findsOneWidget);

      await tester.tap(find.text('Following'));
      await tester.pumpAndSettle();

      expect(app.server.libraryChanges, [
        'follow $radioheadArtistId',
        'unfollow $radioheadArtistId',
      ]);
      expect(find.text('Follow'), findsOneWidget);
    });

    testWidgets('include those followed without albums here', (tester) async {
      final server = FakeServer()..librariesOf['admin'] = [];
      server.followingOf('admin').add(radioheadArtistId);
      await pumpApp(tester, desktop, server: server);

      await _show(tester, 'Artists');

      expect(_shown(tester), ['Radiohead']);
      expect(find.text('Following'), findsOneWidget);
    });
  });

  group('songs', () {
    testWidgets('are those of the albums, filtered and played', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _show(tester, 'Songs');
      expect(find.text('Night Drive'), findsOneWidget);
      expect(find.text('Airbag'), findsOneWidget);

      await _filter(tester, 'paranoid');
      expect(_shown(tester), ['Paranoid Android']);

      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      expect(
        app.engine.queue.single.path,
        '/api/v1/catalog/tracks/$paranoidAndroidTrackId/stream',
      );
    });

    testWidgets('are put in order by title', (tester) async {
      await pumpApp(tester, desktop);
      await _show(tester, 'Songs');

      await _order(tester, 'Title');

      final titles = _shown(tester);
      expect(titles.take(3), [
        'Airbag',
        'Climbing Up the Walls',
        'Electioneering',
      ]);
    });

    testWidgets('are found by the server, which says when nothing is', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _show(tester, 'Songs');

      await _filter(tester, 'radiohead  LET ');
      expect(_songs(tester), ['Let Down']);
      expect(
        app.server.songPagesAsked.last.queryParameters['q'],
        'radiohead  LET',
      );

      await _filter(tester, 'nothing like it');
      expect(find.text('Nothing matches "nothing like it"'), findsOneWidget);
      await tester.tap(find.text('Clear the filter'));
      await tester.pumpAndSettle();
      expect(_songs(tester), contains('Night Drive'));
    });

    testWidgets('come a page at a time as they are scrolled to, each row '
        'kept in place until its page comes', (tester) async {
      final server = FakeServer()..addLongAlbum();
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Songs');

      expect(_songs(tester).first, 'Song 001');
      expect(_offsetsAsked(server), ['0']);
      // The whole library only once the first page is shown, to keep.
      expect(server.requests.where(_isAllSongs), hasLength(1));
      expect(
        server.requests.indexWhere(_isAllSongs),
        greaterThan(server.requests.indexWhere(_isSongPage)),
      );

      final row = tester.getSize(find.byType(ListedTrackTile).first).height;
      tester
          .state<ScrollableState>(_songList(tester))
          .position
          .jumpTo(row * 150);
      await tester.pump();
      expect(find.byType(TrackRowStandIn), findsWidgets);
      expect(tester.getSize(find.byType(TrackRowStandIn).first).height, row);

      await tester.pumpAndSettle();
      expect(find.byType(TrackRowStandIn), findsNothing);
      expect(_songs(tester), contains('Song 150'));
      expect(_offsetsAsked(server), ['0', '100']);
    });

    testWidgets('play those around the one chosen', (tester) async {
      final server = FakeServer()..addLongAlbum(count: 600);
      final app = await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Songs');
      await tester.scrollUntilVisible(
        find.text('Song 150'),
        500,
        scrollable: _songList(tester),
      );

      await tester.tap(find.text('Song 150'));
      await tester.pumpAndSettle();

      // A hundred before it and 399 after, of the 613.
      expect(app.engine.queue, hasLength(500));
      expect(app.engine.queue.first.path, contains('long-album-1-song-50/'));
      expect(app.engine.queue.last.path, contains('long-album-1-song-549/'));
      expect(
        _container(tester).read(playbackProvider).current?.track.title,
        'Song 150',
      );
    });

    testWidgets('keep a copy of them all for use without the server, fetched '
        'again when songs come or go, or a day on', (tester) async {
      final server = FakeServer();
      final app = await pumpApp(tester, desktop, server: server);
      int fetched() => server.requests.where(_isAllSongs).length;
      Future<void> showAgain() async {
        _container(tester).invalidate(songPagesProvider);
        await tester.pumpAndSettle();
      }

      await _show(tester, 'Songs');
      expect(fetched(), 1);
      expect(app.offline.documents['me-songs']?['items'], hasLength(13));

      await showAgain();
      expect(fetched(), 1);

      // Taken out elsewhere.
      server
          .libraryOf('admin')
          .removeWhere((saved) => saved.$1 == fixturesAlbumId);
      await showAgain();
      expect(fetched(), 2);
      expect(app.offline.documents['me-songs']?['items'], hasLength(12));

      final kept = app.offline.documents['me-songs-kept']!;
      kept['fetched_at'] =
          (kept['fetched_at'] as int) -
          LibraryRepository.songsKeptFor.inMilliseconds;
      await showAgain();
      expect(fetched(), 3);
    });

    testWidgets('without the server, are those downloaded, from the copy '
        'kept, found on the device', (tester) async {
      final server = FakeServer();
      await pumpApp(tester, desktop, server: server);
      // Of its songs, only Paranoid Android has audio.
      await _fromMenu(tester, 'OK Computer', 'Download');
      await _fromMenu(tester, 'Fixtures', 'Download');
      await _show(tester, 'Songs');
      final asked = server.songPagesAsked.length;

      server.unreachable = true;
      _container(tester).read(onlineProvider.notifier).set(online: false);
      await tester.pumpAndSettle();

      expect(_songs(tester), ['Night Drive', 'Paranoid Android']);
      await _filter(tester, 'radiohead');
      expect(_songs(tester), ['Paranoid Android']);
      await _filter(tester, 'karma');
      expect(find.text('Nothing matches "karma"'), findsOneWidget);
      expect(server.songPagesAsked, hasLength(asked));
    });

    testWidgets('only those downloaded, when asked, from the copy kept', (
      tester,
    ) async {
      final server = FakeServer();
      await pumpApp(tester, desktop, server: server);
      await _fromMenu(tester, 'OK Computer', 'Download');
      await _show(tester, 'Songs');

      await tester.tap(find.byTooltip('Only downloads'));
      await tester.pumpAndSettle();

      // Of its songs, only Paranoid Android has audio.
      expect(_songs(tester), ['Paranoid Android']);
      // Kept already, and the songs are the same.
      expect(server.requests.where(_isAllSongs), hasLength(1));
    });

    testWidgets('from a server that cannot page them, are all fetched at '
        'once, as before', (tester) async {
      final server = FakeServer()..songPagesAvailable = false;
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Songs');

      expect(_songs(tester), contains('Airbag'));
      await _filter(tester, 'paranoid');
      expect(_songs(tester), ['Paranoid Android']);
      expect(server.songPagesAsked, isEmpty);
      expect(server.requests.where(_isAllSongs), hasLength(1));
    });
  });

  group('albums the catalog has', () {
    FakeServer withoutOkComputer() =>
        FakeServer()..librariesOf['admin'] = [(fixturesAlbumId, 2000)];

    testWidgets('are added from a search at once', (tester) async {
      final server = withoutOkComputer();
      await pumpApp(tester, desktop, server: server);
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      await tapChip(tester, 'Albums');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'radiohead');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      Finder inRow(String tooltip) => find.descendant(
        of: find.ancestor(
          of: find.text('OK Computer'),
          matching: find.byType(ListTile),
        ),
        matching: find.byTooltip(tooltip),
      );
      const add = 'Add "OK Computer" to your library';
      const open = 'Open "OK Computer"';
      expect(inRow(add), findsOneWidget);

      await tester.tap(inRow(add));
      await tester.pumpAndSettle();

      // Not brought in from MusicBrainz again.
      expect(server.imports, isEmpty);
      expect(server.libraryChanges, ['save $okComputerAlbumId']);
      expect(inRow(open), findsOneWidget);
      expect(find.text('Added "OK Computer" to your library.'), findsOneWidget);
    });

    testWidgets('are added from their page', (tester) async {
      final server = withoutOkComputer();
      await pumpApp(tester, desktop, server: server);
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      await tapChip(tester, 'Albums');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'radiohead');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      expect(find.text('Paranoid Android'), findsOneWidget);

      await tester.tap(find.byTooltip('Add to your library'));
      await tester.pumpAndSettle();

      expect(server.libraryChanges, ['save $okComputerAlbumId']);
      expect(find.byTooltip('Add to your library'), findsNothing);
      expect(find.byTooltip('Remove from your library'), findsOneWidget);
      // And its menu can take it out again.
      await tester.tap(find.byTooltip('Album options'));
      await tester.pumpAndSettle();
      expect(find.text('Remove from library'), findsOneWidget);
    });

    testWidgets('are not marked as in the library on artists\' pages', (
      tester,
    ) async {
      final server = withoutOkComputer();
      await pumpApp(tester, desktop, server: server);
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      await tapChip(tester, 'Albums');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'radiohead');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tapChip(tester, 'Artists');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Radiohead'));
      await tester.pumpAndSettle();

      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Icon && widget.semanticLabel == 'In your library',
        ),
        findsNothing,
      );
    });
  });

  group('playlists', () {
    FakeServer withPlaylists() => FakeServer()
      ..favorites.add(paranoidAndroidTrackId)
      ..addPlaylist('Mix', [nightDriveTrackId])
      ..sharedWithAdmin('kim', "Kim's picks", trackIds: [airbagTrackId]);

    testWidgets('can be covers instead, which is remembered, with those '
        'shared apart', (tester) async {
      final app = await pumpApp(tester, desktop, server: withPlaylists());
      await _show(tester, 'Playlists');
      expect(find.byType(CoverTile), findsNothing);

      await tester.tap(find.byTooltip('Show as covers'));
      await tester.pumpAndSettle();

      expect(_shown(tester), [
        'Favorite songs',
        'New playlist',
        'Mix',
        "Kim's picks",
      ]);
      expect(_parts(tester), ['Shared with you']);
      expect(app.preferences.getBool('library_playlist_grid'), isTrue);
      // The albums keep their own way.
      expect(app.preferences.getBool('library_album_grid'), isNull);

      await tester.tap(find.text('Mix'));
      await tester.pumpAndSettle();
      expect(find.text('Night Drive'), findsOneWidget);
    });

    testWidgets("pointed at, a playlist's cover plays it without opening it", (
      tester,
    ) async {
      final server = withPlaylists();
      final app = await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      await tester.tap(find.byTooltip('Show as covers'));
      await tester.pumpAndSettle();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      await mouse.moveTo(tester.getCenter(find.text('Mix')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Play Mix'));
      await tester.pumpAndSettle();

      final playback = _container(tester).read(playbackProvider);
      expect(playback.current?.track.title, 'Night Drive');
      expect(
        isPlayedFrom(playback.current!, PlaylistPlace(server.playlists[0].id)),
        isTrue,
      );
      expect(find.byTooltip('Back'), findsNothing);
      expect(app.engine.queue, hasLength(1));
    });

    testWidgets('on the shelf, the favorite songs play from their cover', (
      tester,
    ) async {
      await pumpApp(
        tester,
        desktop,
        server: withPlaylists(),
        libraryView: null,
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      await mouse.moveTo(tester.getCenter(find.text('Favorite songs')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Play Favorite songs'));
      await tester.pumpAndSettle();

      final playback = _container(tester).read(playbackProvider);
      expect(playback.current?.track.title, 'Paranoid Android');
      expect(isPlayedFrom(playback.current!, const FavoritesPlace()), isTrue);
    });

    testWidgets('are filtered, as covers or as a list', (tester) async {
      await pumpApp(tester, desktop, server: withPlaylists());
      await _show(tester, 'Playlists');

      await _filter(tester, 'kim');
      expect(_shown(tester), ["Kim's picks"]);
      await tester.tap(find.byTooltip('Show as covers'));
      await tester.pumpAndSettle();
      expect(_shown(tester), ["Kim's picks"]);

      await _filter(tester, 'nothing like it');
      expect(find.text('Nothing matches "nothing like it"'), findsOneWidget);
    });
  });

  testWidgets('favorite songs are first among the playlists', (tester) async {
    final server = FakeServer()..favorites.add(airbagTrackId);
    await pumpApp(tester, desktop, server: server);
    await _show(tester, 'Playlists');
    expect(find.text('1 track'), findsOneWidget);

    await tester.tap(find.text('Favorite songs'));
    await tester.pumpAndSettle();

    expect(find.text('Airbag'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('New playlist'), findsOneWidget);
  });

  group('the line over the lists', () {
    testWidgets('holds the lists, and the filter opens in their place', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      final filter = find.descendant(
        of: find.byType(LibraryPage),
        matching: find.byType(TextField),
      );
      Finder button(String tooltip) => find.descendant(
        of: find.byType(LibraryPage),
        matching: find.byTooltip(tooltip),
      );
      // One line: the lists, then the buttons.
      final albums = tester.getRect(chip('Albums'));
      for (final tooltip in [
        'Filter',
        'Only downloads',
        'Sort',
        'Show as a list',
      ]) {
        expect(
          (tester.getRect(button(tooltip)).center.dy - albums.center.dy).abs(),
          lessThan(4),
          reason: tooltip,
        );
      }
      expect(filter, findsNothing);

      await tester.tap(button('Filter'));
      await tester.pumpAndSettle();
      expect(chip('Albums'), findsNothing);
      expect(tester.widget<TextField>(filter).focusNode!.hasFocus, isTrue);
      await tester.enterText(filter, 'radio');
      await tester.pumpAndSettle();
      expect(_shown(tester), ['OK Computer']);

      // Escape clears it and gives the line back to the lists.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(filter, findsNothing);
      expect(_shown(tester), ['Fixtures', 'OK Computer']);

      // Left with nothing typed, it closes too.
      await tester.tap(button('Filter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fixtures'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(filter, findsNothing);
      expect(chip('Albums'), findsOneWidget);
    });

    testWidgets('on a phone, has the order, the view and only downloads '
        'under one button, lit while only downloads show', (tester) async {
      final app = await pumpApp(tester, phone);
      final more = find.byTooltip('Order and show');
      expect(find.byTooltip('Sort'), findsNothing);
      expect(find.byTooltip('Only downloads'), findsNothing);

      await tester.tap(more);
      await tester.pumpAndSettle();
      for (final entry in [
        'Recently added',
        'Year',
        'Show as a list',
        'Only downloads',
      ]) {
        expect(find.text(entry), findsOneWidget, reason: entry);
      }
      await tester.tap(find.text('Year'));
      await tester.pumpAndSettle();
      expect(app.preferences.getString('library_album_order'), 'year');

      await useLibraryButton(tester, 'Only downloads');
      expect(find.text('No downloads'), findsOneWidget);
      final lit = tester.widget<Icon>(
        find.descendant(of: more, matching: find.byIcon(Icons.tune)),
      );
      expect(lit.color, isNotNull);
    });
  });

  testWidgets('on a phone, the library and its tools fit', (tester) async {
    await pumpApp(tester, phone);
    expect(tester.takeException(), isNull);
    for (final view in ['Artists', 'Songs', 'Albums']) {
      await _show(tester, view);
      expect(tester.takeException(), isNull, reason: view);
    }
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('on a phone, a playlist or album row held by assistive '
      'technology opens its menu, said with the rest of the row', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final server = FakeServer()..addPlaylist('Mix', [nightDriveTrackId]);
    await pumpApp(
      tester,
      phone,
      server: server,
      libraryView: LibraryView.playlists,
    );
    Future<void> holdByAssistiveTechnology(String title) async {
      final row = tester.getSemantics(find.text(title).first);
      expect(
        row.getSemanticsData().hasAction(SemanticsAction.longPress),
        isTrue,
      );
      row.owner!.performAction(row.id, SemanticsAction.longPress);
      await tester.pumpAndSettle();
      // The menu, with the devices at its top.
      expect(find.byType(PlayOnRow), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byType(PlayOnRow), findsNothing);
    }

    await holdByAssistiveTechnology('Mix');
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)))
        .read(libraryOptionsProvider.notifier)
        .showAlbumsAsGrid(grid: false);
    await _show(tester, 'Albums');
    await holdByAssistiveTechnology('OK Computer');
    semantics.dispose();
  });
}
