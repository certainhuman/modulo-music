// What the sidebar lists: what the person has pinned there, in their order,
// kept on the server so it is the same wherever they sign in. Pinned and
// unpinned from menus, moved by dragging, and the copy last seen without
// the server.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/menus.dart';

Finder _inSidebar(String text) =>
    find.descendant(of: find.byType(Sidebar), matching: find.text(text));

/// The titles of the sidebar's rows, top to bottom.
List<String> _sidebar(WidgetTester tester) {
  final titles = [
    for (final element
        in find
            .descendant(
              of: find.byType(Sidebar),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Text &&
                    const [
                      'Favorite songs',
                      'Dinner',
                      'Running',
                      'OK Computer',
                      'Fixtures',
                      'Radiohead',
                    ].contains(widget.data),
              ),
            )
            .evaluate())
      (element.widget as Text).data!,
  ];
  final tops = {
    for (final title in titles) title: tester.getTopLeft(_inSidebar(title)).dy,
  };
  return titles..sort((a, b) => tops[a]!.compareTo(tops[b]!));
}

/// A row of an open desktop menu, by its own label.
Finder _item(String label) => find.byWidgetPredicate(
  (widget) => switch (widget) {
    MenuItemButton(child: Text(:final data)) => data == label,
    _ => false,
  },
);

Finder _cover(String title) => find.byWidgetPredicate(
  (widget) => widget is CoverTile && widget.title == title,
);

/// A mouse that comes to rest before it clicks, as a person's does.
class _Mouse {
  _Mouse._(this._tester, this._gesture);

