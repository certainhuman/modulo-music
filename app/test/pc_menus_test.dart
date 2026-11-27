// The "…" menus as a desktop has them: short rows with icons in groups, the
// "…" of a track waiting for the pointer, a right click opening the menu
// where the pointer is, the keyboard moving about it, and "Add to playlist"
// choosing beside the menu, finding a playlist or naming a new one there.
// A phone keeps its own menus and sheet.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile)).first;

Finder _more(String title) =>
    find.descendant(of: _row(title), matching: find.byTooltip('More'));

/// A row of an open desktop menu, or of the chooser beside one, by its own
/// label.
Finder _item(String label) => find.byWidgetPredicate(
  (widget) => switch (widget) {
    MenuItemButton(child: Text(:final data)) ||
    SubmenuButton(child: Text(:final data)) => data == label,
    _ => false,
  },
);

List<String> _queued(WidgetTester tester) => [
  for (final item in ProviderScope.containerOf(
    tester.element(find.byType(ModuloApp)),
  ).read(playbackProvider).queue)
    item.track.title,
];

/// How visible the "…" of the row showing [title] is.
double _shown(WidgetTester tester, String title) => tester
    .widget<AnimatedOpacity>(
      find
          .ancestor(of: _more(title), matching: find.byType(AnimatedOpacity))
          .first,
    )
    .opacity;

/// What is labelled in the row of a menu that has the keyboard's focus.
String? _focused(WidgetTester tester) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return null;
  final texts = find.descendant(
    of: find.byElementPredicate((element) => element == context),
    matching: find.byType(Text),
  );
  return texts.evaluate().isEmpty
      ? null
      : (texts.evaluate().first.widget as Text).data;
}

