// Share links: made from a song's, an album's or a playlist's menu, copied
// as they are made, and looked after on the Shared links page.

import 'package:flutter/gestures.dart';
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

/// A fake server whose clock is the test's, as the app's is; or [ahead] of
/// it by so many seconds, as a server's can be of a computer's.
FakeServer _server(WidgetTester tester, {int ahead = 0}) =>
    FakeServer()
      ..serverSeconds = () =>
          tester.binding.clock.now().millisecondsSinceEpoch ~/ 1000 + ahead;

/// A row of an open desktop menu, or of the chooser beside one.
Finder _item(String label) => find.byWidgetPredicate(
  (widget) => switch (widget) {
    MenuItemButton(child: Text(:final data)) ||
    SubmenuButton(child: Text(:final data)) => data == label,
    _ => false,
  },
);

/// Whether the length [label] is the one ticked in the chooser.
bool _ticked(WidgetTester tester, String label) => find
    .descendant(of: _item(label), matching: find.byIcon(Icons.check))
    .evaluate()
    .isNotEmpty;

/// A mouse, as on a desktop: it comes to rest on what it points at, so what
/// shows on hover has shown, before it clicks.
class _Mouse {
  _Mouse._(this._tester, this._gesture);

  static Future<_Mouse> plugIn(WidgetTester tester) async {
    final gesture = await tester.createGesture(
      pointer: _pointer,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    return _Mouse._(tester, gesture);
  }

  static const _pointer = 7;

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
    await _gesture.downWithCustomEvent(
      at,
      PointerDownEvent(
        pointer: _pointer,
        device: 1,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
        position: at,
      ),
    );
    await _gesture.up();
    await _tester.pumpAndSettle();
  }
}

