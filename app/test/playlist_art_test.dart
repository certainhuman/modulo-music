// Playlists are pictured by the covers of their first four albums wherever
// they are listed, as on their own page.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/home/shortcuts.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// A fake server with an album for each of [titles], two songs each, and
/// the playlists:
///
/// - "Four", with a song of each album, the first again on the end;
/// - "One", with both songs of the first album only;
/// - "Two", with songs of the first two albums;
/// - "Empty".
///
/// Returns the server and the albums' IDs.
(FakeServer, List<String>) _server({
  List<String> titles = const ['Alpha', 'Beta', 'Gamma', 'Delta', 'Epsilon'],
}) {
  final server = FakeServer()..pinEverything = true;
  final albums = [
    for (final title in titles) server.addLongAlbum(title: title, count: 2),
  ];
  String song(int album, int n) => '${albums[album]}-song-$n';
  server
    ..addPlaylist('Four', [
      song(0, 1),
      song(0, 2),
      song(1, 1),
      song(2, 1),
      song(3, 1),
      song(4, 1),
      song(0, 1),
    ])
    ..addPlaylist('One', [song(0, 1), song(0, 2)])
    ..addPlaylist('Two', [song(0, 1), song(1, 2), song(0, 2)])
    ..addPlaylist('Empty');
  return (server, albums);
}

ArtSource _cover(String albumId) => ArtSource.album(albumId);

/// The pictures drawn inside [place], in order.
List<ArtSource?> _pictures(WidgetTester tester, Finder place) => [
  for (final image in tester.widgetList<ArtImage>(
    find.descendant(of: place, matching: find.byType(ArtImage)),
  ))
    image.source,
];

/// Whether [place] has the mark of a playlist pictured by one cover.
bool _marked(Finder place) => find
    .descendant(of: place, matching: find.byType(PlaylistMark))
    .evaluate()
    .isNotEmpty;

/// Checks the art of the playlists in the places [placeOf] finds by name.
void _expectMosaics(
  WidgetTester tester,
  List<String> albums,
  Finder Function(String name) placeOf,
) {
  final [a, b, c, d, ...] = albums.map(_cover).toList();
  // The first four albums, each once, in playing order.
  expect(_pictures(tester, placeOf('Four')), [a, b, c, d]);
  expect(_marked(placeOf('Four')), isFalse);
  // One cover alone, marked as a playlist's.
  expect(_pictures(tester, placeOf('One')), [a]);
  expect(_marked(placeOf('One')), isTrue);
  // Two fill the square, each across the diagonal from itself.
  expect(_pictures(tester, placeOf('Two')), [a, b, b, a]);
  expect(_marked(placeOf('Two')), isFalse);
  // None: the playlist placeholder, with nothing to mark.
  expect(_pictures(tester, placeOf('Empty')), [null]);
  expect(_marked(placeOf('Empty')), isFalse);
  final empty = tester.widget<ArtImage>(
    find.descendant(of: placeOf('Empty'), matching: find.byType(ArtImage)),
  );
  expect(empty.icon, Icons.queue_music);
}

Finder _inSidebar(Finder finder) =>
    find.descendant(of: find.byType(Sidebar), matching: finder);

/// A row of the unfolded sidebar.
Finder _sidebarRow(String name) => _inSidebar(
  find.ancestor(of: find.text(name), matching: find.byType(InkWell)).first,
);

/// A cover of the folded sidebar.
Finder _sidebarCover(String name) => _inSidebar(find.byTooltip(name));

/// A row of the library's list of playlists.
Finder _libraryRow(String name) => find.descendant(
  of: find.byType(LibraryPage),
  matching: find.ancestor(of: find.text(name), matching: find.byType(ListTile)),
);

Future<void> _showPlaylists(WidgetTester tester) async {
  final playlists = find.descendant(
    of: find.byType(LibraryPage),
    matching: find.descendant(
      of: find.byType(ChoiceChip),
      matching: find.text('Playlists'),
    ),
  );
  await tester.ensureVisible(playlists);
  await tester.pumpAndSettle();
  await tester.tap(playlists);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the unfolded sidebar pictures each playlist by its albums', (
    tester,
  ) async {
    final (server, albums) = _server();
    await pumpApp(tester, desktop, server: server, sidebarFolded: false);

    _expectMosaics(tester, albums, _sidebarRow);
    // Favorite songs keep their heart.
    expect(
      find.descendant(
        of: _sidebarRow('Favorite songs'),
        matching: find.byIcon(Icons.favorite),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the folded sidebar pictures each playlist by its albums', (
    tester,
  ) async {
    final (server, albums) = _server();
    await pumpApp(tester, desktop, server: server);

    _expectMosaics(tester, albums, _sidebarCover);
  });

  testWidgets('the library lists each playlist pictured by its albums', (
    tester,
  ) async {
    final (server, albums) = _server();
    await pumpApp(tester, desktop, server: server);
    await _showPlaylists(tester);

    _expectMosaics(tester, albums, _libraryRow);
    // On a playlist's page, the same picture.
    await tester.tap(_libraryRow('Four'));
    await tester.pumpAndSettle();
    final header = find.byType(CollectionHeader);
    expect(_pictures(tester, header), albums.take(4).map(_cover));
  });

  testWidgets('on a phone too', (tester) async {
    final (server, albums) = _server();
    await pumpApp(tester, phone, server: server);
    await _showPlaylists(tester);

    _expectMosaics(tester, albums, _libraryRow);
  });

  testWidgets('Home and the chooser that adds to a playlist picture them '
      'too', (tester) async {
    final (server, albums) = _server();
    await pumpApp(tester, desktop, server: server, start: Destination.home);
    Finder shortcut(String name) => find
        .ancestor(
          of: find.descendant(
            of: find.byType(ShortcutGrid),
            matching: find.text(name),
          ),
          matching: find.byType(InkWell),
        )
        .first;
    expect(_pictures(tester, shortcut('Four')), albums.take(4).map(_cover));
    expect(_pictures(tester, shortcut('One')), [_cover(albums.first)]);
    expect(_marked(shortcut('One')), isTrue);

    // Adding a song of an album to a playlist.
    await tester.tap(inNavigation('Library'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.ancestor(of: find.text('Alpha'), matching: find.byType(CoverTile)),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('Song 001'),
          matching: find.byType(ListTile),
        ),
        matching: find.byTooltip('More'),
      ),
    );
    await tester.pumpAndSettle();
    // Beside the menu, on a desktop.
    await tester.tap(find.text('Add to playlist'));
    await tester.pumpAndSettle();

    _expectMosaics(
      tester,
      albums,
      (name) => find.descendant(
        of: find.byType(PlaylistChooser),
        matching: find.ancestor(
          of: find.text(name),
          matching: find.byType(MenuItemButton),
        ),
      ),
    );
  });

  testWidgets('without the server, from the saved copy', (tester) async {
    final (online, albums) = _server();
    final first = await pumpApp(tester, desktop, server: online);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    final (server, _) = _server();
    server.unreachable = true;
    await pumpApp(
      tester,
      desktop,
      server: server,
      sidebarFolded: false,
      prepare: (app) async =>
          app.offline.documents.addAll(first.offline.documents),
    );
    expect(find.textContaining('Offline.'), findsOneWidget);

    _expectMosaics(tester, albums, _sidebarRow);
    await _showPlaylists(tester);
    _expectMosaics(tester, albums, _libraryRow);
  });
}