/// A mouse, pointing at things and clicking them as a person would: it
/// comes to rest first, so what shows on hover has shown.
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

  Future<void> pointAt(Finder target) => moveTo(_tester.getCenter(target));

  Future<void> moveTo(Offset at) async {
    await _gesture.moveTo(at);
    await _tester.pump(const Duration(milliseconds: 500));
    await _tester.pumpAndSettle();
  }

  Future<void> click(Finder target) async {
    await pointAt(target);
    await _gesture.down(_tester.getCenter(target));
    await _gesture.up();
    await _tester.pumpAndSettle();
  }

  /// Clicks with the right button at [at], where the mouse is moved first.
  Future<void> rightClick(Offset at) async {
    await moveTo(at);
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

/// [labels] are shown top to bottom in that order.
void _expectInOrder(WidgetTester tester, List<String> labels) {
  final tops = [for (final label in labels) tester.getTopLeft(_item(label)).dy];
  for (var i = 1; i < tops.length; i++) {
    expect(
      tops[i],
      greaterThan(tops[i - 1]),
      reason: '"${labels[i]}" should be below "${labels[i - 1]}"',
    );
  }
}

FakeServer _withPlaylists() => FakeServer()
  ..addPlaylist('Running')
  ..addPlaylist('Dinner', [nightDriveTrackId]);

Future<void> _openOkComputer(WidgetTester tester) async {
  await tester.tap(
    find
        .ancestor(
          of: find.text('OK Computer'),
          matching: find.byWidgetPredicate(
            (widget) => widget is ListTile || widget is CoverTile,
          ),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

void main() {
  group('on a desktop', () {
    testWidgets("a track's … waits for the pointer, and its menu is short "
        'rows with icons, in groups, clear of the button', (tester) async {
      await pumpApp(tester, desktop, server: _withPlaylists());
      await _openOkComputer(tester);
      final mouse = await _Mouse.plugIn(tester);

      await mouse.pointAt(find.text('Airbag'));
      expect(_shown(tester, 'Airbag'), 1);
      expect(_shown(tester, 'Paranoid Android'), 0);
      await mouse.pointAt(find.text('Paranoid Android'));
      expect(_shown(tester, 'Airbag'), 0);
      expect(_shown(tester, 'Paranoid Android'), 1);

      await mouse.click(_more('Paranoid Android'));
      _expectInOrder(tester, [
        'Play next',
        'Add to queue',
        'Start radio',
        'Add to playlist',
        'Go to artist',
        'Share link',
        'Find better audio',
      ]);
      // On its album's page, going to it is no use.
      expect(find.text('Go to album'), findsNothing);
      expect(tester.getSize(_item('Play next')).height, DesktopMenu.rowHeight);
      expect(
        find.descendant(
          of: _item('Add to playlist'),
          matching: find.byIcon(Icons.playlist_add),
        ),
        findsOneWidget,
      );
      // The groups are set apart.
      expect(
        find.descendant(
          of: find.byType(MenuAnchor),
          matching: find.byType(Divider),
        ),
        findsNWidgets(3),
      );
      // It hangs from the button, rather than over it.
      final menu = Rect.fromPoints(
        tester.getTopLeft(_item('Play next')),
        tester.getBottomRight(_item('Find better audio')),
      );
      expect(menu.overlaps(tester.getRect(_more('Paranoid Android'))), isFalse);

      // The pointer has left the row for the menu; its "…" stays.
      expect(_shown(tester, 'Paranoid Android'), 1);

      // With nothing playing, it plays.
      await mouse.click(_item('Add to queue'));
      expect(_queued(tester), ['Paranoid Android']);
      expect(_item('Play next'), findsNothing);
      // Gone again once the pointer moves on.
      await mouse.pointAt(find.text('Airbag'));
      expect(_shown(tester, 'Paranoid Android'), 0);
    });

    testWidgets('a right click opens the same menu where the pointer is', (
      tester,
    ) async {
      await pumpApp(tester, desktop, server: _withPlaylists());
      await _openOkComputer(tester);
      final mouse = await _Mouse.plugIn(tester);

      final at =
          tester.getCenter(find.text('Paranoid Android')) + const Offset(60, 0);
      await mouse.rightClick(at);

      final first = tester.getTopLeft(_item('Play next'));
      expect(first.dx, moreOrLessEquals(at.dx, epsilon: 1));
      expect(first.dy - at.dy, inInclusiveRange(0, Space.sm));
      _expectInOrder(tester, ['Play next', 'Add to queue', 'Start radio']);

      await mouse.click(_item('Play next'));
      expect(_queued(tester), ['Paranoid Android']);
      expect(_item('Play next'), findsNothing);

      // And again, then away: a click elsewhere closes it, doing nothing.
      await mouse.rightClick(at);
      expect(_item('Play next'), findsOneWidget);
      await mouse.click(find.text('OK Computer').first);
      expect(_item('Play next'), findsNothing);
      expect(_queued(tester), ['Paranoid Android']);
    });

    testWidgets('Add to playlist opens a chooser beside the menu, where a '
        'playlist is picked', (tester) async {
      final server = _withPlaylists();
      final running = server.playlists.firstWhere((p) => p.name == 'Running');
      await pumpApp(tester, desktop, server: server);
      await _openOkComputer(tester);
      final mouse = await _Mouse.plugIn(tester);

      await mouse.click(_more('Paranoid Android'));
      await mouse.pointAt(_item('Add to playlist'));

      // Beside the menu, ready to be typed in.
      final field = find.widgetWithText(TextField, 'Find a playlist');
      expect(field, findsOneWidget);
      expect(
        tester.getRect(field).overlaps(tester.getRect(_item('Play next'))),
        isFalse,
      );
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      _expectInOrder(tester, ['New playlist', 'Dinner', 'Running']);
      expect(tester.getSize(_item('Running')).height, DesktopMenu.rowHeight);

      await mouse.click(_item('Running'));

      expect(running.trackIds, [paranoidAndroidTrackId]);
      expect(
        find.text('Added "Paranoid Android" to "Running".'),
        findsOneWidget,
      );
      // The chooser and the menu are gone, and no sheet came up.
      expect(field, findsNothing);
      expect(_item('Play next'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
    });

    testWidgets('typing finds a playlist, and Enter adds to the first found', (
      tester,
    ) async {
      final server = _withPlaylists();
      final dinner = server.playlists.firstWhere((p) => p.name == 'Dinner');
      await pumpApp(tester, desktop, server: server);
      await _openOkComputer(tester);
      final mouse = await _Mouse.plugIn(tester);

      await mouse.click(_more('Paranoid Android'));
      await mouse.pointAt(_item('Add to playlist'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Find a playlist'),
        'din',
      );
      await tester.pumpAndSettle();

      expect(_item('Dinner'), findsOneWidget);
      expect(_item('Running'), findsNothing);
      // Or one of that name could be made.
      expect(_item('New playlist "din"'), findsOneWidget);

      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(dinner.trackIds, [nightDriveTrackId, paranoidAndroidTrackId]);
      expect(
        find.text('Added "Paranoid Android" to "Dinner".'),
        findsOneWidget,
      );
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('a name no playlist has makes one of that name, at once', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, server: _withPlaylists());
      await _openOkComputer(tester);
      final mouse = await _Mouse.plugIn(tester);

      await mouse.click(_more('Paranoid Android'));
      await mouse.pointAt(_item('Add to playlist'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Find a playlist'),
        'Slow',
      );
      await tester.pumpAndSettle();
      expect(_item('Dinner'), findsNothing);

      await mouse.click(_item('New playlist "Slow"'));

      final slow = app.server.playlists.firstWhere((p) => p.name == 'Slow');
      expect(slow.trackIds, [paranoidAndroidTrackId]);
      expect(find.text('Added "Paranoid Android" to "Slow".'), findsOneWidget);
      // Named in place: no dialog asked.
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('New playlist with nothing typed asks its name in the same '
        'field', (tester) async {
      final app = await pumpApp(tester, desktop, server: _withPlaylists());
      await _openOkComputer(tester);
      final mouse = await _Mouse.plugIn(tester);

      await mouse.click(_more('Paranoid Android'));
      await mouse.pointAt(_item('Add to playlist'));
      await mouse.click(_item('New playlist'));

      // Still open, the field now for the name, the list out of the way.
      final name = find.widgetWithText(TextField, 'Name the new playlist');
      expect(name, findsOneWidget);
      expect(tester.widget<TextField>(name).focusNode!.hasFocus, isTrue);
      expect(_item('Running'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);

      await tester.enterText(name, 'Late');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final late = app.server.playlists.firstWhere((p) => p.name == 'Late');
      expect(late.trackIds, [paranoidAndroidTrackId]);
      expect(find.text('Added "Paranoid Android" to "Late".'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets("the keyboard opens a row's menu and moves about it", (
      tester,
    ) async {
      await pumpApp(tester, desktop, server: _withPlaylists());
      await _openOkComputer(tester);

      // The row has the focus, as after tabbing to it.
      Focus.of(tester.element(find.text('Paranoid Android'))).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
      await tester.pumpAndSettle();
      expect(_item('Play next'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(_focused(tester), 'Play next');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(_focused(tester), 'Add to queue');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(_queued(tester), ['Paranoid Android']);
      expect(_item('Play next'), findsNothing);

      // The Menu key too; Escape closes it, doing nothing.
      Focus.of(tester.element(find.text('Airbag'))).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await tester.pumpAndSettle();
      expect(_item('Play next'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_item('Play next'), findsNothing);
      expect(_queued(tester), ['Paranoid Android']);
    });

    testWidgets("a track's … shows when the keyboard gets to it", (
      tester,
    ) async {
      await pumpApp(tester, desktop, server: _withPlaylists());
      await _openOkComputer(tester);
      expect(_shown(tester, 'Paranoid Android'), 0);

      Focus.of(
        tester.element(
          find.descendant(
            of: _more('Paranoid Android'),
            matching: find.byIcon(Icons.more_horiz),
          ),
        ),
      ).requestFocus();
      await tester.pumpAndSettle();
      expect(_shown(tester, 'Paranoid Android'), 1);
    });

    testWidgets("an album's menu adds all its songs to a playlist", (
      tester,
    ) async {
      final server = _withPlaylists();
      final running = server.playlists.firstWhere((p) => p.name == 'Running');
      await pumpApp(tester, desktop, server: server);
      final mouse = await _Mouse.plugIn(tester);

      final cover = find
          .ancestor(
            of: find.text('OK Computer'),
            matching: find.byType(CoverTile),
          )
          .first;
      await mouse.rightClick(tester.getCenter(cover));
      _expectInOrder(tester, [
        'Play',
        'Shuffle',
        'Play next',
        'Add to queue',
        'Start radio',
        'Add to playlist',
        'Share link',
        'Download',
        'Go to artist',
        'Refresh',
        'Remove from library',
      ]);
      await mouse.pointAt(_item('Add to playlist'));
      await mouse.click(_item('Running'));

      expect(running.trackIds, hasLength(12));
      expect(running.trackIds.first, airbagTrackId);
      expect(running.trackIds, contains(paranoidAndroidTrackId));
      expect(find.text('Added "OK Computer" to "Running".'), findsOneWidget);
    });

    testWidgets("the player's Add to playlist hangs the chooser from it", (
      tester,
    ) async {
      final server = _withPlaylists();
      final running = server.playlists.firstWhere((p) => p.name == 'Running');
      await pumpApp(tester, desktop, server: server);
      await _openOkComputer(tester);
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byTooltip('Open the player'),
        ),
      );
      await tester.pumpAndSettle();
      final mouse = await _Mouse.plugIn(tester);

      final button = find.byTooltip('Add to playlist');
      await mouse.click(button);
      expect(find.widgetWithText(TextField, 'Find a playlist'), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      await mouse.click(_item('Running'));

      expect(running.trackIds, [paranoidAndroidTrackId]);
      expect(
        find.text('Added "Paranoid Android" to "Running".'),
        findsOneWidget,
      );
    });
  });

  group('on a phone', () {
    testWidgets('a held row shows the menu a phone shows, and Add to '
        'playlist is the sheet under the thumb', (tester) async {
      final server = _withPlaylists();
      final running = server.playlists.firstWhere((p) => p.name == 'Running');
      await pumpApp(tester, phone, server: server);
      await _openOkComputer(tester);

      await tester.longPress(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      // Words alone, as before.
      expect(find.byType(MenuItemButton), findsNothing);
      expect(find.byType(PopupMenuItem<VoidCallback>), findsWidgets);
      expect(find.byIcon(Icons.playlist_add), findsNothing);
      expect(find.byType(Divider), findsNothing);

      await tester.tap(find.text('Add to playlist'));
      await tester.pumpAndSettle();
      expect(find.text('Add "Paranoid Android" to'), findsOneWidget);
      expect(tester.getBottomLeft(find.byType(BottomSheet)).dy, phone.height);
      await tester.tap(find.text('Running'));
      await tester.pumpAndSettle();

      expect(running.trackIds, [paranoidAndroidTrackId]);
      expect(
        find.text('Added "Paranoid Android" to "Running".'),
        findsOneWidget,
      );
    });
  });
}
