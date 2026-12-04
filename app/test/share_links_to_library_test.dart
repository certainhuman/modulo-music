// A share link from this server, pasted into Search or the library's "Add
// from a link": what it is to, from the catalog, put in the library or
// among the person's playlists.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/search/shared_link_card.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

const _token = 'AbCdEfGhIjKlMnOpQrStUv-_';
const _link = 'https://share.example.net/s/$_token';

/// What the server says of a link to "OK Computer", shared here.
Map<String, dynamic> _album(FakeServer server) => {
  'url': _link,
  'title': 'OK Computer',
  'artist': 'Radiohead',
  'kind': 'Album',
  'year': '1997',
  'picture': null,
  'tracks': [
    {'position': 1, 'title': 'Airbag', 'artist': 'Radiohead', 'source': ''},
    {
      'position': 2,
      'title': 'Paranoid Android',
      'artist': 'Radiohead',
      'source': '',
    },
  ],
  'shared': {
    'kind': 'album',
    'id': okComputerAlbumId,
    'album_id': okComputerAlbumId,
    'covers': [
      {'album': okComputerAlbumId},
    ],
    'tracks': [
      server.listedJson(airbagTrackId),
      server.listedJson(paranoidAndroidTrackId),
    ],
  },
};

/// The same for one of its songs.
Map<String, dynamic> _song(FakeServer server) => {
  'url': _link,
  'title': 'Paranoid Android',
  'artist': 'Radiohead',
  'kind': 'Song',
  'picture': null,
  'tracks': [
    {
      'position': 1,
      'title': 'Paranoid Android',
      'artist': 'Radiohead',
      'source': '',
    },
  ],
  'shared': {
    'kind': 'song',
    'id': paranoidAndroidTrackId,
    'album_id': okComputerAlbumId,
    'covers': [
      {'album': okComputerAlbumId},
    ],
    'tracks': [server.listedJson(paranoidAndroidTrackId)],
  },
};

/// The same for sam's playlist [id], "Late drive".
Map<String, dynamic> _playlist(FakeServer server, String id) => {
  'url': _link,
  'title': 'Late drive',
  'artist': 'sam',
  'kind': 'Playlist',
  'picture': null,
  'tracks': [
    {'position': 1, 'title': 'Airbag', 'artist': 'Radiohead', 'source': ''},
  ],
  'shared': {
    'kind': 'playlist',
    'id': id,
    'covers': [
      {'album': okComputerAlbumId},
    ],
    'tracks': [server.listedJson(airbagTrackId)],
  },
};

/// A server whose administrator's library has no "OK Computer" yet.
FakeServer _withoutOkComputer() =>
    FakeServer()..librariesOf['admin'] = [(fixturesAlbumId, 2000)];

