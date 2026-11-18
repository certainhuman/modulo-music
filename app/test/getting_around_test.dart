// Getting from one thing to another: artists' pages, the names that lead to
// them, going to a track's album or artist, and going back.

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// "The Bends", by its release group.
const _theBends = 'b8048f24-c026-3398-b23a-b5e50716cbc7';

/// The marks on covers of what is in the library.
final _marked = find.byWidgetPredicate(
  (widget) => widget is Icon && widget.semanticLabel == 'In your library',
);

/// The mark on the cover of the release titled [title].
Finder _markOn(String title) => find.descendant(
  of: find.ancestor(of: find.text(title), matching: find.byType(InkWell)),
  matching: _marked,
);

/// The scrolling list on screen.
Finder get _page => pageList;

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

Finder _row(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(ListTile));

/// Taps the name [link] where it shows in [where].
Future<void> _follow(WidgetTester tester, String link, {Finder? where}) async {
  await tester.tapOnText(find.textRange.ofSubstring(link, descendentOf: where));
  await tester.pumpAndSettle();
}

Future<void> _searchFor(WidgetTester tester, String words, String kind) async {
  await tester.tap(inNavigation('Search'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), words);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
  await tester.tap(find.text(kind));
  await tester.pumpAndSettle();
}

/// Opens Radiohead's page from a search for artists.
Future<TestApp> _openRadiohead(
  WidgetTester tester, {
  FakeServer? server,
}) async {
  final app = await pumpApp(tester, desktop, server: server);
  await _searchFor(tester, 'radiohead', 'Artists');
  await tester.tap(find.text('Radiohead'));
  await tester.pumpAndSettle();
  return app;
}

/// The section on screen, by its place in the sidebar.
int _section(WidgetTester tester) => currentSection(tester).index;

