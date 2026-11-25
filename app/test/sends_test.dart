// Sending songs, albums and playlists to others on the server, and what
// was sent shown at the top of Home.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/album_page.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/widgets/shelf.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile));

Finder get _sentShelf =>
    find.ancestor(of: find.text('Sent to you'), matching: find.byType(Shelf));

Finder _inSent(Finder matching) =>
    find.descendant(of: _sentShelf, matching: matching);

/// OK Computer, as Sam sent it.
Map<String, dynamic> albumSent({String id = 'send-1', bool seen = false}) => {
  'id': id,
  'from': {'id': 'account-sam', 'username': 'sam'},
  'kind': 'album',
  'sent_at': 1700000000,
  'seen': seen,
  'album': {
    'id': okComputerAlbumId,
    'title': 'OK Computer',
    'artists': [
      {'name': 'Radiohead'},
    ],
  },
};

/// Night Drive, as Alex sent it.
Map<String, dynamic> songSent() => {
  'id': 'send-2',
  'from': {'id': 'account-alex', 'username': 'alex'},
  'kind': 'track',
  'sent_at': 1700000000,
  'seen': true,
  'track': {
    'id': nightDriveTrackId,
    'title': 'Night Drive',
    'artists': [
      {'name': 'Radiohead'},
    ],
    'renditions': [
      {'id': 'rendition-night', 'codec': 'flac', 'lossless': true},
    ],
    'album': {'id': okComputerAlbumId, 'title': 'OK Computer'},
  },
};

Future<void> _sendToSam(WidgetTester tester) async {
  await tester.tap(find.text('Send to…'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, 'sam'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('what was sent comes first on Home, says who from, and '
      'opens', (tester) async {
    final server = FakeServer()..sends.addAll([albumSent(), songSent()]);
    await pumpApp(tester, desktop, server: server, start: Destination.home);

    expect(_sentShelf, findsOneWidget);
    expect(_inSent(find.text('From sam')), findsOneWidget);
    expect(_inSent(find.text('From alex')), findsOneWidget);
    expect(_inSent(find.text('Night Drive')), findsOneWidget);
    // Above whatever else Home has.
    expect(tester.widget<Shelf>(find.byType(Shelf).first).title, 'Sent to you');

    await tester.tap(_inSent(find.text('OK Computer')));
    await tester.pumpAndSettle();
    expect(find.byType(AlbumPage), findsOneWidget);
    expect(server.seenSends, ['send-1']);
  });

  testWidgets('what was sent is put away from its menu', (tester) async {
    final server = FakeServer()..sends.add(albumSent());
    await pumpApp(tester, desktop, server: server, start: Destination.home);
    await tester.longPress(_inSent(find.text('OK Computer')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    expect(server.dismissedSends, ['send-1']);
    expect(_sentShelf, findsNothing);
  });

  testWidgets('something sent while the app is open is said, and opens', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop, start: Destination.home);
    expect(_sentShelf, findsNothing);
    app.server.devices.sendToThisAccount(albumSent(id: 'send-9'));
    await tester.pumpAndSettle();
    expect(find.text('sam sent you OK Computer.'), findsOneWidget);
    expect(_sentShelf, findsOneWidget);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byType(AlbumPage), findsOneWidget);
    expect(app.server.seenSends, ['send-9']);
  });

  testWidgets('an album, a song and a playlist of your own are sent from '
      'their menus', (tester) async {
    final server = FakeServer()..addAccount('sam', 'x');
    final mix = server.addPlaylist('Mix', [nightDriveTrackId]);
    await pumpApp(tester, desktop, server: server);
    final sam = server.accounts['sam']!.id;

    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Album options'));
    await tester.pumpAndSettle();
    await _sendToSam(tester);
    expect(server.sendRequests.last, {
      'to': [sam],
      'kind': 'album',
      'id': okComputerAlbumId,
    });
    expect(find.text('Sent "OK Computer" to sam.'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byType(ChoiceChip),
        matching: find.text('Playlists'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_row('Mix').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Playlist options'));
    await tester.pumpAndSettle();
    await _sendToSam(tester);
    expect(server.sendRequests.last['kind'], 'playlist');
    expect(server.sendRequests.last['id'], mix.id);

    await tester.tap(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.byTooltip('More'),
      ),
    );
    await tester.pumpAndSettle();
    await _sendToSam(tester);
    expect(server.sendRequests.last['kind'], 'track');
    expect(server.sendRequests.last['id'], nightDriveTrackId);
  });
}