Future<void> _search(WidgetTester tester, String text) async {
  await tester.tap(inNavigation('Search'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), text);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

Future<void> _addFromLink(WidgetTester tester, String link) async {
  await tester.tap(find.byTooltip('Add to your library'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Add from a link'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    ),
    link,
  );
  await tester.tap(find.text('Go'));
  await tester.pumpAndSettle();
}

void main() {
  test('share links are told apart from other links', () {
    expect(isShareLink(_link), isTrue);
    expect(isShareLink(' http://192.168.1.4:4650/s/$_token/?play=2 '), isTrue);
    expect(canAddFromLink(_link), isTrue);
    expect(canAddFromLink('https://music.youtube.com/watch?v=x'), isTrue);
    for (final text in [
      'https://share.example.net/s/short',
      'https://share.example.net/s/$_token/embed',
      'https://share.example.net/x/s/$_token',
      'ftp://share.example.net/s/$_token',
      '/s/$_token',
      'radiohead',
    ]) {
      expect(isShareLink(text), isFalse, reason: text);
    }
  });

  testWidgets('a shared album pasted into Search is added to the library', (
    tester,
  ) async {
    final server = _withoutOkComputer();
    server.linkPreview = _album(server);
    await pumpApp(tester, desktop, server: server);

    await _search(tester, _link);

    expect(find.text('From this link'), findsOneWidget);
    expect(find.text('Radiohead · 1997 · 2 songs'), findsOneWidget);
    // Its songs, each with its heart and menu.
    expect(find.text('Airbag'), findsOneWidget);
    expect(find.text('Paranoid Android'), findsOneWidget);
    expect(find.byTooltip('Add to favorites'), findsNWidgets(2));
    // Not searched for.
    expect(server.searches, isEmpty);

    await tester.tap(find.text('Add to your library'));
    await tester.pumpAndSettle();

    expect(server.linksAdded, [
      {'url': _link, 'library': true},
    ]);
    expect(find.text('Added "OK Computer" to your library'), findsOneWidget);
    expect(server.library, contains(okComputerAlbumId));
    // Its button opens it now.
    expect(find.text('Add to your library'), findsNothing);
    await tester.tap(find.text('In your library'));
    await tester.pumpAndSettle();
    expect(find.text('Paranoid Android'), findsWidgets);
    expect(find.text('From this link'), findsNothing);
  });

  testWidgets('a shared song is hearted, put in a playlist, and its album '
      'added', (tester) async {
    final server = _withoutOkComputer()..addPlaylist('Commute');
    server.linkPreview = _song(server);
    await pumpApp(tester, desktop, server: server, sidebarFolded: false);

    await _addFromLink(tester, _link);

    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.text('Paranoid Android')),
      findsOneWidget,
    );
    expect(find.text('Radiohead · OK Computer'), findsOneWidget);

    await tester.tap(find.byTooltip('Add to favorites'));
    await tester.pumpAndSettle();
    expect(server.favorites, [paranoidAndroidTrackId]);

    await tester.tap(find.byTooltip('Add to playlist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Commute'));
    await tester.pumpAndSettle();
    expect(server.playlists.single.trackIds, [paranoidAndroidTrackId]);
    expect(find.text('Added "Paranoid Android" to "Commute".'), findsOneWidget);
    // Still there, to add the album too.
    expect(dialog, findsOneWidget);

    await tester.tap(find.byTooltip('Add "OK Computer" to your library'));
    await tester.pumpAndSettle();

    expect(dialog, findsNothing);
    expect(server.linksAdded, [
      {'url': _link, 'library': true},
    ]);
    expect(find.text('Added "OK Computer" to your library'), findsOneWidget);
  });

  testWidgets('a shared song fits a phone', (tester) async {
    final server = _withoutOkComputer();
    server.linkPreview = _song(server);
    await pumpApp(tester, phone, server: server);

    await _search(tester, _link);

    expect(find.text('Add album'), findsOneWidget);
    expect(find.byTooltip('Add to favorites'), findsOneWidget);
    expect(find.byTooltip('Add to playlist'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a shared playlist is put among the person\'s, to follow', (
    tester,
  ) async {
    final server = FakeServer();
    final theirs = server.sharedWithAdmin(
      'sam',
      'Late drive',
      trackIds: [airbagTrackId],
    );
    // Not shared with the administrator until the link is added.
    server.shares.remove(theirs.id);
    server.linkPreview = _playlist(server, theirs.id);
    await pumpApp(tester, desktop, server: server);

    await _search(tester, _link);

    expect(find.text('Playlist · sam · 1 song'), findsOneWidget);
    await tester.tap(find.text('Add to your playlists'));
    await tester.pumpAndSettle();

    expect(server.playlistLinks, [
      {'url': _link, 'save': true},
    ]);
    expect(server.shares[theirs.id], {'admin': false});
    expect(find.text('Added "Late drive" to your playlists'), findsOneWidget);
    // Among the person's now: its button opens it.
    expect(find.text('Add to your playlists'), findsNothing);
    await tester.tap(find.text('In your playlists'));
    await tester.pumpAndSettle();
    expect(find.text('From this link'), findsNothing);
    expect(find.text('Late drive'), findsWidgets);
  });

  testWidgets('an ended link says so, in Search and in the dialog', (
    tester,
  ) async {
    final server = FakeServer()
      ..linkRefusal = (409, 'share_link_ended', 'This link has ended.');
    await pumpApp(tester, desktop, server: server, sidebarFolded: false);

    await _search(tester, _link);
    expect(find.text('This link has ended.'), findsOneWidget);

    await _addFromLink(tester, _link);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('This link has ended.'),
      ),
      findsOneWidget,
    );
    expect(server.linksAdded, isEmpty);
  });
}
