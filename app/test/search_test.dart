// Finding music on MusicBrainz and adding it to the library, through the
// real app widgets against a fake server that answers with recordings of the
// real one.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/widgets/bits.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Future<void> _openSearch(WidgetTester tester) async {
  await tester.tap(inNavigation('Search'));
  await tester.pumpAndSettle();
}

/// Types [text] into the search field and presses the keyboard's search key.
Future<void> _searchFor(
  WidgetTester tester,
  String text, {
  String kind = 'Albums',
}) async {
  await tapChip(tester, kind);
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), text);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

/// The result row showing [text], and something inside it.
Finder _row(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(ListTile));

Finder _inRow(String text, Finder what) =>
    find.descendant(of: _row(text), matching: what);

/// The searches [app] called off before they were answered, as
/// `albums: words`.
List<String> _calledOff(TestApp app) => [
  for (final url in app.server.calledOff)
    '${url.pathSegments.last}: ${url.queryParameters['q']}',
];

/// Whether the sidebar shows the library as the section on screen.
bool _onLibrary(WidgetTester tester) =>
    currentSection(tester).index == Destination.library.index;

/// Whether the sidebar shows search as the section on screen.
bool _onSearch(WidgetTester tester) =>
    currentSection(tester).index == Destination.search.index;

void main() {
  testWidgets('search starts by saying what it is for', (tester) async {
    final app = await pumpApp(tester, desktop);

    await _openSearch(tester);

    expect(find.text('Find music to add'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    // Nothing is asked of the server until something is searched for.
    expect(app.server.searches, isEmpty);
  });

  testWidgets('searching lists albums, best match first', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);

    await _searchFor(tester, '  radiohead ');

    expect(app.server.searches, ['albums: radiohead']);
    expect(find.text('Find music to add'), findsNothing);
    final titles = [
      for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
        (tile.title! as Text).data,
    ];
    expect(titles, ['OK Computer', 'Pablo Honey', 'The Bends', 'Kid A']);
    expect(find.text('Radiohead · 1993 · Album'), findsOneWidget);
  });

  testWidgets('an empty search asks nothing', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);

    await _searchFor(tester, '   ');

    expect(app.server.searches, isEmpty);
    expect(find.text('Find music to add'), findsOneWidget);
  });

  testWidgets('an album already in the library opens as it is there', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);
    await _searchFor(tester, 'radiohead');

    // In the library: it can be opened, not added again.
    expect(
      _inRow('OK Computer', find.byTooltip('Open "OK Computer"')),
      findsOneWidget,
    );
    expect(
      _inRow(
        'OK Computer',
        find.byTooltip('Add "OK Computer" to your library'),
      ),
      findsNothing,
    );
    expect(
      _inRow(
        'Pablo Honey',
        find.byTooltip('Add "Pablo Honey" to your library'),
      ),
      findsOneWidget,
    );

    await tester.tap(
      _inRow('OK Computer', find.byTooltip('Open "OK Computer"')),
    );
    await tester.pumpAndSettle();

    // The library's page for it, without leaving search.
    expect(_onSearch(tester), isTrue);
    expect(inHeader('Radiohead · 1997'), findsOneWidget);
    expect(find.text('Paranoid Android'), findsOneWidget);
    expect(app.server.imports, isEmpty);
    expect(app.server.previews, isEmpty);

    // Back to the results, as they were.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Pablo Honey'), findsOneWidget);
    expect(app.server.searches, ['albums: radiohead']);
  });

  testWidgets('adding an album puts it in the library', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);
    await _searchFor(tester, 'radiohead');

    await tester.tap(
      _inRow(
        'Pablo Honey',
        find.byTooltip('Add "Pablo Honey" to your library'),
      ),
    );
    await tester.pumpAndSettle();

    expect(app.server.imports, [pabloHoneyMusicbrainzId]);
    expect(
      _inRow('Pablo Honey', find.byTooltip('Open "Pablo Honey"')),
      findsOneWidget,
    );
    expect(
      _inRow(
        'Pablo Honey',
        find.byTooltip('Add "Pablo Honey" to your library'),
      ),
      findsNothing,
    );
    // The others are untouched.
    expect(
      _inRow('The Bends', find.byTooltip('Add "The Bends" to your library')),
      findsOneWidget,
    );
    // What was added is the album's details, not its audio.
    expect(
      find.text(
        'Added "Pablo Honey". Songs play once the server has their audio.',
      ),
      findsOneWidget,
    );
    // The message sits above the player, not over its controls.
    expect(
      tester.getRect(find.byType(SnackBar)).bottom,
      lessThanOrEqualTo(tester.getRect(find.byTooltip('Previous')).top),
    );

    await tester.tap(
      _inRow('Pablo Honey', find.byTooltip('Open "Pablo Honey"')),
    );
    await tester.pumpAndSettle();

    expect(_onSearch(tester), isTrue);
    expect(inHeader('Radiohead · 1993'), findsOneWidget);
    expect(find.text('Creep'), findsOneWidget);
    expect(trackStatus('No audio  3:57'), findsOneWidget);

    // And it is in the album list, without the list being asked for by hand.
    await tester.tap(inNavigation('Library'));
    await tester.pumpAndSettle();
    expect(find.text('Pablo Honey'), findsOneWidget);
    expect(find.text('OK Computer'), findsOneWidget);
  });

  testWidgets('adding shows that it is under way and cannot be repeated', (
    tester,
  ) async {
    final server = FakeServer()..holdImports = Completer<void>();
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);
    await _searchFor(tester, 'radiohead');

    await tester.tap(
      _inRow(
        'Pablo Honey',
        find.byTooltip('Add "Pablo Honey" to your library'),
      ),
    );
    await tester.pump();

    expect(_inRow('Pablo Honey', find.byType(SmallSpinner)), findsOneWidget);
    expect(
      _inRow(
        'Pablo Honey',
        find.byTooltip('Add "Pablo Honey" to your library'),
      ),
      findsNothing,
    );
    expect(
      _inRow('The Bends', find.byTooltip('Add "The Bends" to your library')),
      findsOneWidget,
    );

    server.holdImports!.complete();
    await tester.pumpAndSettle();

    expect(
      _inRow('Pablo Honey', find.byTooltip('Open "Pablo Honey"')),
      findsOneWidget,
    );
    expect(server.imports, hasLength(1));
  });

  testWidgets('an album that cannot be added says why and can be tried again', (
    tester,
  ) async {
    final server = FakeServer();
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);
    await _searchFor(tester, 'radiohead');
    server.musicBrainzBusy = true;

    await tester.tap(
      _inRow(
        'Pablo Honey',
        find.byTooltip('Add "Pablo Honey" to your library'),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Could not add "Pablo Honey". MusicBrainz is busy or rate-limiting '
        'requests.',
      ),
      findsOneWidget,
    );
    expect(
      _inRow(
        'Pablo Honey',
        find.byTooltip('Add "Pablo Honey" to your library'),
      ),
      findsOneWidget,
    );
    expect(server.imports, isEmpty);

    server.musicBrainzBusy = false;
    await tester.tap(
      _inRow(
        'Pablo Honey',
        find.byTooltip('Add "Pablo Honey" to your library'),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      _inRow('Pablo Honey', find.byTooltip('Open "Pablo Honey"')),
      findsOneWidget,
    );
    expect(find.textContaining('Added "Pablo Honey"'), findsOneWidget);
  });

  testWidgets('songs are found with the album each comes on', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);
    await _searchFor(tester, 'karma police');

    await tapChip(tester, 'Songs');
    await tester.pumpAndSettle();

    expect(app.server.searches, [
      'albums: karma police',
      'tracks: karma police',
    ]);
    expect(find.text('Karma Police'), findsNWidgets(3));
    const radiohead = 'Radiohead · on OK Computer · 4:22';
    const cover = 'Pierce the Veil · on The Jaws of Life · 4:28';
    // A song is added by adding its album, and the button says so.
    expect(
      _inRow(cover, find.byTooltip('Add "The Jaws of Life" to your library')),
      findsOneWidget,
    );
    expect(
      _inRow(radiohead, find.byTooltip('Open "OK Computer"')),
      findsOneWidget,
    );

    await tester.tap(_inRow(radiohead, find.byTooltip('Open "OK Computer"')));
    await tester.pumpAndSettle();

    expect(_onSearch(tester), isTrue);
    expect(inHeader('Radiohead · 1997'), findsOneWidget);
  });

  testWidgets('searches as typing pauses, without remembering the words', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);
    await tapChip(tester, 'Albums');
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'radio');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField), 'radiohead');
    await tester.pump(const Duration(milliseconds: 300));
    expect(app.server.searches, isEmpty);

    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(app.server.searches, ['albums: radiohead']);
    expect(find.text('Pablo Honey'), findsOneWidget);
    expect(app.offline.documents['recent-searches'], isNull);

    // The search key then keeps the words, without asking again.
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(app.server.searches, hasLength(1));
    expect(app.offline.documents['recent-searches']?['words'], ['radiohead']);
  });

  testWidgets('words typed on the way to others are not searched for on', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    app.server.holdSearches = Completer<void>();
    await _openSearch(tester);
    await tapChip(tester, 'Albums');
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'radio');
    await tester.pump(const Duration(milliseconds: 700));
    await tester.enterText(find.byType(TextField), 'radiohead');
    await tester.pump(const Duration(milliseconds: 700));

    // Called off, so that the server stops asking MusicBrainz for it.
    expect(_calledOff(app), ['albums: radio']);
    app.server.holdSearches!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Pablo Honey'), findsOneWidget);
    expect(_calledOff(app), ['albums: radio']);
  });

  testWidgets('a search goes on while its words are searched for', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    app.server.holdSearches = Completer<void>();
    await _openSearch(tester);
    await tester.enterText(find.byType(TextField), 'radiohead');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();

    // Only songs shown, while albums and artists are still being found.
    await tapChip(tester, 'Songs');
    await tester.pump(const Duration(milliseconds: 100));
    expect(_calledOff(app), isEmpty);

    app.server.holdSearches!.complete();
    await tester.pumpAndSettle();
    await tapChip(tester, 'Albums');
    await tester.pumpAndSettle();
    expect(find.text('Pablo Honey'), findsOneWidget);
    // Asked for once each, artists and songs before albums.
    expect(app.server.searches, [
      'artists: radiohead',
      'tracks: radiohead',
      'albums: radiohead',
    ]);
  });

  testWidgets('a letter alone waits for the search key', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);

    await tester.enterText(find.byType(TextField), 'x');
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(app.server.searches, isEmpty);

    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(app.server.searches, isNotEmpty);
  });

  testWidgets('opening something found as typed keeps the words', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);
    await tapChip(tester, 'Albums');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'radiohead');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Pablo Honey'));
    await tester.pumpAndSettle();

    expect(app.offline.documents['recent-searches']?['words'], ['radiohead']);
  });

  testWidgets('clearing the field clears what was found', (tester) async {
    await pumpApp(tester, desktop);
    await _openSearch(tester);
    await _searchFor(tester, 'radiohead');
    expect(find.text('Pablo Honey'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Pablo Honey'), findsNothing);
    expect(find.text('Recent searches'), findsOneWidget);

    // As does emptying it by hand.
    await _searchFor(tester, 'radiohead');
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(find.text('Pablo Honey'), findsNothing);
    expect(find.text('Recent searches'), findsOneWidget);
  });

  testWidgets('leaving Search ends the search', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);
    await _searchFor(tester, 'radiohead');
    expect(find.text('Pablo Honey'), findsOneWidget);

    await tester.tap(inNavigation('Library'));
    await tester.pumpAndSettle();
    await _openSearch(tester);

    expect(find.text('Pablo Honey'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(find.text('Recent searches'), findsOneWidget);
    // All kinds again, and ready to type.
    expect(
      tester
          .widget<ChoiceChip>(
            find.ancestor(of: chip('All'), matching: find.byType(ChoiceChip)),
          )
          .selected,
      isTrue,
    );
    final focused = FocusManager.instance.primaryFocus?.context;
    expect(
      find.descendant(
        of: find.byType(TextField),
        matching: find.byWidget(focused!.widget),
      ),
      findsOneWidget,
    );
    expect(app.server.searches, hasLength(1));
  });

  testWidgets('typing that pauses as Search is left finds nothing', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);

    await tester.enterText(find.byType(TextField), 'radiohead');
    await tester.tap(inNavigation('Library'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await _openSearch(tester);

    expect(app.server.searches, isEmpty);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('searching for the same words again asks again', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openSearch(tester);
    await _searchFor(tester, 'radiohead');

    await _searchFor(tester, 'radiohead');

    expect(app.server.searches, ['albums: radiohead', 'albums: radiohead']);
    expect(find.text('Pablo Honey'), findsOneWidget);
  });

  testWidgets('a search that fails says why and can be tried again', (
    tester,
  ) async {
    final server = FakeServer()..musicBrainzBusy = true;
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);

    await _searchFor(tester, 'radiohead');

    expect(
      find.text('MusicBrainz is busy or rate-limiting requests.'),
      findsOneWidget,
    );
    // The server answered, so this is not the app being offline.
    expect(find.textContaining('Offline.'), findsNothing);

    server.musicBrainzBusy = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(find.text('Pablo Honey'), findsOneWidget);
  });

  testWidgets('a search that finds nothing says so', (tester) async {
    final server = FakeServer()..nothingFound = true;
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);

    await _searchFor(tester, 'qwertyuiop');

    expect(find.text('Nothing found'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets('too many matches to check comes with advice', (tester) async {
    final server = FakeServer()..searchesArePartial = true;
    await pumpApp(tester, desktop, server: server);
    await _openSearch(tester);
    const advice =
        "Too many matches. If yours isn't here, add the artist's name.";

    await _searchFor(tester, 'love');
    expect(find.text(advice), findsOneWidget);
    expect(find.text('Pablo Honey'), findsOneWidget);

    server.searchesArePartial = false;
    await _searchFor(tester, 'love radiohead');
    expect(find.text(advice), findsNothing);
  });

  testWidgets('offline, search says it needs the server', (tester) async {
    final server = FakeServer()..unreachable = true;
    await pumpApp(tester, desktop, server: server);

    await _openSearch(tester);

    expect(find.text('Search needs the server'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);

    // Back online, it is there.
    server.unreachable = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Find music to add'), findsOneWidget);
  });

  testWidgets('a search belongs to whoever made it', (tester) async {
    await pumpApp(tester, desktop);
    await _openSearch(tester);
    await _searchFor(tester, 'radiohead');
    await openSettings(tester, section: 'Account');
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    await tester.enterText(field('Username'), 'admin');
    await tester.enterText(field('Password'), FakeServer.adminPassword);
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    // The next person starts in the library, with an empty search.
    expect(_onLibrary(tester), isTrue);
    await _openSearch(tester);
    expect(find.text('Find music to add'), findsOneWidget);
    expect(find.text('Pablo Honey'), findsNothing);
  });

  testWidgets('on a phone, search works from the bottom bar', (tester) async {
    final app = await pumpApp(tester, phone);
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Search'),
      ),
    );
    await tester.pumpAndSettle();

    await _searchFor(tester, 'radiohead');
    expect(tester.takeException(), isNull);
    await tester.tap(
      _inRow(
        'Pablo Honey',
        find.byTooltip('Add "Pablo Honey" to your library'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      _inRow('Pablo Honey', find.byTooltip('Open "Pablo Honey"')),
    );
    await tester.pumpAndSettle();

    expect(app.server.imports, [pabloHoneyMusicbrainzId]);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      Destination.search.index,
    );
    expect(find.text('Creep'), findsOneWidget);
  });
}