  static Future<_Mouse> plugIn(WidgetTester tester) async {
    final gesture = await tester.createGesture(
      pointer: 7,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    return _Mouse._(tester, gesture);
  }

  final WidgetTester _tester;
  final TestGesture _gesture;

  Future<void> moveTo(Offset at) async {
    await _gesture.moveTo(at);
    await _tester.pump(const Duration(milliseconds: 500));
    await _tester.pumpAndSettle();
  }

  Future<void> click(Finder target) async {
    await moveTo(_tester.getCenter(target));
    await _gesture.down(_tester.getCenter(target));
    await _gesture.up();
    await _tester.pumpAndSettle();
  }

  Future<void> rightClick(Finder target) async {
    final at = _tester.getCenter(target);
    await moveTo(at);
    await _gesture.downWithCustomEvent(
      at,
      PointerDownEvent(
        pointer: 7,
        device: 1,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
        position: at,
      ),
    );
    await _gesture.up();
    await _tester.pumpAndSettle();
  }

  /// Drags [what] down by [by], in small steps, as a hand does.
  Future<void> drag(Finder what, double by) async {
    final from = _tester.getCenter(what);
    await moveTo(from);
    await _gesture.down(from);
    await _tester.pump();
    for (var step = 1; step <= 10; step++) {
      await _gesture.moveTo(from + Offset(0, by * step / 10));
      await _tester.pump(const Duration(milliseconds: 16));
    }
    await _gesture.up();
    await _tester.pumpAndSettle();
  }
}

void main() {
  testWidgets('the sidebar lists the favorite songs until something is '
      'pinned, with no kinds, filter or order of its own', (tester) async {
    final server = FakeServer()..addPlaylist('Dinner');
    await pumpApp(tester, desktop, server: server, sidebarFolded: false);

    expect(_sidebar(tester), ['Favorite songs']);
    expect(
      find.descendant(
        of: find.byType(Sidebar),
        matching: find.byType(ChoiceChip),
      ),
      findsNothing,
    );
    expect(find.byTooltip('Sort library'), findsNothing);
  });

  testWidgets('pinned from a menu, it is listed, and kept on the server; '
      'unpinned from its row, it goes', (tester) async {
    final server = FakeServer();
    await pumpApp(tester, desktop, server: server, sidebarFolded: false);
    final mouse = await _Mouse.plugIn(tester);

    await mouse.rightClick(_cover('OK Computer'));
    await mouse.click(_item('Pin to sidebar'));
    expect(_sidebar(tester), ['Favorite songs', 'OK Computer']);
    expect(server.pinsOf('admin'), [
      {'kind': 'favorites'},
      {'kind': 'album', 'id': okComputerAlbumId},
    ]);

    // Its menu says it is pinned, wherever it is opened.
    await mouse.rightClick(_cover('OK Computer'));
    expect(_item('Unpin from sidebar'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await mouse.rightClick(_inSidebar('OK Computer'));
    await mouse.click(_item('Unpin from sidebar'));
    expect(_sidebar(tester), ['Favorite songs']);
    expect(server.pinsOf('admin'), [
      {'kind': 'favorites'},
    ]);
  });

  testWidgets('what is pinned comes from the server, in its order, and a '
      'row dragged elsewhere moves its pin there', (tester) async {
    final server = FakeServer();
    final dinner = server.addPlaylist('Dinner');
    server.pinsOf('admin')
      ..clear()
      ..addAll([
        {'kind': 'playlist', 'id': dinner.id},
        {'kind': 'album', 'id': okComputerAlbumId},
        {'kind': 'favorites'},
      ]);
    await pumpApp(tester, desktop, server: server, sidebarFolded: false);
    final mouse = await _Mouse.plugIn(tester);
    expect(_sidebar(tester), ['Dinner', 'OK Computer', 'Favorite songs']);

    // Dinner, dragged down below OK Computer.
    final rowHeight =
        tester.getTopLeft(_inSidebar('OK Computer')).dy -
        tester.getTopLeft(_inSidebar('Dinner')).dy;
    await mouse.drag(_inSidebar('Dinner'), rowHeight * 1.2);

    expect(_sidebar(tester), ['OK Computer', 'Dinner', 'Favorite songs']);
    expect(server.pinsOf('admin'), [
      {'kind': 'album', 'id': okComputerAlbumId},
      {'kind': 'playlist', 'id': dinner.id},
      {'kind': 'favorites'},
    ]);

    // A click still opens it.
    await mouse.click(_inSidebar('Dinner'));
    expect(find.byTooltip('Playlist options'), findsOneWidget);
  });

  testWidgets('folded, the sidebar shows the covers of what is pinned', (
    tester,
  ) async {
    final server = FakeServer()..addPlaylist('Dinner');
    server.pinsOf('admin').add({'kind': 'album', 'id': okComputerAlbumId});
    await pumpApp(tester, desktop, server: server);

    expect(
      find.descendant(of: find.byType(Sidebar), matching: find.byType(Tooltip)),
      findsWidgets,
    );
    expect(find.byTooltip('OK Computer'), findsOneWidget);
    expect(find.byTooltip('Favorite songs'), findsOneWidget);
    expect(find.byTooltip('Dinner'), findsNothing);
  });

  testWidgets('a refusal puts the pins back as they were, and says why', (
    tester,
  ) async {
    final server = FakeServer()..pinsBroken = true;
    await pumpApp(tester, desktop, server: server, sidebarFolded: false);
    final mouse = await _Mouse.plugIn(tester);

    await mouse.rightClick(_cover('OK Computer'));
    await mouse.click(_item('Pin to sidebar'));

    expect(_sidebar(tester), ['Favorite songs']);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('without the server the pins last seen are listed, and none '
      'can be changed', (tester) async {
    FakeServer online() =>
        FakeServer()
          ..pinsOf('admin').add({'kind': 'album', 'id': okComputerAlbumId});
    final first = await pumpApp(
      tester,
      desktop,
      server: online(),
      sidebarFolded: false,
    );
    expect(_sidebar(tester), ['Favorite songs', 'OK Computer']);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    final server = online()..unreachable = true;
    await pumpApp(
      tester,
      desktop,
      server: server,
      sidebarFolded: false,
      prepare: (app) async =>
          app.offline.documents.addAll(first.offline.documents),
    );
    expect(_sidebar(tester), ['Favorite songs', 'OK Computer']);
    final mouse = await _Mouse.plugIn(tester);
    await mouse.rightClick(_inSidebar('OK Computer'));
    expect(menuEntryEnabled(tester, 'Unpin from sidebar'), isFalse);
  });

  testWidgets("a phone, which has no sidebar, offers no pins in its menus", (
    tester,
  ) async {
    await pumpApp(tester, phone, libraryView: LibraryView.albums);
    await tester.longPress(find.text('OK Computer'));
    await tester.pumpAndSettle();
    // Held, a cover's menu comes up over the page, as it can then be moved.
    expect(
      find.byWidgetPredicate(
        (widget) => widget is BottomSheet || widget is PhoneMenuScope,
      ),
      findsOneWidget,
    );
    expect(find.text('Pin to sidebar'), findsNothing);
  });
}
