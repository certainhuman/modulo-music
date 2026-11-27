// Share links: made from a song's, an album's or a playlist's menu, copied
// as they are made, and looked after on the Shared links page.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/public_address_card.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

const _day = 86400;

/// What the app put on the clipboard.
List<String> _clipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(
          (call.arguments as Map<Object?, Object?>)['text']! as String,
        );
      }
      return null;
    },
  );
  return copied;
}

Future<void> _albumMenu(WidgetTester tester, String title, String item) async {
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

/// A fake server whose clock is the test's, as the app's is.
FakeServer _server(WidgetTester tester) =>
    FakeServer()
      ..serverSeconds = () =>
          tester.binding.clock.now().millisecondsSinceEpoch ~/ 1000;

Future<void> _openSharedLinks(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Account').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Shared links'));
  await tester.pumpAndSettle();
}

/// A link in the fake server, as one made earlier.
Map<String, dynamic> _link(
  FakeServer server, {
  required String id,
  required String title,
  String owner = 'admin',
  int? days = 7,
  int opened = 0,
}) {
  final now = server.serverSeconds();
  final link = <String, dynamic>{
    'id': id,
    'kind': 'album',
    'item_id': okComputerAlbumId,
    'title': title,
    'artist': 'Radiohead',
    'album_id': okComputerAlbumId,
    'created_at': now,
    'expires_at': days == null ? null : now + days * _day,
    'opened_count': opened,
    'last_opened_at': null,
    'owner_name': owner,
  };
  server.shareLinks.add(link);
  return link;
}

void main() {
  testWidgets('an album shared from its menu is copied, and listed', (
    tester,
  ) async {
    final server = _server(tester)
      ..shareTitles[okComputerAlbumId] = 'OK Computer';
    await pumpApp(tester, desktop, server: server);
    final copied = _clipboard(tester);

    await _albumMenu(tester, 'OK Computer', 'Share link');
    // The link comes back, is copied, and the toast comes up.
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(server.shareLinks, hasLength(1));
    final link = server.shareLinks.single;
    expect(link['kind'], 'album');
    expect(link['item_id'], okComputerAlbumId);
    expect(link['expires_at'] - link['created_at'], 7 * _day);
    expect(copied.single, startsWith('https://music.example.org/s/'));
    expect(find.text('Link copied · 7 days'), findsOneWidget);

    // The toast leads to it.
    await tester.tap(find.widgetWithText(SnackBarAction, 'Links'));
    await tester.pumpAndSettle();
    expect(find.text('Shared links'), findsOneWidget);
    expect(find.text('OK Computer'), findsOneWidget);
    expect(find.text('7 days left'), findsOneWidget);
    // Unfolded, as the one just made.
    expect(find.text('Turn off'), findsOneWidget);
  });

  testWidgets('a link unfolds to last longer, or to be taken back', (
    tester,
  ) async {
    final server = _server(tester);
    _link(server, id: 'one', title: 'OK Computer', opened: 3);
    await pumpApp(tester, desktop, server: server);
    await _openSharedLinks(tester);

    expect(find.text('7 days left · opened 3 times'), findsOneWidget);
    expect(find.text('Album · Radiohead'), findsOneWidget);
    expect(find.text('Turn off'), findsNothing);

    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '30 days'));
    await tester.pumpAndSettle();
    final link = server.shareLinks.single;
    expect(link['expires_at'] - server.serverSeconds(), closeTo(30 * _day, 5));
    expect(find.text('30 days left · opened 3 times'), findsOneWidget);

    await tester.tap(find.text('Turn off'));
    await tester.pumpAndSettle();
    expect(server.shareLinks, isEmpty);
    expect(find.text('"OK Computer" is no longer shared'), findsOneWidget);
    expect(find.textContaining('No links yet.'), findsOneWidget);
  });

  testWidgets('administrators may make links that never end and see '
      'everyone\'s', (tester) async {
    final server = _server(tester);
    _link(server, id: 'mine', title: 'OK Computer', days: null);
    _link(server, id: 'sams', title: 'Pablo Honey', owner: 'sam');
    await pumpApp(tester, desktop, server: server);
    await _openSharedLinks(tester);

    expect(find.text('No end'), findsOneWidget);
    expect(find.text('Pablo Honey'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Everyone'));
    await tester.pumpAndSettle();
    expect(find.text('Pablo Honey'), findsOneWidget);
    expect(find.text('sam · Album · Radiohead'), findsOneWidget);

    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ChoiceChip, 'No end'), findsOneWidget);
  });

  testWidgets('someone not an administrator sees only their own, and no '
      'link that never ends', (tester) async {
    final server = _server(tester);
    server.accounts['admin']!.isAdmin = false;
    _link(server, id: 'mine', title: 'OK Computer');
    await pumpApp(tester, desktop, server: server);
    await _openSharedLinks(tester);

    expect(find.widgetWithText(ChoiceChip, 'Everyone'), findsNothing);
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ChoiceChip, '30 days'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'No end'), findsNothing);
  });

  testWidgets('the public address is set in place in Administration', (
    tester,
  ) async {
    final server = _server(tester);
    await pumpApp(tester, desktop, server: server);
    await openAdministration(tester);
    final card = find.byType(PublicAddressCard, skipOffstage: false);
    await scrollTo(tester, find.text('Public address'));
    final field = find.descendant(of: card, matching: find.byType(TextField));

    expect(find.widgetWithText(FilledButton, 'Save'), findsNothing);
    await tester.enterText(field, 'music.example.org');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(server.publicAddress, isNull);
    expect(find.textContaining('does not start with https://'), findsOneWidget);

    await tester.enterText(field, 'https://Music.Example.org/');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(server.publicAddress, 'https://music.example.org');
    expect(find.widgetWithText(FilledButton, 'Save'), findsNothing);
  });
}
