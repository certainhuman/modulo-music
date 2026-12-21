// What changes elsewhere shows here at once, in place: a favorite made on
// another device, an album taken out of the library there, a playlist
// changed by someone it is shared with. The server tells of each over the
// devices channel, and, as the channel opens again, of what was missed
// while it was closed, as on a phone at rest.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/at_rest.dart';
import 'package:modulo/devices/changes_elsewhere.dart';
import 'package:modulo/features/collections/collections_state.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/shell/sidebar_pins.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

/// Switches the library to one of its lists, or opens the favorites,
/// which are first among the playlists.
Future<void> _show(WidgetTester tester, String view) async {
  while (find.byTooltip('Back').evaluate().isNotEmpty) {
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
  }
  await tapChip(tester, view == 'Favorites' ? 'Playlists' : view);
  await tester.pumpAndSettle();
  if (view == 'Favorites') {
    await tester.tap(find.text('Favorite songs'));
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

/// The titles of the rows on screen, top to bottom.
List<String?> _titles(WidgetTester tester) => [
  for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
    (tile.title! as Text).data,
];

/// Lets the app gather what it was told and ask the server again.
Future<void> _heard(WidgetTester tester) async {
  await tester.pump(ChangesElsewhere.gather);
  await tester.pumpAndSettle();
}

/// How many times the app asked the server for [path], under `/api/v1/`.
int _asked(TestApp app, String path) =>
    app.server.requests.where((url) => url.path == '/api/v1/$path').length;

Future<void> _go(WidgetTester tester, List<AppLifecycleState> states) async {
  for (final state in states) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
  await tester.pump();
  await tester.pump();
}

const _away = [
  AppLifecycleState.inactive,
  AppLifecycleState.hidden,
  AppLifecycleState.paused,
];

void main() {
  testWidgets('a song made a favorite on another device is listed here at '
      'once, and goes when it is taken off there', (tester) async {
    final app = await pumpApp(tester, desktop);
    final server = app.server;
    await _show(tester, 'Favorites');
    expect(find.text('No favorites yet'), findsOneWidget);

    server.favorites.insert(0, airbagTrackId);
    server.devices.changed('favorites');
    await _heard(tester);
    expect(_titles(tester), ['Airbag']);

    server.favorites.insert(0, karmaPoliceTrackId);
    server.devices.changed('favorites');
    await _heard(tester);
    expect(_titles(tester), ['Karma Police', 'Airbag']);

    server.favorites.clear();
    server.devices.changed('favorites');
    await _heard(tester);
    expect(find.text('No favorites yet'), findsOneWidget);
  });

  testWidgets('many changes told at once are asked for once', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _show(tester, 'Favorites');
    final before = _asked(app, 'favorites');

    for (final song in [airbagTrackId, karmaPoliceTrackId, nightDriveTrackId]) {
      app.server.favorites.insert(0, song);
      app.server.devices.changed('favorites');
      await tester.pump(const Duration(milliseconds: 20));
    }
    await _heard(tester);

    expect(_asked(app, 'favorites') - before, 1);
    expect(_titles(tester), ['Night Drive', 'Karma Police', 'Airbag']);
  });

  testWidgets('an album taken out of the library elsewhere leaves the list '
      'here, and one put back there counts over one taken out here', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    final server = app.server;
    expect(find.text('OK Computer'), findsWidgets);

    server
        .libraryOf('admin')
        .removeWhere((album) => album.$1 == fixturesAlbumId);
    server.devices.changed('library');
    await _heard(tester);
    expect(find.text('Fixtures'), findsNothing);
    expect(find.text('OK Computer'), findsWidgets);

    // Taken out here, then put back on another device.
    final container = _container(tester);
    await container.read(libraryEditorProvider).remove(okComputerAlbumId);
    await tester.pumpAndSettle();
    expect(
      container.read(inLibraryProvider),
      isNot(contains(okComputerAlbumId)),
    );
    server.libraryOf('admin').insert(0, (okComputerAlbumId, 3000));
    server.devices.changed('library');
    await _heard(tester);
    expect(container.read(inLibraryProvider), contains(okComputerAlbumId));
    expect(find.text('OK Computer'), findsWidgets);
  });

  testWidgets('a playlist changed by someone it is shared with shows the '
      'change, in the list and open', (tester) async {
    final server = FakeServer();
    final mix = server.sharedWithAdmin(
      'sam',
      'Mix',
      trackIds: [nightDriveTrackId],
      canEdit: true,
    );
    await pumpApp(tester, desktop, server: server);
    await _show(tester, 'Playlists');
    await _open(tester, 'Mix');
    expect(_titles(tester), ['Night Drive']);

    mix.entries.add(('entry-sam', airbagTrackId));
    server.devices.changed('playlist', mix.id);
    await _heard(tester);
    expect(_titles(tester), ['Night Drive', 'Airbag']);
    expect(find.textContaining('2 tracks'), findsWidgets);

    mix.name = 'Night mix';
    server.devices.changed('playlist', mix.id);
    await _heard(tester);
    await _show(tester, 'Playlists');
    expect(find.text('Night mix'), findsOneWidget);
    expect(find.text('Mix'), findsNothing);
  });

  testWidgets('pins chosen elsewhere, and a collection changed there, are '
      'asked for again, and the pin with it', (tester) async {
    final server = FakeServer();
    final summer = server.addCollection('Summer', albums: [okComputerAlbumId]);
    await pumpApp(tester, desktop, server: server);
    final container = _container(tester);
    final pins = container.listen(sidebarPinsProvider, (_, _) {});
    addTearDown(pins.close);
    final collection = container.listen(
      collectionProvider(summer.id),
      (_, _) {},
    );
    addTearDown(collection.close);
    await tester.pumpAndSettle();
    expect(pins.read().value, [const Pin.favorites()]);

    server.pinsOf('admin')
      ..clear()
      ..add({'kind': 'collection', 'id': summer.id});
    server.devices.changed('pins');
    await _heard(tester);
    expect(pins.read().value, [Pin(PinKind.collection, summer.id)]);

    final asked = server.requests
        .where((url) => url.path == '/api/v1/me/pins')
        .length;
    summer.name = 'Winter';
    server.devices.changed('collection', summer.id);
    await _heard(tester);
    expect(collection.read().value?.collection.name, 'Winter');
    expect(container.read(collectionsProvider).value?.map((one) => one.name), [
      'Winter',
    ]);
    expect(
      server.requests.where((url) => url.path == '/api/v1/me/pins').length,
      asked + 1,
      reason: 'pinned, it may be shown by its new name',
    );
  });

  testWidgets('a phone at rest is told as it wakes what changed while it '
      'slept, and asks for that alone', (tester) async {
    final screen = StreamController<bool>.broadcast();
    addTearDown(screen.close);
    final app = await pumpApp(
      tester,
      desktop,
      prepare: (app) async => app.presence.screen = screen,
    );
    final hub = app.server.devices;
    screen.add(true);
    await tester.pumpAndSettle();
    await _show(tester, 'Favorites');
    final at = hub.changesAt;

    await _go(tester, _away);
    screen.add(false);
    await tester.pumpAndSettle();
    await tester.pump(AtRest.quietFor);
    expect(hub.channel, isNull, reason: 'at rest');

    app.server.favorites.insert(0, airbagTrackId);
    hub.changed('favorites');
    final favorites = _asked(app, 'favorites');
    final playlists = _asked(app, 'playlists');

    hub.sent.clear();
    screen.add(true);
    await tester.pumpAndSettle();
    expect(hub.channel, isNotNull);
    final hello = hub.sent.firstWhere((frame) => frame['type'] == 'hello');
    expect(hello['changes_since'], at);
    await _heard(tester);

    expect(_asked(app, 'favorites'), favorites + 1);
    expect(_asked(app, 'playlists'), playlists, reason: 'not missed');
    expect(
      _container(tester).read(favoriteIdsProvider),
      contains(airbagTrackId),
    );
  });

  testWidgets('a server started again, which cannot say what was missed, has '
      'everything shown asked for again', (tester) async {
    final app = await pumpApp(tester, desktop);
    final hub = app.server.devices;
    await _show(tester, 'Favorites');
    final favorites = _asked(app, 'favorites');

    app.server.favorites.insert(0, airbagTrackId);
    hub
      ..run = 'second'
      ..channel!.drop();
    await tester.pump(const Duration(seconds: 3));
    await _heard(tester);

    expect(hub.channel, isNotNull);
    expect(_asked(app, 'favorites'), favorites + 1);
    expect(_titles(tester), ['Airbag']);
  });

  testWidgets('a server from before, which tells of no changes, is not asked '
      'what was missed', (tester) async {
    final server = FakeServer();
    server.devices.tellsOfChanges = false;
    await pumpApp(tester, desktop, server: server);
    final hub = server.devices;
    expect(hub.channel, isNotNull);

    hub
      ..sent.clear()
      ..channel!.drop();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    final hello = hub.sent.firstWhere((frame) => frame['type'] == 'hello');
    expect(hello.containsKey('changes_since'), isFalse);
  });
}
