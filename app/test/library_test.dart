// Each person's own library: its albums, artists and songs, put in order,
// filtered and shown as covers or a list; adding to it and taking out of
// it; and following artists.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/widgets/cover_grid.dart';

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
  await tester.tap(
    find.descendant(of: find.byType(ChoiceChip), matching: find.text(view)),
  );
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
  await tester.tap(find.byTooltip('Order'));
  await tester.pumpAndSettle();
  await tester.tap(
    find.widgetWithText(CheckedPopupMenuItem<VoidCallback>, order),
  );
  await tester.pumpAndSettle();
}

Future<void> _filter(WidgetTester tester, String words) async {
  await tester.enterText(find.byType(TextField), words);
  await tester.pumpAndSettle();
}

void main() {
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

      await tester.tap(find.byTooltip('Show as a list'));
      await tester.pumpAndSettle();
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

    testWidgets(
      'in a narrow window on a desktop, keep their buttons',
      (tester) async {
        await pumpApp(tester, phone);
        expect(find.byTooltip('Album options'), findsWidgets);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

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
      await tester.tap(chip('Albums'));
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

      await tester.tap(
        find.byTooltip('Only what is downloaded to this device'),
      );
      await tester.pumpAndSettle();

      expect(_shown(tester), ['OK Computer']);
    });

    testWidgets('offline, only those downloaded to the device', (tester) async {
      await pumpApp(tester, desktop);
      _container(tester).read(onlineProvider.notifier).set(online: false);
      await tester.pumpAndSettle();

      expect(find.text('Nothing is downloaded to this device'), findsOneWidget);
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
  });

  group('albums the catalog has', () {
    FakeServer withoutOkComputer() =>
        FakeServer()..librariesOf['admin'] = [(fixturesAlbumId, 2000)];

    testWidgets('are added from a search at once', (tester) async {
      final server = withoutOkComputer();
      await pumpApp(tester, desktop, server: server);
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      await tester.tap(chip('Albums'));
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
      await tester.tap(chip('Albums'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'radiohead');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      expect(find.text('Paranoid Android'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Add to library'));
      await tester.pumpAndSettle();

      expect(server.libraryChanges, ['save $okComputerAlbumId']);
      expect(find.text('Add to library'), findsNothing);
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
      await tester.tap(chip('Albums'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'radiohead');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(chip('Artists'));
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

  testWidgets('favourite songs are first among the playlists', (tester) async {
    final server = FakeServer()..favourites.add(airbagTrackId);
    await pumpApp(tester, desktop, server: server);
    await _show(tester, 'Playlists');
    expect(find.text('1 track'), findsOneWidget);

    await tester.tap(find.text('Favourite songs'));
    await tester.pumpAndSettle();

    expect(find.text('Airbag'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('New playlist'), findsOneWidget);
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
}
