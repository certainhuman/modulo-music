// Collections: albums and playlists gathered under a name and shared with
// others on the server, through the real app against a fake server that
// keeps them as the real one does.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/features/collections/collections_state.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/shelf.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// The administrator's "Late night drives", their "Road trip" holding OK
/// Computer, Fixtures and it, shared for everyone to listen to, and their
/// "Sunday morning" holding Fixtures; and alex's "Christmas", which
/// everyone may change, and "Kids", shared with the administrator to
/// listen to, holding alex's own playlist "Singalongs".
FakeServer _world() {
  final server = FakeServer();
  final drives = server.addPlaylist('Late night drives', [
    airbagTrackId,
    nightDriveTrackId,
  ]);
  server.addCollection(
    'Road trip',
    albums: [okComputerAlbumId, fixturesAlbumId],
    playlists: [drives.id],
    everyone: 'listen',
  );
  server.addCollection('Sunday morning', albums: [fixturesAlbumId]);
  server.addCollection(
    'Christmas',
    owner: 'alex',
    albums: [okComputerAlbumId],
    everyone: 'change',
  );
  final singalongs = FakePlaylist('playlist-singalongs', 'Singalongs')
    ..entries.add(('entry-singalongs', karmaPoliceTrackId));
  server.playlistsOf.putIfAbsent('alex', () => []).add(singalongs);
  server
          .addCollection('Kids', owner: 'alex', playlists: [singalongs.id])
          .people['admin'] =
      'listen';
  return server;
}

FakeCollection _named(FakeServer server, String name) =>
    server.collections.firstWhere((collection) => collection.name == name);

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

/// The library's own chip, rather than the sidebar's.
Future<void> _showList(WidgetTester tester, String label) async {
  await tester.tap(
    find
        .descendant(of: find.byType(LibraryPage), matching: find.text(label))
        .first,
  );
  await tester.pumpAndSettle();
}

Future<void> _openCollection(WidgetTester tester, String name) async {
  await _showList(tester, 'Collections');
  // Found by name, as there may be more than the window holds.
  await filterLibrary(tester, name);
  await tester.pumpAndSettle();
  await tester.tap(find.bySemanticsLabel('Open "$name"'));
  await tester.pumpAndSettle();
}

/// Shows a collection's page as rows rather than covers.
Future<void> _asList(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Show as a list'));
  await tester.pumpAndSettle();
}

/// A row of an open desktop menu, or of the chooser beside one.
Finder _item(String label) => find.byWidgetPredicate(
  (widget) => switch (widget) {
    MenuItemButton(child: Text(:final data)) ||
    SubmenuButton(child: Text(:final data)) => data == label,
    _ => false,
  },
);

/// The titles of a collection's rows, top to bottom.
List<String> _rows(WidgetTester tester) {
  final titles = [
    for (final element
        in find
            .descendant(
              of: find.byType(SliverReorderableList),
              matching: find.byType(Text),
            )
            .evaluate())
      (element.widget as Text).data ?? '',
  ];
  // Each row's title, then what it is.
  return [for (var index = 0; index < titles.length; index += 2) titles[index]];
}

/// A mouse that comes to rest before it clicks, so what shows on hover
/// has shown.
class _Mouse {
  _Mouse._(this._tester, this._gesture);

  static Future<_Mouse> plugIn(WidgetTester tester) async {
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    return _Mouse._(tester, gesture);
  }

  final WidgetTester _tester;
  final TestGesture _gesture;

  Future<void> pointAt(Finder target) async {
    await _gesture.moveTo(_tester.getCenter(target));
    await _tester.pump(const Duration(milliseconds: 500));
    await _tester.pumpAndSettle();
  }

  Future<void> click(Finder target) async {
    await pointAt(target);
    await _gesture.down(_tester.getCenter(target));
    await _gesture.up();
    await _tester.pumpAndSettle();
  }

  Future<void> rightClick(Finder target) async {
    await pointAt(target);
    final at = _tester.getCenter(target);
    await _gesture.removePointer();
    final right = await _tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await right.addPointer(location: at);
    await right.down(at);
    await right.up();
    await right.removePointer();
    await _gesture.addPointer(location: at);
    await _tester.pumpAndSettle();
  }
}