/// What [server]'s link [id] lasts from now, in days, by the server's clock.
double _daysLeft(FakeServer server, String id) =>
    (server.shareLinks.firstWhere((link) => link['id'] == id)['expires_at'] -
        server.serverSeconds()) /
    _day;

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
  testWidgets('on a desktop, an album is shared from its menu for as long '
      'as is chosen beside it, copied, and listed', (tester) async {
    final server = _server(tester)
      ..shareTitles[okComputerAlbumId] = 'OK Computer';
    await pumpApp(tester, desktop, server: server);
    final copied = _clipboard(tester);
    final mouse = await _Mouse.plugIn(tester);

    final tile = find
        .ancestor(
          of: find.text('OK Computer'),
          matching: find.byType(CoverTile),
        )
        .first;
    await mouse.pointAt(tile);
    await mouse.click(
      find.descendant(of: tile, matching: find.byTooltip('Album options')),
    );
    await mouse.pointAt(_item('Share link'));
    // The lengths, beside the menu; an administrator's include no end.
    for (final length in ['1 day', '7 days', '30 days', 'No end']) {
      expect(_item(length), findsOneWidget, reason: length);
    }
    expect(server.shareLinks, isEmpty, reason: 'nothing made yet');
    await mouse.click(_item('30 days'));
    // The link comes back, is copied, and the toast comes up.
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(server.shareLinks, hasLength(1));
    final link = server.shareLinks.single;
    expect(link['kind'], 'album');
    expect(link['item_id'], okComputerAlbumId);
    expect(link['expires_at'] - link['created_at'], 30 * _day);
    expect(copied.single, startsWith('https://music.example.org/s/'));
    expect(find.text('Link copied · 30 days'), findsOneWidget);

    // The toast leads to it.
    await tester.tap(find.widgetWithText(SnackBarAction, 'Links'));
    await tester.pumpAndSettle();
    expect(find.text('Shared links'), findsOneWidget);
    expect(find.text('30 days left'), findsOneWidget);
    // On a desktop it has a menu rather than unfolding.
    expect(find.byTooltip('Link options'), findsOneWidget);
    expect(find.text('Turn off'), findsNothing);
  });

  testWidgets('on a phone, Share link asks how long, and makes a link for '
      'that long', (tester) async {
    final server = _server(tester)
      ..shareTitles[okComputerAlbumId] = 'OK Computer';
    await pumpApp(tester, phone, server: server);
    _clipboard(tester);

    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Album options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Share link'));
    await tester.pumpAndSettle();
    // As its arrow says, it goes on to how long the link lasts.
    expect(server.shareLinks, isEmpty);
    await tester.tap(find.text('7 days'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final link = server.shareLinks.single;
    expect(link['expires_at'] - link['created_at'], 7 * _day);
    expect(find.text('Link copied · 7 days'), findsOneWidget);
  });

  testWidgets("on a desktop, a link's menu says and changes how long it "
      'lasts, by the server\'s clock too, goes to it, and turns it off', (
    tester,
  ) async {
    // The server's clock a little ahead of the computer's: a link made to
    // last a week has a moment more than a week left here.
    final server = _server(tester, ahead: 30);
    _link(server, id: 'one', title: 'OK Computer', opened: 3);
    await pumpApp(tester, desktop, server: server);
    await _openSharedLinks(tester);
    final mouse = await _Mouse.plugIn(tester);

    expect(find.text('7 days left'), findsOneWidget);
    // Pressed, its menu opens where it was pressed.
    await mouse.click(find.text('OK Computer'));
    expect(_item('Turn off'), findsOneWidget);
    await mouse.pointAt(_item('Lasts'));
    expect(_ticked(tester, '7 days'), isTrue);
    expect(_ticked(tester, '30 days'), isFalse);
    await mouse.click(_item('30 days'));
    expect(_daysLeft(server, 'one'), closeTo(30, 0.001));
    expect(find.text('30 days left'), findsOneWidget);

    // Right-clicked, the same menu, the new length ticked; and back.
    await mouse.rightClick(find.text('Album · Radiohead · opened 3 times'));
    await mouse.pointAt(_item('Lasts'));
    expect(_ticked(tester, '30 days'), isTrue);
    await mouse.click(_item('7 days'));
    expect(_daysLeft(server, 'one'), closeTo(7, 0.001));
    await mouse.click(find.byTooltip('Link options'));
    await mouse.pointAt(_item('Lasts'));
    expect(_ticked(tester, '7 days'), isTrue);
    expect(_ticked(tester, '30 days'), isFalse);

    // To the album it shares, and back.
    await mouse.click(_item('Go to album'));
    expect(find.text('Shared links'), findsNothing);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    await mouse.click(find.byTooltip('Link options'));
    await mouse.click(_item('Turn off'));
    expect(server.shareLinks, isEmpty);
    expect(find.text('"OK Computer" is no longer shared'), findsOneWidget);
    expect(find.textContaining('No links yet.'), findsOneWidget);
  });

  testWidgets('on a phone, a link unfolds to last longer, by the server\'s '
      'clock too, or to be taken back', (tester) async {
    final server = _server(tester, ahead: 30);
    _link(server, id: 'one', title: 'OK Computer', opened: 3);
    await pumpApp(tester, phone, server: server);
    await _openSharedLinks(tester);
    bool chosen(String label) => tester
        .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label))
        .selected;

    expect(find.text('7 days left'), findsOneWidget);
    expect(find.text('Album · Radiohead · opened 3 times'), findsOneWidget);
    expect(find.text('Turn off'), findsNothing);

    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    expect(chosen('7 days'), isTrue);
    await tester.tap(find.widgetWithText(ChoiceChip, '30 days'));
    await tester.pumpAndSettle();
    expect(_daysLeft(server, 'one'), closeTo(30, 0.001));
    expect(find.text('30 days left'), findsOneWidget);
    expect(chosen('30 days'), isTrue);
    await tester.tap(find.widgetWithText(ChoiceChip, '7 days'));
    await tester.pumpAndSettle();
    expect(chosen('7 days'), isTrue);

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
    final mouse = await _Mouse.plugIn(tester);

    expect(find.text('No end'), findsOneWidget);
    expect(find.text('Pablo Honey'), findsNothing);

    await mouse.click(find.widgetWithText(ChoiceChip, 'Everyone'));
    expect(find.text('Pablo Honey'), findsOneWidget);
    expect(find.text('sam · Album · Radiohead'), findsOneWidget);

    await mouse.click(find.text('OK Computer'));
    await mouse.pointAt(_item('Lasts'));
    expect(_ticked(tester, 'No end'), isTrue);
  });

  testWidgets('someone not an administrator sees only their own, and no '
      'link that never ends', (tester) async {
    final server = _server(tester);
    server.accounts['admin']!.isAdmin = false;
    _link(server, id: 'mine', title: 'OK Computer');
    await pumpApp(tester, desktop, server: server);
    await _openSharedLinks(tester);
    final mouse = await _Mouse.plugIn(tester);

    expect(find.widgetWithText(ChoiceChip, 'Everyone'), findsNothing);
    await mouse.click(find.text('OK Computer'));
    await mouse.pointAt(_item('Lasts'));
    expect(_item('30 days'), findsOneWidget);
    expect(_item('No end'), findsNothing);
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
