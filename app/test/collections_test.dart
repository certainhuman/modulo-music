// Favourites and playlists, through the real app widgets against a fake
// server that keeps them the way the real one does.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/app.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// The row of the library showing [title], and something inside it.
Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile));

Finder _inRow(String title, Finder what) =>
    find.descendant(of: _row(title), matching: what);

const _favourite = 'Add to favourites';
const _unfavourite = 'Remove from favourites';

/// Switches the library to one of its lists, or opens the favourites,
/// which are first among the playlists.
Future<void> _show(WidgetTester tester, String view) async {
  // Back to the lists from whatever is open on top of them.
  while (find.byTooltip('Back').evaluate().isNotEmpty) {
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
  }
  await tester.tap(
    find.descendant(
      of: find.byType(ChoiceChip),
      matching: find.text(view == 'Favourites' ? 'Playlists' : view),
    ),
  );
  await tester.pumpAndSettle();
  if (view == 'Favourites') {
    await tester.tap(find.text('Favourite songs'));
    await tester.pumpAndSettle();
  }
}

/// Opens what the library shows as [title]: in a row, or as a cover.
Future<void> _open(WidgetTester tester, String title) async {
  await tester.tap(
    find
        .ancestor(
          of: find.text(title),
          matching: find.byWidgetPredicate(
            (widget) => widget is ListTile || widget is CoverTile,
          ),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

/// Picks [item] from the menu at the end of the row showing [title].
Future<void> _chooseFromMenu(
  WidgetTester tester,
  String title,
  String item,
) async {
  await tester.tap(_inRow(title, find.byTooltip('More')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

/// Fills in the dialog that asks for a playlist's name and confirms it.
Future<void> _giveName(WidgetTester tester, String name, String action) async {
  await tester.enterText(find.widgetWithText(TextField, 'Name'), name);
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, action));
  await tester.pumpAndSettle();
}

/// The titles of the rows on screen, top to bottom.
List<String?> _titles(WidgetTester tester) => [
  for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
    (tile.title! as Text).data,
];

PlaybackState _playback(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)))
        .read(playbackProvider);

/// The tracks the audio engine was given, by their IDs.
List<String> _queued(TestApp app) => [
  for (final url in app.engine.queue)
    url.pathSegments[url.pathSegments.length - 2],
];

void main() {
  group('favourites', () {
    testWidgets('a track is made a favourite from its row in an album', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _open(tester, 'OK Computer');

      await tester.tap(_inRow('Paranoid Android', find.byTooltip(_favourite)));
      await tester.pumpAndSettle();

      expect(app.server.favourites, [paranoidAndroidTrackId]);
      expect(
        _inRow('Paranoid Android', find.byTooltip(_unfavourite)),
        findsOneWidget,
      );
      // Only that one.
      expect(_inRow('Airbag', find.byTooltip(_favourite)), findsOneWidget);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await _show(tester, 'Favourites');

      expect(_titles(tester), ['Paranoid Android']);
      // Who made it, and on a wide screen its album in a column of its own.
      expect(
        _inRow('Paranoid Android', find.text('Radiohead')),
        findsOneWidget,
      );
      expect(
        _inRow('Paranoid Android', find.text('OK Computer')),
        findsOneWidget,
      );
    });

    testWidgets('a track without audio can be a favourite all the same', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _open(tester, 'OK Computer');

      await tester.tap(_inRow('Airbag', find.byTooltip(_favourite)));
      await tester.pumpAndSettle();

      expect(app.server.favourites, [airbagTrackId]);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await _show(tester, 'Favourites');
      expect(find.text('No audio'), findsOneWidget);
      expect(tester.widget<ListTile>(_row('Airbag')).enabled, isFalse);
    });

    testWidgets('the heart beside what is playing favourites it', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _open(tester, 'OK Computer');
      await tester.tap(_row('Paranoid Android'));
      await tester.pumpAndSettle();
      final onPlayer = find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byTooltip(_favourite),
      );

      await tester.tap(onPlayer);
      await tester.pumpAndSettle();

      expect(app.server.favourites, [paranoidAndroidTrackId]);
      // The row and the player show the same thing.
      expect(onPlayer, findsNothing);
      expect(find.byTooltip(_unfavourite), findsNWidgets(2));
      expect(
        _inRow('Paranoid Android', find.byTooltip(_unfavourite)),
        findsOneWidget,
      );
    });

    testWidgets('nothing is playing, so the player offers no heart', (
      tester,
    ) async {
      await pumpApp(tester, desktop);

      expect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byTooltip(_favourite),
        ),
        findsNothing,
      );
    });

    testWidgets('favourites list newest first and start empty', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _show(tester, 'Favourites');
      expect(find.text('No favourites yet'), findsOneWidget);

      await _show(tester, 'Albums');
      await _open(tester, 'OK Computer');
      await tester.tap(_inRow('Airbag', find.byTooltip(_favourite)));
      await tester.pumpAndSettle();
      await scrollTo(tester, find.text('Karma Police'));
      await tester.tap(_inRow('Karma Police', find.byTooltip(_favourite)));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await _show(tester, 'Favourites');

      expect(_titles(tester), ['Karma Police', 'Airbag']);
      expect(app.server.favourites, [karmaPoliceTrackId, airbagTrackId]);
    });

    testWidgets('favourites play as a list from the one tapped, skipping '
        'what has no audio', (tester) async {
      final server = FakeServer()
        ..favourites.addAll([
          nightDriveTrackId,
          airbagTrackId,
          paranoidAndroidTrackId,
        ]);
      final app = await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Favourites');
      expect(_titles(tester), ['Night Drive', 'Airbag', 'Paranoid Android']);
      expect(
        _inRow('Night Drive', find.text('The Placeholders')),
        findsOneWidget,
      );
      expect(_inRow('Night Drive', find.text('Fixtures')), findsOneWidget);

      await tester.tap(_row('Paranoid Android'));
      await tester.pumpAndSettle();

      expect(_queued(app), [nightDriveTrackId, paranoidAndroidTrackId]);
      final playback = _playback(tester);
      expect(playback.current!.track.title, 'Paranoid Android');
      expect(playback.current!.albumTitle, 'OK Computer');
      expect(playback.hasPrevious, isTrue);
      expect(playback.hasNext, isFalse);

      // The one without audio cannot be tapped into playing.
      await tester.tap(_row('Airbag'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(_playback(tester).current!.track.title, 'Paranoid Android');
    });

    testWidgets('taking the heart off a favourite takes it off the list', (
      tester,
    ) async {
      final server = FakeServer()
        ..favourites.addAll([nightDriveTrackId, paranoidAndroidTrackId]);
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Favourites');

      await tester.tap(_inRow('Night Drive', find.byTooltip(_unfavourite)));
      await tester.pumpAndSettle();

      expect(_titles(tester), ['Paranoid Android']);
      expect(server.favourites, [paranoidAndroidTrackId]);
    });

    testWidgets('a change the server refuses is undone and explained', (
      tester,
    ) async {
      final server = FakeServer()..collectionsBroken = true;
      await pumpApp(tester, desktop, server: server);
      await _open(tester, 'OK Computer');

      await tester.tap(_inRow('Airbag', find.byTooltip(_favourite)));
      await tester.pumpAndSettle();

      expect(find.text('Internal error.'), findsOneWidget);
      expect(_inRow('Airbag', find.byTooltip(_favourite)), findsOneWidget);
      expect(server.favourites, isEmpty);
    });
  });

  group('playlists', () {
    testWidgets('a playlist is made and starts empty', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _show(tester, 'Playlists');
      expect(_titles(tester), ['Favourite songs', 'New playlist']);

      await tester.tap(find.text('New playlist'));
      await tester.pumpAndSettle();
      // No name, no playlist.
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Create'))
            .onPressed,
        isNull,
      );
      await _giveName(tester, '  Running ', 'Create');

      expect(app.server.playlists.single.name, 'Running');
      expect(_titles(tester), ['Favourite songs', 'New playlist', 'Running']);
      expect(_inRow('Running', find.text('No tracks')), findsOneWidget);

      await _open(tester, 'Running');
      expect(find.text('Nothing in this playlist yet'), findsOneWidget);
      expect(find.byTooltip('Back'), findsOneWidget);
    });

    testWidgets('a name that is taken is refused with the reason', (
      tester,
    ) async {
      final server = FakeServer()..addPlaylist('Running');
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');

      await tester.tap(find.text('New playlist'));
      await tester.pumpAndSettle();
      await _giveName(tester, 'running', 'Create');

      expect(
        find.text('You already have a playlist with that name.'),
        findsOneWidget,
      );
      expect(server.playlists, hasLength(1));
    });

    testWidgets('a track goes into a playlist from the menu on its row', (
      tester,
    ) async {
      final server = FakeServer();
      final running = server.addPlaylist('Running');
      server.addPlaylist('Dinner', [nightDriveTrackId]);
      await pumpApp(tester, desktop, server: server);
      await _open(tester, 'OK Computer');

      await _chooseFromMenu(tester, 'Paranoid Android', 'Add to playlist');

      // The sheet says what is being added and lists where it can go.
      expect(find.text('Add "Paranoid Android" to'), findsOneWidget);
      expect(_inRow('Dinner', find.text('1 track')), findsOneWidget);
      await tester.tap(find.text('Running'));
      await tester.pumpAndSettle();

      expect(running.trackIds, [paranoidAndroidTrackId]);
      expect(
        find.text('Added "Paranoid Android" to "Running".'),
        findsOneWidget,
      );
      // The sheet has gone and the album is still there.
      expect(find.text('Add "Paranoid Android" to'), findsNothing);
      expect(find.byTooltip('Back'), findsOneWidget);
    });

    testWidgets('a track goes into a playlist made on the spot', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _open(tester, 'OK Computer');

      await _chooseFromMenu(tester, 'Airbag', 'Add to playlist');
      await tester.tap(find.text('New playlist'));
      await tester.pumpAndSettle();
      await _giveName(tester, 'Slow', 'Create');

      final slow = app.server.playlists.single;
      expect(slow.name, 'Slow');
      expect(slow.trackIds, [airbagTrackId]);
      expect(find.text('Added "Airbag" to "Slow".'), findsOneWidget);
    });

    testWidgets('backing out of the name leaves everything as it was', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _open(tester, 'OK Computer');

      await _chooseFromMenu(tester, 'Airbag', 'Add to playlist');
      await tester.tap(find.text('New playlist'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(app.server.playlists, isEmpty);
      expect(find.textContaining('Added'), findsNothing);
    });

    testWidgets('a playlist shows its tracks and plays from the one tapped', (
      tester,
    ) async {
      final server = FakeServer()
        ..addPlaylist('Mix', [
          nightDriveTrackId,
          airbagTrackId,
          paranoidAndroidTrackId,
          nightDriveTrackId,
        ]);
      final app = await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      expect(_inRow('Mix', find.text('4 tracks')), findsOneWidget);

      await _open(tester, 'Mix');

      expect(_titles(tester), [
        'Night Drive',
        'Airbag',
        'Paranoid Android',
        'Night Drive',
      ]);
      expect(find.text('4 tracks'), findsOneWidget);

      // The second "Night Drive", which is the last thing in the playlist,
      // by its title: the middle of a wide row is its album's link.
      await tester.tap(
        find.descendant(
          of: _row('Night Drive').last,
          matching: find.text('Night Drive'),
        ),
      );
      await tester.pumpAndSettle();

      expect(_queued(app), [
        nightDriveTrackId,
        paranoidAndroidTrackId,
        nightDriveTrackId,
      ]);
      final playback = _playback(tester);
      expect(playback.index, 2);
      expect(playback.hasNext, isFalse);
    });

    testWidgets('one place is removed from a playlist, not every copy', (
      tester,
    ) async {
      final server = FakeServer();
      final mix = server.addPlaylist('Mix', [
        paranoidAndroidTrackId,
        nightDriveTrackId,
        paranoidAndroidTrackId,
      ]);
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      await _open(tester, 'Mix');

      await tester.tap(
        find
            .descendant(
              of: _row('Paranoid Android').first,
              matching: find.byTooltip('More'),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from this playlist'));
      await tester.pumpAndSettle();

      expect(_titles(tester), ['Night Drive', 'Paranoid Android']);
      expect(mix.trackIds, [nightDriveTrackId, paranoidAndroidTrackId]);
      expect(find.text('2 tracks'), findsOneWidget);
    });

    testWidgets('dragging a track by its handle moves it', (tester) async {
      final server = FakeServer();
      final mix = server.addPlaylist('Mix', [
        nightDriveTrackId,
        airbagTrackId,
        paranoidAndroidTrackId,
      ]);
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      await _open(tester, 'Mix');
      final handles = find.byTooltip('Drag to move');
      expect(handles, findsNWidgets(3));

      // The first, dragged well past the last.
      await tester.drag(handles.first, const Offset(0, 500));
      await tester.pumpAndSettle();

      expect(_titles(tester), ['Airbag', 'Paranoid Android', 'Night Drive']);
      expect(mix.trackIds, [
        airbagTrackId,
        paranoidAndroidTrackId,
        nightDriveTrackId,
      ]);

      // And the last, dragged back above the first.
      await tester.drag(handles.last, const Offset(0, -500));
      await tester.pumpAndSettle();

      expect(_titles(tester), ['Night Drive', 'Airbag', 'Paranoid Android']);
      expect(mix.trackIds.first, nightDriveTrackId);
    });

    testWidgets('a move the server refuses is put back and explained', (
      tester,
    ) async {
      final server = FakeServer();
      final mix = server.addPlaylist('Mix', [
        nightDriveTrackId,
        paranoidAndroidTrackId,
      ]);
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      await _open(tester, 'Mix');
      server.collectionsBroken = true;

      await tester.drag(
        find.byTooltip('Drag to move').first,
        const Offset(0, 500),
      );
      await tester.pumpAndSettle();

      expect(find.text('Internal error.'), findsOneWidget);
      expect(_titles(tester), ['Night Drive', 'Paranoid Android']);
      expect(mix.trackIds, [nightDriveTrackId, paranoidAndroidTrackId]);
    });

    testWidgets('a playlist is renamed', (tester) async {
      final server = FakeServer();
      final mix = server.addPlaylist('Mix', [nightDriveTrackId]);
      server.addPlaylist('Dinner');
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      await _open(tester, 'Mix');

      await tester.tap(find.byTooltip('Playlist options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();
      // The dialog starts from the name it has.
      expect(
        tester
            .widget<TextField>(find.widgetWithText(TextField, 'Name'))
            .controller!
            .text,
        'Mix',
      );
      await _giveName(tester, 'Morning', 'Rename');

      expect(mix.name, 'Morning');
      expect(find.text('Morning'), findsOneWidget);
      expect(find.text('Mix'), findsNothing);

      // Not to a name another playlist has.
      await tester.tap(find.byTooltip('Playlist options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();
      await _giveName(tester, 'Dinner', 'Rename');

      expect(
        find.text('You already have a playlist with that name.'),
        findsOneWidget,
      );
      expect(mix.name, 'Morning');
    });

    testWidgets('a playlist is deleted only after asking', (tester) async {
      final server = FakeServer()
        ..addPlaylist('Mix', [nightDriveTrackId])
        ..addPlaylist('Dinner');
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      await _open(tester, 'Mix');
      Future<void> askToDelete() async {
        await tester.tap(find.byTooltip('Playlist options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
      }

      await askToDelete();
      expect(find.text('Delete "Mix"?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(server.playlists, hasLength(2));
      expect(find.byTooltip('Back'), findsOneWidget);

      await askToDelete();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(server.playlists.single.name, 'Dinner');
      // Back among the playlists, without it.
      expect(_titles(tester), ['Favourite songs', 'New playlist', 'Dinner']);
    });

    testWidgets('a playlist changed elsewhere is up to date when reopened', (
      tester,
    ) async {
      final server = FakeServer();
      final mix = server.addPlaylist('Mix', [nightDriveTrackId]);
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      await _open(tester, 'Mix');
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      // Another device adds a track.
      mix.entries.add(('entry-elsewhere', paranoidAndroidTrackId));
      await _open(tester, 'Mix');

      expect(_titles(tester), ['Night Drive', 'Paranoid Android']);
    });
  });

  group('finding your way', () {
    testWidgets('the library stays on the list it was showing', (tester) async {
      final server = FakeServer()..addPlaylist('Mix');
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');

      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();
      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();

      expect(_titles(tester), ['Favourite songs', 'New playlist', 'Mix']);
    });

    testWidgets('each section keeps the pages opened in it', (tester) async {
      final server = FakeServer()..addPlaylist('Mix');
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      await _open(tester, 'Mix');

      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      await tester.tap(chip('Albums'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'radiohead');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(
        _inRow('OK Computer', find.byTooltip('Open "OK Computer"')),
      );
      await tester.pumpAndSettle();
      expect(inHeader('Radiohead · 1997'), findsOneWidget);

      // The library still has its playlist open.
      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();
      expect(find.text('Mix'), findsOneWidget);
      expect(find.text('Nothing in this playlist yet'), findsOneWidget);

      // And search its album, which going back from leads to the results.
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      expect(inHeader('Radiohead · 1997'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Pablo Honey'), findsOneWidget);
      expect(find.byTooltip('Back'), findsNothing);
    });

    testWidgets('choosing the section on screen goes back to its top', (
      tester,
    ) async {
      final server = FakeServer()..addPlaylist('Mix');
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      await _open(tester, 'Mix');

      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Back'), findsNothing);
      expect(_titles(tester), ['Favourite songs', 'New playlist', 'Mix']);
    });

    testWidgets('whoever signs in next starts with nothing open, at the list '
        'chosen on this device', (tester) async {
      final server = FakeServer()..addPlaylist('Mix');
      await pumpApp(tester, desktop, server: server);
      await _show(tester, 'Playlists');
      await _open(tester, 'Mix');
      await openSettings(tester);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      await tester.enterText(field('Username'), 'admin');
      await tester.enterText(field('Password'), FakeServer.adminPassword);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Back'), findsNothing);
      expect(find.text('Favourite songs'), findsOneWidget);
      expect(find.text('Mix'), findsOneWidget);
    });
  });

  group('on a phone', () {
    testWidgets('the lists and a playlist fit', (tester) async {
      final server = FakeServer()
        ..favourites.addAll([nightDriveTrackId, airbagTrackId])
        ..addPlaylist('A playlist with rather a long name for a phone', [
          nightDriveTrackId,
          airbagTrackId,
          paranoidAndroidTrackId,
        ]);
      await pumpApp(tester, phone, server: server);
      expect(tester.takeException(), isNull);

      await _show(tester, 'Favourites');
      expect(tester.takeException(), isNull);
      expect(_titles(tester), ['Night Drive', 'Airbag']);

      await _show(tester, 'Playlists');
      expect(tester.takeException(), isNull);
      await _open(tester, 'A playlist with rather a long name for a phone');
      expect(tester.takeException(), isNull);
      // The last row is under the playlist's header, down the page.
      await scrollTo(tester, find.text('Paranoid Android'));
      expect(find.byTooltip('Drag to move'), findsNWidgets(3));
    });

    testWidgets('the player has the heart and the playlists under the thumb', (
      tester,
    ) async {
      final server = FakeServer();
      final running = server.addPlaylist('Running');
      await pumpApp(tester, phone, server: server);
      await _open(tester, 'Fixtures');
      await tester.tap(_row('Night Drive'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // The mini player has a heart of its own.
      await tester.tap(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byTooltip(_favourite),
        ),
      );
      await tester.pumpAndSettle();
      expect(server.favourites, [nightDriveTrackId]);

      // Opening the full player: the same heart, now filled, at its foot.
      await tester.tap(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.text('Night Drive'),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final sheet = find.byType(FullPlayer);
      await tester.tap(
        find.descendant(of: sheet, matching: find.byTooltip(_unfavourite)),
      );
      await tester.pumpAndSettle();
      expect(server.favourites, isEmpty);

      // Adding to a playlist from there: the list comes up over the player.
      await tester.tap(
        find.descendant(of: sheet, matching: find.byTooltip('Add to playlist')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Add "Night Drive" to'), findsOneWidget);
      await tester.tap(find.text('Running'));
      await tester.pumpAndSettle();

      expect(running.trackIds, [nightDriveTrackId]);
      expect(find.text('Added "Night Drive" to "Running".'), findsOneWidget);
    });
  });

  group('without the server', () {
    /// Runs the app online long enough to look at the favourites and at a
    /// playlist, then starts it again over what that saved, with the
    /// server unreachable.
    Future<TestApp> restartOffline(WidgetTester tester) async {
      final online = FakeServer()
        ..favourites.addAll([nightDriveTrackId, paranoidAndroidTrackId])
        ..addPlaylist('Mix', [paranoidAndroidTrackId, nightDriveTrackId]);
      final first = await pumpApp(tester, desktop, server: online);
      await _show(tester, 'Favourites');
      await _show(tester, 'Playlists');
      await _open(tester, 'Mix');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      // The same server, out of reach for now.
      final server = FakeServer()
        ..favourites.addAll(online.favourites)
        ..addPlaylist('Mix', [paranoidAndroidTrackId, nightDriveTrackId])
        ..unreachable = true;
      return pumpApp(
        tester,
        desktop,
        server: server,
        prepare: (app) async =>
            app.offline.documents.addAll(first.offline.documents),
      );
    }

    testWidgets('favourites show from the saved copy', (tester) async {
      await restartOffline(tester);
      expect(find.textContaining('Offline.'), findsOneWidget);

      await _show(tester, 'Favourites');

      expect(_titles(tester), ['Night Drive', 'Paranoid Android']);
      // Nothing was downloaded, so nothing can be played.
      expect(mark(Availability.notDownloaded), findsNWidgets(2));
    });

    testWidgets('a heart changed offline reaches the server when it is back', (
      tester,
    ) async {
      final app = await restartOffline(tester);
      await _show(tester, 'Favourites');

      await tester.tap(_inRow('Night Drive', find.byTooltip(_unfavourite)));
      await tester.pumpAndSettle();

      // Shown at once, and kept on the device until the server has it.
      expect(_titles(tester), ['Paranoid Android']);
      expect(app.server.favourites, hasLength(2));
      final waiting = app.offline.documents['outbox']!['items'] as List;
      expect(waiting, hasLength(1));

      // The app looks for the server again a few seconds after losing it,
      // and less often the longer it is gone.
      app.server.unreachable = false;
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();

      expect(find.textContaining('Offline.'), findsNothing);
      expect(app.server.favourites, [paranoidAndroidTrackId]);
      expect(app.offline.documents['outbox']!['items'], isEmpty);
      expect(_titles(tester), ['Paranoid Android']);
    });

    testWidgets('playlists show from the saved copy and cannot be changed', (
      tester,
    ) async {
      await restartOffline(tester);

      await _show(tester, 'Playlists');
      // Making one needs the server.
      expect(_titles(tester), ['Favourite songs', 'Mix']);
      await _open(tester, 'Mix');

      expect(_titles(tester), ['Paranoid Android', 'Night Drive']);
      expect(find.byTooltip('Drag to move'), findsNothing);
      // Its songs can still be queued, but it cannot be changed.
      await tester.tap(find.byTooltip('Playlist options'));
      await tester.pumpAndSettle();
      bool enabled(String entry) => tester
          .widget<PopupMenuItem<VoidCallback>>(
            find.ancestor(
              of: find.text(entry),
              matching: find.byType(PopupMenuItem<VoidCallback>),
            ),
          )
          .enabled;
      expect(enabled('Play next'), isTrue);
      for (final change in ['Rename', 'Share…', 'Delete']) {
        expect(enabled(change), isFalse, reason: change);
      }
    });
  });
}
