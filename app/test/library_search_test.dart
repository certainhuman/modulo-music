// The search of the whole library that Ctrl+K opens over any page: what it
// finds and in what order, choosing with the keys, playing, and going on to
// Search beyond the library.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/features/library/library_search.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

Future<void> _ctrlK(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

final _field = find.widgetWithText(TextField, 'Search your library');

Future<void> _type(WidgetTester tester, String words) async {
  await tester.enterText(_field, words);
  // Songs are asked of the server once typing pauses.
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpAndSettle();
}

/// What the search found, under each heading, top to bottom.
Map<String, List<String>> _found(WidgetTester tester) {
  final search = find.byType(LibrarySearch);
  const kinds = {'Collections', 'Playlists', 'Albums', 'Artists', 'Songs'};
  final headings = [
    for (final element
        in find.descendant(of: search, matching: find.byType(Text)).evaluate())
      if (kinds.contains((element.widget as Text).data) &&
          find
              .ancestor(
                of: find.byWidget(element.widget),
                matching: find.byType(InkWell),
              )
              .evaluate()
              .isEmpty)
        (
          (element.widget as Text).data!,
          tester.getTopLeft(find.byWidget(element.widget)).dy,
        ),
  ];
  final found = {for (final (heading, _) in headings) heading: <String>[]};
  for (final row
      in find
          .descendant(of: search, matching: find.byType(InkWell))
          .evaluate()) {
    // Not the buttons on the rows.
    final texts = find.descendant(
      of: find.byWidget(row.widget),
      matching: find.byType(Text),
    );
    if (texts.evaluate().isEmpty) continue;
    final title = tester.widget<Text>(texts.first).data!;
    if (title.startsWith('Search for')) continue;
    final y = tester.getTopLeft(find.byWidget(row.widget)).dy;
    final (heading, _) = headings.lastWhere((heading) => heading.$2 < y);
    found[heading]!.add(title);
  }
  return found;
}

Future<void> _enter(WidgetTester tester) async {
  await tester.testTextInput.receiveAction(TextInputAction.go);
  await tester.pumpAndSettle();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Ctrl+K opens it over the page, ready to type, and closes it '
      'again', (tester) async {
    await pumpApp(tester, desktop);
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();

    await _ctrlK(tester);
    expect(_field, findsOneWidget);
    final focused = FocusManager.instance.primaryFocus?.context;
    expect(
      find.descendant(of: _field, matching: find.byWidget(focused!.widget)),
      findsOneWidget,
    );

    await _ctrlK(tester);
    expect(_field, findsNothing);
    // Still on the album, under it.
    expect(find.text('Airbag'), findsOneWidget);
    expect(currentSection(tester), Destination.library);
  });

  testWidgets('Escape closes it', (tester) async {
    await pumpApp(tester, desktop);
    await _ctrlK(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_field, findsNothing);
  });

  testWidgets('opens over the full player by closing it', (tester) async {
    await pumpApp(tester, desktop);
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paranoid Android'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byTooltip('Open the player'),
      ),
    );
    await tester.pumpAndSettle();

    await _ctrlK(tester);
    expect(find.byType(FullPlayer), findsNothing);
    expect(_field, findsOneWidget);
  });

  testWidgets('finds playlists, albums, artists and songs by their names', (
    tester,
  ) async {
    final server = FakeServer()
      ..favorites.add(airbagTrackId)
      ..addPlaylist('Radio days', [nightDriveTrackId]);
    await pumpApp(tester, desktop, server: server);
    await _ctrlK(tester);
    expect(find.byType(ListTile), findsNothing);

    await _type(tester, 'radio');
    final found = _found(tester);
    expect(found.keys, ['Playlists', 'Albums', 'Artists', 'Songs']);
    expect(found['Playlists'], ['Radio days']);
    // By its artist.
    expect(found['Albums'], ['OK Computer']);
    expect(found['Artists'], ['Radiohead']);
    expect(found['Songs'], hasLength(5));

    await _type(tester, 'favorite');
    expect(_found(tester), {
      'Playlists': ['Favorite songs'],
    });

    await _type(tester, 'night drive');
    expect(_found(tester), {
      'Songs': ['Night Drive'],
    });
  });

  testWidgets('finds collections by their names, or whose they are, first, '
      'and opens them', (tester) async {
    final server = FakeServer()..addPlaylist('Radio days', [nightDriveTrackId]);
    server
      ..addCollection('Radio hits', albums: [okComputerAlbumId])
      ..addCollection(
        'Christmas',
        owner: 'alex',
        albums: [fixturesAlbumId],
        everyone: 'listen',
      );
    await pumpApp(tester, desktop, server: server);
    await _ctrlK(tester);

    await _type(tester, 'radio');
    final found = _found(tester);
    expect(found.keys.first, 'Collections');
    expect(found['Collections'], ['Radio hits']);
    expect(found['Playlists'], ['Radio days']);

    // Whose it is finds it too.
    await _type(tester, 'alex');
    expect(_found(tester), {
      'Collections': ['Christmas'],
    });

    await _enter(tester);
    expect(_field, findsNothing);
    expect(find.text('Christmas'), findsWidgets);
    expect(find.text('Fixtures'), findsWidgets);
  });

  testWidgets('puts first what starts with the words, then what has a word '
      'starting with them', (tester) async {
    final server = FakeServer()
      ..addPlaylist('Remixes')
      ..addPlaylist('Late mix')
      ..addPlaylist('Mixtape');
    await pumpApp(tester, desktop, server: server);
    await _ctrlK(tester);

    await _type(tester, 'mix');
    expect(_found(tester)['Playlists'], ['Mixtape', 'Late mix', 'Remixes']);
  });

  testWidgets('Enter opens the one the arrow keys chose', (tester) async {
    await pumpApp(tester, desktop);
    await _ctrlK(tester);
    await _type(tester, 'radio');

    // The album first, then the artist; and round from the top to the end.
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _enter(tester);

    expect(_field, findsNothing);
    expect(find.text('Group · GB · Since 1991'), findsOneWidget);
  });

  testWidgets('a song chosen plays', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _ctrlK(tester);
    await _type(tester, 'paranoid');
    expect(_found(tester), {
      'Songs': ['Paranoid Android'],
    });

    await _enter(tester);

    expect(_field, findsNothing);
    expect(app.engine.queue, hasLength(1));
    expect(
      _container(tester).read(playbackProvider).current?.track.title,
      'Paranoid Android',
    );
  });

  testWidgets('pointed at, an album plays without being opened', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await _ctrlK(tester);
    // OK Computer first, chosen; Fixtures by The Placeholders after it.
    await _type(tester, 'o');
    expect(_found(tester)['Albums'], ['OK Computer', 'Fixtures']);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(
      tester.getCenter(
        find.descendant(
          of: find.byType(LibrarySearch),
          matching: find.text('Fixtures'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byType(LibrarySearch),
        matching: find.byTooltip('Play Fixtures'),
      ),
    );
    await tester.pumpAndSettle();

    expect(_field, findsNothing);
    expect(app.engine.queue, hasLength(1));
    expect(
      _container(tester).read(playbackProvider).current?.track.title,
      'Night Drive',
    );
    expect(find.byTooltip('Back'), findsNothing); // not opened
  });

  testWidgets('the last choice searches beyond the library', (tester) async {
    await pumpApp(tester, desktop);
    await _ctrlK(tester);
    await _type(tester, 'blur');
    expect(find.text('Nothing in your library'), findsOneWidget);

    await _enter(tester);

    expect(currentSection(tester), Destination.search);
    expect(find.widgetWithText(TextField, 'blur'), findsOneWidget);
  });

  testWidgets('without the server, finds only what is downloaded, and '
      'nothing beyond the library', (tester) async {
    final server = FakeServer();
    await pumpApp(tester, desktop, server: server);
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('OK Computer'),
          matching: find.byType(CoverTile),
        ),
        matching: find.byTooltip('Album options'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    // Which keeps a copy of the songs on the device.
    await tapChip(tester, 'Songs');
    await tester.pumpAndSettle();
    server.unreachable = true;
    _container(tester).read(onlineProvider.notifier).set(online: false);
    await tester.pumpAndSettle();

    await _ctrlK(tester);
    await _type(tester, 'o');
    final found = _found(tester);
    expect(found['Albums'], ['OK Computer']);
    // Of its songs, only Paranoid Android has audio.
    expect(found['Songs'], ['Paranoid Android']);
    expect(find.textContaining('Search for'), findsNothing);
  });
}