void main() {
  group('artists', () {
    testWidgets('are found by searching, the likeliest with photos', (
      tester,
    ) async {
      final server = FakeServer()
        ..pictures['artist:$radioheadMusicbrainzId'] = coverPng;
      await pumpApp(tester, desktop, server: server);

      await _searchFor(tester, 'radiohead', 'Artists');

      expect(server.searches, ['albums: radiohead', 'artists: radiohead']);
      expect(find.text('Radiohead'), findsOneWidget);
      expect(find.text('Group · GB'), findsOneWidget);
      // Told apart from others of the same name.
      expect(find.text('On a Friday'), findsOneWidget);
      expect(find.text('pre‐Radiohead group, until 1991 · Group'), findsOne);
      expect(
        server.pictureRequests.where((asked) => asked.startsWith('artist:')),
        hasLength(3),
      );
    });

    testWidgets('a page lists everything released, by kind, newest first', (
      tester,
    ) async {
      final app = await _openRadiohead(tester);

      expect(app.server.artistPages, [radioheadMusicbrainzId]);
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);
      // Their albums first, on a shelf, newest first.
      final discography = find.text('Discography');
      await tester.scrollUntilVisible(discography, 200, scrollable: _page);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Albums'))
            .selected,
        isTrue,
      );
      final albums = [
        'The King of Limbs',
        'In Rainbows',
        'Hail to the Thief',
        'OK Computer',
      ];
      final lefts = [
        for (final title in albums) tester.getTopLeft(find.text(title)).dx,
      ];
      for (var i = 1; i < lefts.length; i++) {
        expect(
          lefts[i],
          greaterThan(lefts[i - 1]),
          reason: '${albums[i]} after ${albums[i - 1]}',
        );
      }
      // What the library has is marked.
      expect(_markOn('OK Computer'), findsOneWidget);
      expect(_marked, findsOneWidget);

      // Singles, live albums and compilations have chips of their own.
      for (final (kind, release) in [
        ('Singles and EPs', 'Man of War'),
        ('Live', 'Live at The Astoria, London, 27/05/1994'),
        ('Compilations', '5 Album Set'),
      ]) {
        await tester.tap(find.widgetWithText(ChoiceChip, kind));
        await tester.pumpAndSettle();
        expect(find.text(release), findsOneWidget, reason: kind);
        expect(find.text('OK Computer'), findsNothing, reason: kind);
      }
      await tester.tap(find.widgetWithText(ChoiceChip, 'Singles and EPs'));
      await tester.pumpAndSettle();
      expect(find.text('Single'), findsNothing);
      expect(find.text('2017 · Single'), findsOneWidget);
    });

    testWidgets('a kind of release shows whole, as a grid, and back', (
      tester,
    ) async {
      await _openRadiohead(tester);
      await tester.scrollUntilVisible(
        find.text('Discography'),
        200,
        scrollable: _page,
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Show all'));
      await tester.pumpAndSettle();
      expect(find.byType(CoverGrid), findsOneWidget);
      expect(find.text('Show less'), findsOneWidget);
      await scrollTo(tester, find.text('Pablo Honey'));
      expect(find.text('Pablo Honey'), findsOneWidget);

      await scrollTo(tester, find.text('Show less'), up: true);
      await tester.tap(find.text('Show less'));
      await tester.pumpAndSettle();
      expect(find.byType(CoverGrid), findsNothing);
    });

    testWidgets('more of their popular songs show on asking', (tester) async {
      final album =
          jsonDecode(fixture('album_ok_computer.json')) as Map<String, dynamic>;
      final tracks = [
        for (final item in album['tracks'] as List<dynamic>)
          item as Map<String, dynamic>,
      ].take(7).toList();
      final server = FakeServer();
      for (final (index, track) in tracks.indexed) {
        server.playCounts[track['id'] as String] = 10 - index;
      }
      await _openRadiohead(tester, server: server);
      final fifth = tracks[4]['title'] as String;
      final sixth = tracks[5]['title'] as String;

      expect(find.text(fifth), findsOneWidget);
      expect(find.text(sixth), findsNothing);
      await scrollTo(tester, find.text('Show more'));
      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();
      await scrollTo(tester, find.text(sixth));
      expect(find.text(sixth), findsOneWidget);
    });

    testWidgets('its photo comes with whom to credit for it', (tester) async {
      const credit = 'Photo: Raph_PH, CC BY 4.0, via Wikimedia Commons';
      final server = FakeServer()
        ..pictures['artist:$radioheadMusicbrainzId'] = coverPng
        ..pictureCredits['artist:$radioheadMusicbrainzId'] = credit;

      await _openRadiohead(tester, server: server);

      expect(find.text(credit), findsOneWidget);
      final photo = tester.widget<ArtImage>(
        find.byWidgetPredicate(
          (widget) =>
              widget is ArtImage &&
              widget.source == const ArtSource.artist(radioheadMusicbrainzId) &&
              widget.size > 100,
        ),
      );
      expect(photo.circle, isTrue);
    });

    testWidgets('an album of theirs opens as the library has it, or as it '
        'is', (tester) async {
      final app = await _openRadiohead(tester);

      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      // The library's own page, with nothing looked up.
      expect(find.text('Paranoid Android'), findsOneWidget);
      expect(find.byTooltip('Album options'), findsOneWidget);
      expect(app.server.previews, isEmpty);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('The Bends'));
      await tester.pumpAndSettle();
      expect(app.server.previews, [_theBends]);

      // Back through the artist to the search.
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('On a Friday'), findsOneWidget);
    });

    testWidgets('their songs most played here lead the page', (tester) async {
      final server = FakeServer()
        ..playCounts[karmaPoliceTrackId] = 2
        ..playCounts[paranoidAndroidTrackId] = 5;

      final app = await _openRadiohead(tester, server: server);

      expect(find.text('Popular here'), findsOneWidget);
      final paranoid = tester.getTopLeft(find.text('Paranoid Android'));
      final karma = tester.getTopLeft(find.text('Karma Police'));
      expect(paranoid.dy, lessThan(karma.dy));
      expect(paranoid.dy, lessThan(tester.getTopLeft(find.text('Albums')).dy));

      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      expect(app.engine.queue, isNotEmpty);
      expect(
        _container(tester).read(playbackProvider).current!.track.id,
        paranoidAndroidTrackId,
      );
    });

    testWidgets('one only the library knows shows what it has of theirs', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await tester.tap(find.text('Fixtures'));
      await tester.pumpAndSettle();

      await _follow(tester, 'The Placeholders');

      expect(find.text('In your library'), findsOneWidget);
      expect(find.text('Fixtures'), findsOneWidget);
      // MusicBrainz is not asked about them.
      expect(app.server.artistPages, isEmpty);
    });

    testWidgets('offline, a page shows what the library has of theirs', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      _container(tester).read(onlineProvider.notifier).set(online: false);
      await tester.pumpAndSettle();

      await _follow(tester, 'Radiohead');

      expect(find.text('Radiohead'), findsOneWidget);
      expect(find.text('In your library'), findsOneWidget);
      expect(find.text('OK Computer'), findsOneWidget);
      expect(app.server.artistPages, isEmpty);
    });
  });

  group('names lead to their pages', () {
    testWidgets('the artist on an album page', (tester) async {
      final app = await pumpApp(tester, desktop);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();

      await _follow(tester, 'Radiohead');

      expect(app.server.artistPages, [radioheadMusicbrainzId]);
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);
      // In the library, where the album was.
      expect(_section(tester), Destination.library.index);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Paranoid Android'), findsOneWidget);
    });

    testWidgets('each artist of a song found, and its album', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _searchFor(tester, 'karma police', 'Songs');
      const easyStar = 'Easy Star All-Stars feat. Citizen Cope · on Radiodread';

      expect(find.textContaining(easyStar), findsOneWidget);
      await _follow(tester, 'Citizen Cope');
      expect(app.server.artistPages, ['9b21f670-8359-4e11-be1d-bf75b649a719']);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      await _follow(tester, 'OK Computer');
      // In the library, so its page there, without leaving search.
      expect(find.text('Paranoid Android'), findsOneWidget);
      expect(_section(tester), Destination.search.index);
      expect(app.server.previews, isEmpty);
    });

    testWidgets('what is playing, from the player', (tester) async {
      final app = await pumpApp(tester, desktop);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();

      final player = find.byType(NowPlayingBar);
      await _follow(tester, 'OK Computer', where: player);
      expect(find.text('Airbag'), findsOneWidget);
      expect(_section(tester), Destination.home.index);

      await _follow(tester, 'Radiohead', where: player);
      expect(app.server.artistPages, [radioheadMusicbrainzId]);
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);
    });

    testWidgets('on a phone, from the full player, which makes way', (
      tester,
    ) async {
      final app = await pumpApp(tester, phone);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);

      await _follow(tester, 'Radiohead', where: find.byType(FullPlayer));

      expect(find.byType(FullPlayer), findsNothing);
      expect(app.server.artistPages, [radioheadMusicbrainzId]);
      expect(tester.takeException(), isNull);
    });
  });

  group('a track menu', () {
    testWidgets('goes to the album and the artist of a favourite', (
      tester,
    ) async {
      final server = FakeServer()..favourites.add(karmaPoliceTrackId);
      final app = await pumpApp(tester, desktop, server: server);
      await tester.tap(
        find.descendant(
          of: find.byType(ChoiceChip),
          matching: find.text('Playlists'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Favourite songs'));
      await tester.pumpAndSettle();

      Future<void> choose(String item) async {
        await tester.tap(
          find.descendant(
            of: _row('Karma Police'),
            matching: find.byTooltip('More'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(item));
        await tester.pumpAndSettle();
      }

      await choose('Go to album');
      expect(inHeader('Radiohead · 1997'), findsOneWidget);
      // There, going to the album is no use.
      await scrollTo(tester, _row('Karma Police'));
      await tester.tap(
        find.descendant(
          of: _row('Karma Police'),
          matching: find.byTooltip('More'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Go to album'), findsNothing);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await choose('Go to artist');
      expect(app.server.artistPages, [radioheadMusicbrainzId]);
    });

    testWidgets('offline, still goes places, though nothing else', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      _container(tester).read(onlineProvider.notifier).set(online: false);
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: _row('Paranoid Android'),
          matching: find.byTooltip('More'),
        ),
      );
      await tester.pumpAndSettle();

      final item = tester.widget<PopupMenuItem<VoidCallback>>(
        find.ancestor(
          of: find.text('Add to playlist'),
          matching: find.byType(PopupMenuItem<VoidCallback>),
        ),
      );
      expect(item.enabled, isFalse);
      await tester.tap(find.text('Go to artist'));
      await tester.pumpAndSettle();
      expect(find.text('In your library'), findsOneWidget);
    });
  });

  testWidgets('back on a phone goes back a page at a time', (tester) async {
    await pumpApp(tester, phone);
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await _follow(tester, 'Radiohead');
    expect(find.text('Group · GB · Since 1991'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Paranoid Android'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Fixtures'), findsOneWidget);
    expect(find.byTooltip('Back'), findsNothing);
  });

  testWidgets('a release of theirs added since is marked', (tester) async {
    final app = await _openRadiohead(tester);
    final pabloHoney = find.text('Pablo Honey');
    await scrollTo(tester, pabloHoney);
    await tester.tap(pabloHoney);
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Add to library'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await scrollTo(tester, pabloHoney);

    expect(app.server.imports, [pabloHoneyMusicbrainzId]);
    expect(_markOn('Pablo Honey'), findsOneWidget);
    expect(_markOn('The Bends'), findsNothing);
  });
}