void main() {
  group('the library', () {
    testWidgets('shows a shelf of collections first, all together', (
      tester,
    ) async {
      await pumpApp(
        tester,
        desktop,
        server: _world(),
        libraryView: LibraryView.all,
      );

      final collections = find.widgetWithText(Shelf, 'Collections');
      expect(collections, findsOneWidget);
      expect(
        tester.getTopLeft(collections).dy,
        lessThan(tester.getTopLeft(find.widgetWithText(Shelf, 'Playlists')).dy),
      );
      for (final name in ['Road trip', 'Sunday morning', 'Christmas', 'Kids']) {
        expect(
          find.descendant(of: collections, matching: find.text(name)),
          findsOneWidget,
        );
      }
      // Their own say what they hold; others', whose they are.
      expect(find.text('2 albums, 1 playlist'), findsOneWidget);
      expect(find.text('From alex'), findsNWidgets(2));
    });

    testWidgets('lists each collection as a shelf of what is in it', (
      tester,
    ) async {
      await pumpApp(tester, desktop, server: _world());
      await _showList(tester, 'Collections');

      final roadTrip = find.widgetWithText(Shelf, 'Road trip');
      for (final title in ['OK Computer', 'Fixtures', 'Late night drives']) {
        expect(
          find.descendant(of: roadTrip, matching: find.text(title)),
          findsOneWidget,
        );
      }
      expect(find.text('New collection'), findsOneWidget);

      // The filter finds them by name.
      await filterLibrary(tester, 'sunday');
      await tester.pumpAndSettle();
      expect(find.widgetWithText(Shelf, 'Sunday morning'), findsOneWidget);
      expect(roadTrip, findsNothing);
    });

    testWidgets('makes a new collection and opens it', (tester) async {
      final server = _world();
      await pumpApp(tester, desktop, server: server);
      await _showList(tester, 'Collections');

      await tester.tap(find.text('New collection'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Rainy');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();

      expect(_named(server, 'Rainy').owner, 'admin');
      expect(find.text('Rainy'), findsWidgets);
      expect(find.text('Nothing in this collection yet'), findsOneWidget);
    });
  });

  group('a collection', () {
    testWidgets('shows its albums and playlists as covers, or as rows, as '
        'chosen', (tester) async {
      await pumpApp(tester, desktop, server: _world());
      await _openCollection(tester, 'Road trip');

      // Covers, until rows are chosen.
      for (final title in ['OK Computer', 'Fixtures', 'Late night drives']) {
        expect(find.widgetWithText(CoverTile, title), findsOneWidget);
      }
      expect(find.byTooltip('Drag to reorder'), findsNothing);
      await _asList(tester);
      expect(find.byType(CoverTile), findsNothing);
      expect(find.byTooltip('Drag to reorder'), findsNWidgets(3));

      // Remembered for the next one opened.
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Open "Road trip"'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Show as covers'), findsOneWidget);
    });

    testWidgets("each one's menu is its own, and takes it out of the "
        'collection', (tester) async {
      final server = _world();
      await pumpApp(tester, desktop, server: server);
      await _openCollection(tester, 'Road trip');
      final mouse = await _Mouse.plugIn(tester);

      await mouse.rightClick(find.text('OK Computer').last);
      for (final entry in [
        'Play next',
        'Add to playlist',
        'Add to collection',
        'Go to artist',
        'Remove from this collection',
      ]) {
        expect(_item(entry), findsOneWidget, reason: entry);
      }
      await mouse.click(_item('Remove from this collection'));
      expect(
        [for (final item in _named(server, 'Road trip').items) item.album],
        [fixturesAlbumId, null],
      );
      expect(find.widgetWithText(CoverTile, 'OK Computer'), findsNothing);

      // A playlist's menu is a playlist's.
      await mouse.rightClick(find.text('Late night drives').last);
      expect(_item('Rename'), findsOneWidget);
      expect(_item('Remove from this collection'), findsOneWidget);
    });

    testWidgets('lists its albums and playlists in its order, and plays all '
        'of them', (tester) async {
      await pumpApp(tester, desktop, server: _world());
      await _openCollection(tester, 'Road trip');
      await _asList(tester);

      expect(_rows(tester), ['OK Computer', 'Fixtures', 'Late night drives']);
      expect(find.text('Album · Radiohead · 1997'), findsOneWidget);
      expect(
        find.textContaining('Shared with everyone', findRichText: true),
        findsWidgets,
      );

      await tester.tap(find.byTooltip('Play Road trip'));
      await tester.pumpAndSettle();
      // From the first song that can be played, to the playlist's last.
      final queue = _container(tester).read(playbackProvider).queue;
      expect(queue.first.track.title, 'Paranoid Android');
      expect(queue.last.track.title, 'Night Drive');
      expect(queue.map((item) => item.albumTitle).toSet(), {
        'OK Computer',
        'Fixtures',
      });
    });

    testWidgets('as rows, they are moved by dragging and taken out from '
        'their menus', (tester) async {
      final server = _world();
      final sunday = _named(server, 'Sunday morning');
      sunday.items.add((
        id: 'item-ok',
        album: okComputerAlbumId,
        playlist: null,
        by: 'admin',
      ));
      await pumpApp(tester, desktop, server: server);
      await _openCollection(tester, 'Sunday morning');
      await _asList(tester);
      expect(find.text('Add an album or playlist'), findsNothing);
      expect(_rows(tester), ['Fixtures', 'OK Computer']);

      // Dragged first.
      await tester.drag(
        find.byTooltip('Drag to reorder').last,
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
      expect(
        [for (final item in sunday.items) item.album],
        [okComputerAlbumId, fixturesAlbumId],
      );
      expect(_rows(tester), ['OK Computer', 'Fixtures']);

      // Taken out from its menu.
      final mouse = await _Mouse.plugIn(tester);
      await mouse.click(find.byTooltip('More').last);
      await mouse.click(_item('Remove from this collection'));
      expect(
        [for (final item in sunday.items) item.album],
        [okComputerAlbumId],
      );
      expect(_rows(tester), ['OK Computer']);
    });

    testWidgets('is shared in place by its owner: everyone, and each person '
        'over that', (tester) async {
      final server = _world();
      final trip = _named(server, 'Road trip');
      await pumpApp(tester, desktop, server: server);
      await _openCollection(tester, 'Road trip');
      final mouse = await _Mouse.plugIn(tester);

      await mouse.click(find.byTooltip('Collection options'));
      await mouse.click(_item('Share'));
      expect(find.text('Who can see it'), findsOneWidget);
      expect(
        find.text('They can play it, and the playlists of yours in it.'),
        findsOneWidget,
      );

      final everyone = find.byType(SegmentedButton<CollectionLevel>).first;
      await tester.tap(
        find.descendant(of: everyone, matching: find.text('Change')),
      );
      await tester.pumpAndSettle();
      expect(trip.everyone, 'change');

      // alex goes by everyone's, until given a level of their own.
      expect(
        find.descendant(
          of: find.ancestor(
            of: find.text('alex'),
            matching: find.byType(InkWell),
          ),
          matching: find.text('Change'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('alex'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(SegmentedButton<CollectionLevel>).last,
          matching: find.text('Not shared'),
        ),
      );
      await tester.pumpAndSettle();
      expect(trip.people, {'alex': 'none'});

      // The same as everyone's again is everyone's.
      await tester.tap(
        find.descendant(
          of: find.byType(SegmentedButton<CollectionLevel>).last,
          matching: find.text('Change'),
        ),
      );
      await tester.pumpAndSettle();
      expect(trip.people, isEmpty);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Who can see it'), findsNothing);
    });

    testWidgets('shared to listen to has nothing to change, and can be '
        'removed', (tester) async {
      final server = _world();
      await pumpApp(tester, desktop, server: server);
      await _openCollection(tester, 'Kids');
      await _asList(tester);

      expect(
        find.textContaining('From alex', findRichText: true),
        findsWidgets,
      );
      expect(find.byTooltip('Drag to reorder'), findsNothing);

      // A playlist alex put in it is theirs to share: it opens, to listen.
      expect(find.text('Playlist · From alex · 1 track'), findsOneWidget);
      await tester.tap(find.text('Singalongs'));
      await tester.pumpAndSettle();
      expect(find.text('Karma Police'), findsOneWidget);
      // It is not among the administrator's playlists to remove.
      expect(find.byTooltip('Remove "Singalongs"'), findsNothing);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Remove "Kids"'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pumpAndSettle();
      expect(_named(server, 'Kids').people['admin'], 'none');
      expect(find.widgetWithText(Shelf, 'Kids'), findsNothing);
    });

    testWidgets('downloads what is in it, and lets go of what it took', (
      tester,
    ) async {
      final server = _world();
      await pumpApp(tester, desktop, server: server);
      final downloads = _container(tester);
      // Fixtures was downloaded on its own first.
      await _showList(tester, 'Albums');
      await tester.tap(find.text('Fixtures'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Download album'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      await _openCollection(tester, 'Road trip');
      await tester.tap(find.byTooltip('Download collection'));
      await tester.pumpAndSettle();
      final trip = _named(server, 'Road trip');
      var state = downloads.read(downloadsProvider);
      expect(
        state.wanted.keys,
        containsAll([okComputerAlbumId, fixturesAlbumId]),
      );
      final drives = server.playlists.single.id;
      expect(state.playlists.keys, [drives]);
      expect(state.collections[trip.id]!.own, {
        'album:$okComputerAlbumId',
        'playlist:$drives',
      });

      await tester.tap(find.byTooltip('Remove download').first);
      await tester.pumpAndSettle();
      state = downloads.read(downloadsProvider);
      expect(state.collections, isEmpty);
      // What it took goes; what was downloaded on its own stays.
      expect(state.wanted.keys, [fixturesAlbumId]);
      expect(state.playlists, isEmpty);
    });
  });

  testWidgets('a downloaded collection deleted elsewhere lets go of its '
      'download', (tester) async {
    final server = _world();
    await pumpApp(tester, desktop, server: server);
    final container = _container(tester);
    await _openCollection(tester, 'Sunday morning');
    await tester.tap(find.byTooltip('Download collection'));
    await tester.pumpAndSettle();
    expect(container.read(downloadsProvider).wanted.keys, [fixturesAlbumId]);

    server.collections.remove(_named(server, 'Sunday morning'));
    container.invalidate(collectionsProvider);
    await tester.pumpAndSettle();

    final state = container.read(downloadsProvider);
    expect(state.collections, isEmpty);
    expect(state.wanted, isEmpty);
  });

  group('adding', () {
    testWidgets("from an album's menu, by the chooser beside it", (
      tester,
    ) async {
      final server = _world();
      await pumpApp(tester, desktop, server: server);
      final mouse = await _Mouse.plugIn(tester);

      await mouse.rightClick(find.text('OK Computer').first);
      await mouse.pointAt(_item('Add to collection'));
      expect(
        find.widgetWithText(TextField, 'Find a collection'),
        findsOneWidget,
      );
      // Only those that can be changed, not alex's "Kids", and that do not
      // have it already: not "Road trip" or alex's "Christmas".
      expect(_item('Kids'), findsNothing);
      expect(_item('Road trip'), findsNothing);
      expect(_item('Christmas'), findsNothing);
      expect(_item('Sunday morning'), findsOneWidget);

      await mouse.click(_item('Sunday morning'));
      expect(
        [for (final item in _named(server, 'Sunday morning').items) item.album],
        [fixturesAlbumId, okComputerAlbumId],
      );
      expect(
        find.text('Added "OK Computer" to "Sunday morning".'),
        findsOneWidget,
      );
    });

    testWidgets("from a playlist's menu on a phone, into a new collection", (
      tester,
    ) async {
      final server = _world();
      await pumpApp(
        tester,
        phone,
        server: server,
        libraryView: LibraryView.playlists,
      );

      await tester.longPress(find.text('Late night drives'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add to collection'));
      await tester.pumpAndSettle();
      // Not "Road trip", which has it already; the new one last, under the
      // thumb.
      expect(find.text('Road trip'), findsNothing);
      expect(
        tester.getTopLeft(find.text('New collection')).dy,
        greaterThan(tester.getTopLeft(find.text('Sunday morning')).dy),
      );
      await tester.tap(find.text('New collection'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Night');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();

      final night = _named(server, 'Night');
      expect(
        [for (final item in night.items) item.playlist],
        [server.playlists.single.id],
      );
      expect(
        find.text('Added "Late night drives" to "Night".'),
        findsOneWidget,
      );
    });
  });
}
