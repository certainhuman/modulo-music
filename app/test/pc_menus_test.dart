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
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/account_picture.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/menus.dart';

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

/// The label of the menu row that has the keyboard's focus, if one has.
String? _focused(WidgetTester tester) {
  final context = FocusManager.instance.primaryFocus?.context;
  final row = context?.findAncestorWidgetOfExactType<MenuItemButton>();
  return switch (row?.child) {
    Text(:final data) => data,
    _ => null,
  };
}

/// The labels of the menu rows that are lit, pointed at or focused.
List<String?> _lit(WidgetTester tester) => [
  for (final row in tester.widgetList<MenuItemButton>(
    find.byType(MenuItemButton),
  ))
    if (row.statesController?.value case final states?
        when states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.focused))
      switch (row.child) {
        Text(:final data) => data,
        _ => null,
      },
];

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
      expect(
        tester.getSize(_item('Add to queue')).height,
        DesktopMenu.rowHeight,
      );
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

    testWidgets('no row stays lit once the pointer leaves the menu', (
      tester,
    ) async {
      await pumpApp(tester, desktop, server: _withPlaylists());
      await _openOkComputer(tester);
      final mouse = await _Mouse.plugIn(tester);

      await mouse.click(_more('Paranoid Android'));
      await mouse.pointAt(_item('Add to queue'));
      expect(_focused(tester), 'Add to queue');
      expect(_lit(tester), ['Add to queue']);
      await mouse.pointAt(_item('Start radio'));
      expect(_lit(tester), ['Start radio']);

      // Off the menu, onto the page.
      await mouse.moveTo(tester.getCenter(find.text('OK Computer').first));
      expect(_item('Add to queue'), findsOneWidget);
      expect(_lit(tester), isEmpty);
      expect(_focused(tester), isNull);

      // The keyboard still moves about it, from the top.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(_focused(tester), 'Play next');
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

  group('beyond tracks and albums, on a desktop', () {
    testWidgets("a menu's first and last rows are lit to its edges", (
      tester,
    ) async {
      await pumpApp(tester, desktop, server: _withPlaylists());
      await _openOkComputer(tester);
      final mouse = await _Mouse.plugIn(tester);
      await mouse.pointAt(find.text('Airbag'));
      await mouse.click(_more('Airbag'));
      await tester.pumpAndSettle();

      // What the rows are in: the menu, rounded and cut to its corners.
      Rect menuAround(Finder row) => tester.getRect(
        find
            .ancestor(
              of: row,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Material &&
                    widget.shape is RoundedRectangleBorder &&
                    widget.clipBehavior == Clip.antiAlias,
              ),
            )
            .first,
      );
      final menu = menuAround(_item('Play next'));
      final first = tester.getRect(_item('Play next'));
      final last = tester.getRect(_item('Find better audio'));
      expect(first.top, menu.top);
      expect(last.bottom, menu.bottom);
      expect(first.height, DesktopMenu.rowHeight + DesktopMenu.edge);
      expect(last.height, DesktopMenu.rowHeight + DesktopMenu.edge);
      // Their words are as far from the edges as before.
      expect(
        tester
            .getCenter(
              find.descendant(
                of: _item('Play next'),
                matching: find.text('Play next'),
              ),
            )
            .dy,
        moreOrLessEquals(
          first.top + DesktopMenu.edge + DesktopMenu.rowHeight / 2,
        ),
      );

      // As are a share link's lengths, beside it.
      await mouse.pointAt(_item('Share link'));
      await tester.pumpAndSettle();
      final lengths = menuAround(_item('1 day'));
      expect(tester.getRect(_item('1 day')).top, lengths.top);
    });

    for (final inSidebar in [true, false]) {
      testWidgets(
        'the ${inSidebar ? "sidebar" : "corner"} picture stays in the menu and closes it',
        (tester) async {
          await pumpApp(
            tester,
            desktop,
            window: inSidebar ? const WindowState() : null,
          );
          final picture = find.byType(AccountPicture);
          final center = tester.getCenter(picture);
          final closedWidth = tester.getRect(picture).width;
          await tester.tapAt(center);
          await tester.pump();
          // Reduced motion shows the larger picture immediately.
          expect(tester.getRect(picture).width, greaterThan(closedWidth));
          await tester.pumpAndSettle();
          expect(picture, findsOneWidget);
          expect(tester.getRect(picture).contains(center), isTrue);
          expect(find.byTooltip('Close account menu'), findsOneWidget);
          await tester.tapAt(center);
          await tester.pumpAndSettle();
          expect(_item('Settings'), findsNothing);
          expect(tester.getCenter(picture), center);
        },
      );
    }

    testWidgets('the menu opens around the picture and folds back into it', (
      tester,
    ) async {
      await pumpApp(tester, desktop, motion: true);
      final picture = find.byType(AccountPicture);
      final center = tester.getCenter(picture);
      final closedWidth = tester.getRect(picture).width;
      final last = _item('Sign out').hitTestable();
      await tester.tapAt(center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      final openingWidth = tester.getRect(picture).width;
      expect(openingWidth, greaterThan(closedWidth));
      final name = tester.getTopLeft(find.text('admin'));
      expect(picture.hitTestable(), findsOneWidget);
      expect(last, findsNothing);
      await tester.pumpAndSettle();
      expect(last, findsOneWidget);
      final openWidth = tester.getRect(picture).width;
      expect(openWidth, greaterThan(openingWidth));
      expect(tester.getTopLeft(find.text('admin')), name);

      await tester.tapAt(center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(
        tester.getRect(picture).width,
        inExclusiveRange(closedWidth, openWidth),
      );
      expect(_item('Sign out'), findsOneWidget);
      expect(last, findsNothing);
      await tester.pumpAndSettle();
      expect(_item('Sign out'), findsNothing);
      expect(tester.getCenter(picture), center);
      expect(tester.getRect(picture).width, closedWidth);
    });

    testWidgets("the account button's menu is a desktop menu like the rest", (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      final mouse = await _Mouse.plugIn(tester);

      // Its ink is round, as the button is.
      final account = find.byTooltip('Account').first;
      expect(
        tester
            .widget<InkWell>(
              find.descendant(of: account, matching: find.byType(InkWell)),
            )
            .customBorder,
        isA<CircleBorder>(),
      );
      // With reduced motion all the rows are ready on the first frame.
      await mouse.pointAt(account);
      await tester.tap(account);
      await tester.pump();
      expect(_item('Sign out').hitTestable(), findsOneWidget);
      expect(_item('Settings'), findsOneWidget);
      expect(
        find.ancestor(
          of: _item('Settings'),
          matching: find.byWidgetPredicate(
            (widget) => widget is FadeTransition && widget.opacity.value < 1,
          ),
        ),
        findsNothing,
      );
      await tester.pumpAndSettle();
      // The role sits directly under the name.
      expect(find.text('admin'), findsOneWidget);
      expect(find.text('Administrator'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Administrator')).dx,
        tester.getTopLeft(find.text('admin')).dx,
      );
      expect(
        tester.getTopLeft(find.text('Administrator')).dy,
        greaterThan(tester.getTopLeft(find.text('admin')).dy),
      );
      expect(
        tester.getSize(_item('Settings')).width,
        greaterThanOrEqualTo(DesktopMenu.width - 2 * Space.xs),
      );
      // The devices and the party are by the player.
      expect(_item('Devices'), findsNothing);
      expect(_item('Listen party'), findsNothing);
      _expectInOrder(tester, [
        'Upgrades',
        'Shared links',
        'Administration',
        'Settings',
        'Sign out',
      ]);
      expect(tester.getSize(_item('Settings')).height, DesktopMenu.rowHeight);
      final signOut = _item('Sign out');
      expect(tester.getSize(signOut), tester.getSize(_item('Settings')));
      await mouse.pointAt(signOut);
      final shape =
          tester.widget<MenuItemButton>(signOut).style!.shape!.resolve({
            WidgetState.hovered,
          }) as RoundedRectangleBorder;
      expect(shape.borderRadius, BorderRadius.circular(Radii.panel - Space.xs));
      expect(
        tester.getCenter(find.text('Sign out')).dy,
        moreOrLessEquals(tester.getCenter(signOut).dy),
      );
      expect(
        find.descendant(
          of: _item('Settings'),
          matching: find.byIcon(Icons.settings_outlined),
        ),
        findsOneWidget,
      );
      expect(find.byType(PopupMenuItem<VoidCallback>), findsNothing);

      // Left for the page, it lights nothing.
      await mouse.pointAt(_item('Upgrades'));
      await mouse.moveTo(const Offset(400, 400));
      expect(_lit(tester), isEmpty);

      await mouse.click(_item('Settings'));
      expect(_item('Sign out'), findsNothing);
      expect(find.text('Even out volume'), findsOneWidget);
    });

    testWidgets("a playlist's row has its menu: by its …, or a right click", (
      tester,
    ) async {
      final server = FakeServer();
      final running = server.addPlaylist('Running');
      server.addPlaylist('Dinner', [paranoidAndroidTrackId]);
      await pumpApp(
        tester,
        desktop,
        server: server,
        libraryView: LibraryView.playlists,
      );
      final mouse = await _Mouse.plugIn(tester);

      await mouse.rightClick(tester.getCenter(find.text('Dinner')));
      _expectInOrder(tester, [
        'Play',
        'Shuffle',
        'Play next',
        'Add to queue',
        'Start radio',
        'Share link',
        'Download',
        'Rename',
        'Share…',
        'Delete',
      ]);
      await mouse.click(_item('Add to queue'));
      expect(_queued(tester), ['Paranoid Android']);

      await mouse.click(
        find.descendant(
          of: _row('Running'),
          matching: find.byTooltip('Playlist options'),
        ),
      );
      await mouse.click(_item('Rename'));
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Jog');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await tester.pumpAndSettle();
      expect(running.name, 'Jog');

      // The favorites too, with what can be done with them.
      await mouse.rightClick(tester.getCenter(find.text('Favorite songs')));
      _expectInOrder(tester, ['Play', 'Shuffle', 'Play next', 'Add to queue']);
      expect(_item('Rename'), findsNothing);
    });

    testWidgets('an artist has a menu by its …, or a right click, with the '
        'name still under the middle of the photo', (tester) async {
      final server = FakeServer()..playCounts[paranoidAndroidTrackId] = 3;
      await pumpApp(
        tester,
        desktop,
        server: server,
        libraryView: LibraryView.artists,
      );
      final mouse = await _Mouse.plugIn(tester);
      final photo = find
          .ancestor(
            of: find.text('Radiohead'),
            matching: find.byType(CoverTile),
          )
          .first;
      final more = find.descendant(
        of: photo,
        matching: find.byTooltip('Artist options'),
      );
      expect(more, findsOneWidget);
      final name = find.descendant(of: photo, matching: find.text('Radiohead'));
      expect(
        tester.getCenter(name).dx,
        moreOrLessEquals(
          tester
              .getCenter(
                find.descendant(of: photo, matching: find.byType(ArtImage)),
              )
              .dx,
          epsilon: 1,
        ),
      );
      await mouse.click(more);
      expect(_item('Play their popular songs'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      await mouse.rightClick(tester.getCenter(photo));
      _expectInOrder(tester, [
        'Play their popular songs',
        'Play next',
        'Add to queue',
        'Start radio',
        'Follow',
      ]);
      await mouse.click(_item('Play their popular songs'));
      expect(_queued(tester), ['Paranoid Android']);

      await mouse.rightClick(tester.getCenter(photo));
      await mouse.click(_item('Follow'));
      expect(server.followingOf('admin'), contains(radioheadArtistId));
      await mouse.rightClick(tester.getCenter(photo));
      expect(_item('Unfollow'), findsOneWidget);
    });

    testWidgets("Home's covers below the albums added have menus too", (
      tester,
    ) async {
      final server = FakeServer()
        ..recommendations = {
          'sections': [
            {
              'kind': 'new_releases',
              'title': 'New from artists you follow',
              'albums': [
                {
                  'catalog_id': null,
                  'musicbrainz_id': pabloHoneyMusicbrainzId,
                  'title': 'Pablo Honey',
                  'artist': 'Radiohead',
                  'year': '1993',
                  'playable': false,
                },
              ],
            },
            {
              'kind': 'artists_to_try',
              'title': 'Artists you might like',
              'albums': <Object>[],
              'artists': [
                {
                  'musicbrainz_id': radioheadMusicbrainzId,
                  'name': 'Radiohead',
                  'catalog_id': null,
                },
              ],
            },
          ],
        };
      await pumpApp(tester, desktop, server: server, start: Destination.home);
      final mouse = await _Mouse.plugIn(tester);
      Finder cover(String title) => find.byWidgetPredicate(
        (widget) => widget is CoverTile && widget.title == title,
      );

      expect(
        find.descendant(
          of: cover('Pablo Honey'),
          matching: find.byTooltip('Album options'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: cover('Radiohead'),
          matching: find.byTooltip('Artist options'),
        ),
        findsOneWidget,
      );

      // One not in the catalog: played where the server streams, and added.
      await mouse.rightClick(tester.getCenter(cover('Pablo Honey')));
      _expectInOrder(tester, [
        'Play',
        'Play next',
        'Add to queue',
        'Add to '
            'library',
      ]);
      expect(menuEntryEnabled(tester, 'Play'), isFalse);
      await mouse.click(_item('Add to library'));
      expect(server.imports, [pabloHoneyMusicbrainzId]);
    });

    testWidgets("an artist's page has menus on its releases", (tester) async {
      final server = FakeServer();
      await pumpApp(
        tester,
        desktop,
        server: server,
        libraryView: LibraryView.artists,
      );
      await tester.tap(find.text('Radiohead'));
      await tester.pumpAndSettle();
      final mouse = await _Mouse.plugIn(tester);
      final release = find
          .ancestor(
            of: find.text('Pablo Honey'),
            matching: find.byType(CoverTile),
          )
          .first;
      await tester.ensureVisible(release);
      await tester.pumpAndSettle();

      await mouse.rightClick(tester.getCenter(release));
      expect(_item('Add to library'), findsOneWidget);
      await mouse.click(_item('Add to library'));
      expect(server.imports, [pabloHoneyMusicbrainzId]);
    });

    testWidgets("a share link's lengths keep no room for icons they lack", (
      tester,
    ) async {
      final server = _withPlaylists();
      await pumpApp(tester, desktop, server: server);
      await _openOkComputer(tester);
      final mouse = await _Mouse.plugIn(tester);

      await mouse.click(_more('Paranoid Android'));
      await mouse.pointAt(_item('Share link'));
      expect(_item('7 days'), findsOneWidget);
      expect(
        tester.widget<MenuItemButton>(_item('7 days')).leadingIcon,
        isNull,
      );
      // The menu's own rows keep theirs.
      expect(
        tester.widget<MenuItemButton>(_item('Play next')).leadingIcon,
        isNotNull,
      );
      await mouse.click(_item('7 days'));
      expect(server.shareLinks, hasLength(1));
    });

    testWidgets('Home is always its own page when chosen', (tester) async {
      await pumpApp(tester, desktop, start: Destination.home);
      await tester.tap(
        find
            .ancestor(
              of: find.text('OK Computer'),
              matching: find.byType(CoverTile),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back'), findsOneWidget);

      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back'), findsNothing);
      expect(find.text('Recently added'), findsOneWidget);
    });

    testWidgets("the sidebar's + opens a desktop menu like the rest, and "
        'makes a playlist', (tester) async {
      final server = FakeServer();
      await pumpApp(tester, desktop, server: server, sidebarFolded: false);
      final mouse = await _Mouse.plugIn(tester);

      await mouse.click(find.byTooltip('Add to your library'));
      _expectInOrder(tester, [
        'New playlist',
        'New collection',
        'Add from a link',
      ]);
      expect(
        tester.getSize(_item('New collection')).height,
        DesktopMenu.rowHeight,
      );
      expect(
        find.descendant(
          of: _item('New playlist'),
          matching: find.byIcon(Icons.playlist_add),
        ),
        findsOneWidget,
      );
      expect(find.byType(PopupMenuItem<VoidCallback>), findsNothing);

      // Left for the page, it lights nothing.
      await mouse.pointAt(_item('New collection'));
      await mouse.moveTo(const Offset(700, 500));
      expect(_lit(tester), isEmpty);

      await mouse.click(_item('New playlist'));
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Slow');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();
      expect(server.playlists.single.name, 'Slow');
    });

    testWidgets("the sidebar's rows open their menus: a right click, or the "
        'menu key', (tester) async {
      final server = FakeServer()
        ..addPlaylist('Dinner', [paranoidAndroidTrackId])
        ..pinEverything = true;
      server.followingOf('admin').add(radioheadArtistId);
      await pumpApp(tester, desktop, server: server, sidebarFolded: false);
      final mouse = await _Mouse.plugIn(tester);
      Finder inSidebar(String name) => find
          .descendant(of: find.byType(Sidebar), matching: find.text(name))
          .first;

      await mouse.rightClick(tester.getCenter(inSidebar('Dinner')));
      expect(_item('Rename'), findsOneWidget);
      await mouse.click(_item('Add to queue'));
      expect(_queued(tester), ['Paranoid Android']);

      // An album, from the keyboard.
      Focus.of(tester.element(inSidebar('OK Computer'))).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await tester.pumpAndSettle();
      expect(_item('Remove from library'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_item('Remove from library'), findsNothing);

      // An artist followed.
      await mouse.rightClick(tester.getCenter(inSidebar('Radiohead')));
      expect(_item('Unfollow'), findsOneWidget);
    });
  });

  group('on a phone', () {
    /// The sheet a phone's menu comes up in.
    Finder inSheet(Finder what) =>
        find.descendant(of: find.byType(BottomSheet), matching: what);

    /// A row of the sheet, by its label.
    Finder sheetRow(String label) => find
        .ancestor(of: inSheet(find.text(label)), matching: find.byType(InkWell))
        .first;

    testWidgets('a held row brings its menu up from the foot of the screen, '
        'saying what it is of', (tester) async {
      final server = _withPlaylists();
      final running = server.playlists.firstWhere((p) => p.name == 'Running');
      await pumpApp(tester, phone, server: server);
      await _openOkComputer(tester);

      await tester.longPress(find.text('Paranoid Android'));
      await tester.pumpAndSettle();

      // Under the thumb: over the tabs, down to the foot of the screen.
      final sheet = find.byType(BottomSheet);
      expect(sheet, findsOneWidget);
      expect(tester.getBottomLeft(sheet).dy, phone.height);
      // What it is of, over the rows.
      expect(inSheet(find.text('Paranoid Android')), findsOneWidget);
      expect(
        tester.getTopLeft(inSheet(find.text('Paranoid Android'))).dy,
        lessThan(tester.getTopLeft(sheetRow('Play next')).dy),
      );
      // Rows a finger can hit, with icons, in the order a desktop has.
      expect(tester.getSize(sheetRow('Play next')).height, 48);
      expect(inSheet(find.byIcon(Icons.playlist_add)), findsOneWidget);
      for (final (above, below) in [
        ('Play next', 'Add to queue'),
        ('Start radio', 'Add to playlist'),
        ('Add to playlist', 'Go to artist'),
      ]) {
        expect(
          tester.getTopLeft(sheetRow(above)).dy,
          lessThan(tester.getTopLeft(sheetRow(below)).dy),
        );
      }
      expect(find.byType(MenuItemButton), findsNothing);
      expect(find.byType(PopupMenuItem<VoidCallback>), findsNothing);

      // Add to playlist goes on to the playlists.
      await tester.tap(sheetRow('Add to playlist'));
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

    testWidgets('a row of the sheet does what it says, and the sheet goes', (
      tester,
    ) async {
      await pumpApp(tester, phone, server: _withPlaylists());
      await _openOkComputer(tester);

      await tester.longPress(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(sheetRow('Add to queue'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      expect(_queued(tester), ['Paranoid Android']);
    });

    testWidgets("a playlist's and an artist's menus are sheets too", (
      tester,
    ) async {
      await pumpApp(
        tester,
        phone,
        server: _withPlaylists(),
        libraryView: LibraryView.playlists,
      );

      await tester.longPress(find.text('Dinner'));
      await tester.pumpAndSettle();
      expect(inSheet(find.text('Dinner')), findsOneWidget);
      expect(inSheet(find.text('1 track')), findsOneWidget);
      expect(sheetRow('Rename'), findsOneWidget);
      await tester.tapAt(const Offset(200, 20));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);

      await tapChip(tester, 'Artists');
      await tester.pumpAndSettle();
      await tester.longPress(
        find
            .ancestor(
              of: find.text('Radiohead'),
              matching: find.byType(CoverTile),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(inSheet(find.text('Radiohead')), findsOneWidget);
      expect(sheetRow('Play their popular songs'), findsOneWidget);
    });

    testWidgets('Share link asks how long in a sheet of its own', (
      tester,
    ) async {
      final server = _withPlaylists();
      await pumpApp(tester, phone, server: server);
      await _openOkComputer(tester);

      await tester.longPress(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(sheetRow('Share link'));
      await tester.pumpAndSettle();

      expect(inSheet(find.text('How long it lasts')), findsOneWidget);
      expect(server.shareLinks, isEmpty);
      await tester.tap(sheetRow('1 day'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(server.shareLinks, hasLength(1));
    });

    testWidgets("the account button's menu is a sheet, with whose it is", (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await tester.tap(find.byTooltip('Account').first);
      await tester.pumpAndSettle();

      expect(inSheet(find.text('admin')), findsOneWidget);
      expect(inSheet(find.text('Administrator')), findsOneWidget);
      expect(find.byType(AccountPicture), findsOneWidget);
      expect(inSheet(find.byType(AccountPicture)), findsOneWidget);
      expect(inSheet(find.byIcon(Icons.settings_outlined)), findsOneWidget);
      expect(find.byType(PopupMenuItem<VoidCallback>), findsNothing);
      await tester.tap(sheetRow('Settings'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Playback'), findsWidgets);
    });
  });
}
