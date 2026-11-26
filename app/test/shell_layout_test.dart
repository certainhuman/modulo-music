// The shell around the pages: the desktop sidebar with the library, Settings
// as a page, the player bar's volume and panels, and a phone's tabs and
// mini player.

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _inSidebar(Finder finder) =>
    find.descendant(of: find.byType(Sidebar), matching: finder);

Finder _inPage(Finder finder) =>
    find.descendant(of: find.byType(CurrentPage), matching: finder);

/// What the sidebar lists, top to bottom.
List<String> _listed(WidgetTester tester) {
  final rows = find.descendant(
    of: find.byType(Sidebar),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is Text &&
          widget.style?.fontSize == 15 &&
          widget.maxLines == 1,
    ),
  );
  return [for (final text in tester.widgetList<Text>(rows)) text.data!];
}

Future<void> _play(WidgetTester tester) async {
  await tester.tap(_inPage(find.text('OK Computer')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
}

void main() {
  group('the sidebar', () {
    testWidgets('lists the library, favourites first, and opens it', (
      tester,
    ) async {
      final server = FakeServer()..addPlaylist('Mix');
      await pumpApp(tester, desktop, server: server, sidebarFolded: false);

      final listed = _listed(tester);
      expect(listed.first, 'Favourite songs');
      expect(listed, containsAll(['Mix', 'OK Computer', 'Fixtures']));

      // An album opens in the library, wherever one is.
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();
      await tester.tap(_inSidebar(find.text('OK Computer')));
      await tester.pumpAndSettle();
      expect(currentSection(tester), Destination.library);
      expect(find.text('Paranoid Android'), findsOneWidget);
    });

    testWidgets('shows one kind at a time, filtered by words', (tester) async {
      final server = FakeServer()..addPlaylist('Mix');
      await pumpApp(tester, desktop, server: server, sidebarFolded: false);

      await tester.tap(_inSidebar(find.text('Albums')));
      await tester.pumpAndSettle();
      expect(_listed(tester), isNot(contains('Mix')));
      expect(_listed(tester), contains('OK Computer'));

      // The chip again shows everything.
      await tester.tap(_inSidebar(find.text('Albums')));
      await tester.pumpAndSettle();
      expect(_listed(tester), contains('Mix'));

      await tester.tap(find.byTooltip('Filter your library'));
      await tester.pumpAndSettle();
      await tester.enterText(_inSidebar(find.byType(TextField)), 'computer');
      await tester.pumpAndSettle();
      expect(_listed(tester), ['OK Computer']);
    });

    testWidgets('marks the album playing, as its rows are, and paused', (
      tester,
    ) async {
      await pumpApp(tester, desktop, sidebarFolded: false);
      await _play(tester);

      final mark = _inSidebar(find.byType(PlayingBars));
      expect(mark, findsOneWidget);
      expect(tester.widget<PlayingBars>(mark).playing, isTrue);

      await tester.tap(find.byTooltip('Pause'));
      await tester.pumpAndSettle();
      expect(tester.widget<PlayingBars>(mark).playing, isFalse);
    });

    testWidgets('marks what a song is played from, and not its album', (
      tester,
    ) async {
      final server = FakeServer()..favourites.add(paranoidAndroidTrackId);
      await pumpApp(tester, desktop, server: server, sidebarFolded: false);
      await tester.tap(_inSidebar(find.text('Favourite songs')));
      await tester.pumpAndSettle();
      await tester.tap(_inPage(find.text('Paranoid Android')));
      await tester.pumpAndSettle();

      final mark = _inSidebar(find.byType(PlayingBars));
      expect(mark, findsOneWidget);
      final row = find.ancestor(of: mark, matching: find.byType(InkWell)).first;
      expect(
        find.descendant(of: row, matching: find.text('Favourite songs')),
        findsOneWidget,
      );
    });

    testWidgets('folded, marks the cover of what is playing', (tester) async {
      await pumpApp(tester, desktop, sidebarFolded: true);
      await _play(tester);

      expect(_inSidebar(find.byType(PlayingBars)), findsOneWidget);
    });

    testWidgets('its library icon opens the library, folded or not', (
      tester,
    ) async {
      final app = await pumpApp(
        tester,
        desktop,
        sidebarFolded: false,
        start: Destination.home,
      );
      final icon = _inSidebar(find.byIcon(Icons.library_music_outlined));

      await tester.tap(icon);
      await tester.pumpAndSettle();
      expect(currentSection(tester), Destination.library);
      expect(_inSidebar(find.text('Your library')), findsOneWidget);

      // The chevron beside it folds it, and is remembered so.
      await tester.tap(find.byTooltip('Fold your library away'));
      await tester.pumpAndSettle();
      expect(_inSidebar(find.text('Your library')), findsNothing);
      expect(app.preferences.getBool('sidebar_collapsed'), isTrue);

      // Folded, the same icon does the same, and leaves it folded.
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();
      await tester.tap(icon);
      await tester.pumpAndSettle();
      expect(currentSection(tester), Destination.library);
      expect(_inSidebar(find.text('Your library')), findsNothing);

      await tester.tap(find.byTooltip('Show your library'));
      await tester.pumpAndSettle();
      expect(_inSidebar(find.text('Your library')), findsOneWidget);
      expect(app.preferences.getBool('sidebar_collapsed'), isFalse);
    });

    testWidgets('folded, lines its icons up over the covers', (tester) async {
      await pumpApp(tester, desktop, start: Destination.home);
      final middle = tester.getCenter(find.byType(Sidebar)).dx;
      double centre(Finder finder) => tester.getCenter(_inSidebar(finder)).dx;

      expect(
        centre(find.byIcon(Icons.library_music_outlined)),
        moreOrLessEquals(middle),
      );
      expect(centre(find.byIcon(Icons.home)), moreOrLessEquals(middle));
      expect(
        centre(find.byIcon(Icons.chevron_right)),
        moreOrLessEquals(middle),
      );
      expect(
        centre(find.byType(CollectionArtView).first),
        moreOrLessEquals(middle),
      );
    });

    for (final folded in [true, false]) {
      testWidgets('Home and Search answer to the edges of their panel, '
          '${folded ? 'folded' : 'unfolded'}', (tester) async {
        await pumpApp(tester, desktop, sidebarFolded: folded);
        Finder row(String label) => find
            .ancestor(of: inNavigation(label), matching: find.byType(InkWell))
            .first;
        final home = tester.getRect(row('Home'));
        final search = tester.getRect(row('Search'));
        final panel = tester.getRect(
          find.ancestor(of: row('Home'), matching: find.byType(Material)).first,
        );

        expect(home.left, panel.left);
        expect(home.right, panel.right);
        expect(search.left, panel.left);
        expect(search.right, panel.right);
        expect(search.top, home.bottom);
        expect(search.bottom, panel.bottom);
        // Unfolded, the name of the app is above Home.
        if (folded) expect(home.top, panel.top);

        // Pointed at and pressed at the very edges, clear of the corners.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(
          location: panel.bottomCenter - const Offset(0, 1),
        );
        await tester.pumpAndSettle();
        await mouse.down(panel.bottomCenter - const Offset(0, 1));
        await mouse.up();
        await tester.pumpAndSettle();
        expect(currentSection(tester), Destination.search);
        final top = home.topCenter + const Offset(0, 1);
        await mouse.moveTo(top);
        await tester.pumpAndSettle();
        await mouse.down(top);
        await mouse.up();
        await tester.pumpAndSettle();
        expect(currentSection(tester), Destination.home);
        await mouse.removePointer();
      });
    }

    testWidgets('folded, its library and unfold buttons span the column as '
        'the covers do', (tester) async {
      await pumpApp(tester, desktop, start: Destination.home);
      Rect tile(String tooltip) => tester.getRect(
        find.descendant(
          of: find.byTooltip(tooltip).first,
          matching: find.byType(InkWell),
        ),
      );
      final library = tile('Your library');
      final unfold = tile('Show your library');
      final cover = tile('Favourite songs');

      expect(library.left, cover.left);
      expect(library.right, cover.right);
      expect(library.height, cover.height);
      expect(unfold.left, cover.left);
      expect(unfold.right, cover.right);

      // Pressed at their edges, by a mouse; the right edge is the handle
      // that drags the sidebar's width.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      Future<void> press(Offset at) async {
        await mouse.moveTo(at);
        await tester.pumpAndSettle();
        await mouse.down(at);
        await mouse.up();
        await tester.pumpAndSettle();
      }

      await mouse.addPointer(location: library.centerLeft);
      await press(library.centerLeft + const Offset(2, 0));
      expect(currentSection(tester), Destination.library);
      await press(unfold.centerLeft + const Offset(2, 0));
      expect(_inSidebar(find.text('Your library')), findsOneWidget);
      await mouse.removePointer();
    });

    testWidgets('its edge stays under the pointer as it is dragged', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, sidebarFolded: false);
      final sidebar = find.byType(Sidebar);
      double edge() => tester.getTopRight(sidebar).dx;
      expect(tester.getSize(sidebar).width, SidebarLayout.defaultWidth);

      // Grabbed two pixels inside the edge, which holds there.
      var pointer = Offset(edge() - 2, 400);
      final gesture = await tester.startGesture(
        pointer,
        kind: PointerDeviceKind.mouse,
      );
      Future<void> move(double dx) async {
        pointer += Offset(dx, 0);
        await gesture.moveTo(pointer);
      }

      // A quick mouse sends several moves between frames: none is lost.
      for (var step = 0; step < 10; step++) {
        await move(6);
      }
      await tester.pump();
      expect(edge(), moreOrLessEquals(pointer.dx + 2));
      for (var step = 0; step < 12; step++) {
        await move(-5);
        await tester.pump();
        expect(edge(), moreOrLessEquals(pointer.dx + 2));
      }

      // Past the widest it stops, and picks the pointer up again only
      // when the pointer is back at the point it grabbed.
      final left = tester.getTopLeft(sidebar).dx;
      await move(300);
      await tester.pump();
      expect(edge(), moreOrLessEquals(left + SidebarLayout.widest));
      await move(-100);
      await tester.pump();
      expect(edge(), moreOrLessEquals(left + SidebarLayout.widest));
      await move(-150);
      await tester.pump();
      expect(edge(), moreOrLessEquals(pointer.dx + 2));

      await gesture.up();
      await tester.pumpAndSettle();
      expect(
        app.preferences.getDouble('sidebar_width'),
        moreOrLessEquals(tester.getSize(sidebar).width),
      );
      expect(app.preferences.getBool('sidebar_collapsed'), isFalse);
      await gesture.removePointer();
    });

    testWidgets('folds dragged in past halfway to covers, and unfolds dragged '
        'back', (tester) async {
      final app = await pumpApp(tester, desktop, sidebarFolded: false);
      final sidebar = find.byType(Sidebar);
      final left = tester.getTopLeft(sidebar).dx;
      double width() => tester.getSize(sidebar).width;
      bool folded() => _inSidebar(find.text('Your library')).evaluate().isEmpty;

      // Each drag grabs two pixels inside the edge; [to] is where it puts
      // the edge, measured from the sidebar's left.
      late TestGesture gesture;
      Future<void> grab() async {
        gesture = await tester.startGesture(
          Offset(left + width() - 2, 400),
          kind: PointerDeviceKind.mouse,
        );
      }

      Future<void> to(double wanted) async {
        await gesture.moveTo(Offset(left + wanted - 2, 400));
        await tester.pump();
      }

      Future<void> letGo() async {
        await gesture.up();
        await tester.pumpAndSettle();
        await gesture.removePointer();
      }

      // Slowly in past the narrowest, it stops there, open, as far as
      // halfway to covers.
      await grab();
      for (var wanted = 296.0; wanted > SidebarLayout.foldAt; wanted -= 4) {
        await to(wanted);
        expect(folded(), isFalse, reason: 'dragged to $wanted');
      }
      await to(SidebarLayout.foldAt + 1);
      expect(folded(), isFalse);
      expect(width(), SidebarLayout.narrowest);
      // Past halfway it folds, and stays so however the pointer wavers.
      await to(SidebarLayout.foldAt - 1);
      expect(folded(), isTrue);
      expect(width(), SidebarLayout.collapsedWidth);
      for (final wanted in [150.0, 120.0, 140.0, SidebarLayout.foldAt - 1]) {
        await to(wanted);
        expect(folded(), isTrue, reason: 'dragged to $wanted');
      }
      // Nothing is saved until it is let go.
      expect(app.preferences.getBool('sidebar_collapsed'), isNull);
      // Back out, in the same drag, it unfolds and follows again.
      await to(SidebarLayout.foldAt + 1);
      expect(folded(), isFalse);
      expect(width(), SidebarLayout.narrowest);
      await to(320);
      expect(width(), 320);
      await letGo();
      expect(app.preferences.getDouble('sidebar_width'), 320);
      expect(app.preferences.getBool('sidebar_collapsed'), isFalse);

      // Let go folded, it is remembered so, at the width it had before.
      await grab();
      await to(100);
      await letGo();
      expect(folded(), isTrue);
      expect(app.preferences.getBool('sidebar_collapsed'), isTrue);
      expect(app.preferences.getDouble('sidebar_width'), 320);

      // The folded edge drags out too.
      await grab();
      await to(SidebarLayout.foldAt - 1);
      expect(folded(), isTrue);
      await to(350);
      expect(folded(), isFalse);
      expect(width(), 350);
      await letGo();
      expect(app.preferences.getBool('sidebar_collapsed'), isFalse);
      expect(app.preferences.getDouble('sidebar_width'), 350);
    });

    testWidgets('folds itself in a narrow window', (tester) async {
      await pumpApp(tester, const Size(900, 800), sidebarFolded: false);

      expect(_inSidebar(find.text('Your library')), findsNothing);
      // There is no room to unfold it.
      expect(find.byTooltip('Show your library'), findsNothing);
    });
  });

  group('settings', () {
    testWidgets('open from the account button, over the page on screen', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      await openSettings(tester);

      expect(find.text('Even out volume'), findsOneWidget);
      expect(currentSection(tester), Destination.library);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Even out volume'), findsNothing);
    });

    testWidgets('sign out from the account button', (tester) async {
      await pumpApp(tester, desktop);
      await tester.tap(find.byTooltip('Account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    });
  });

  group('the player bar', () {
    testWidgets('sets the volume, mutes it, and remembers it', (tester) async {
      final app = await pumpApp(tester, desktop);
      final volume = find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.bySemanticsLabel('Volume'),
      );
      expect(volume, findsOneWidget);
      final slider = find.descendant(
        of: find.ancestor(of: volume, matching: find.byType(SizedBox)).first,
        matching: find.byType(Slider),
      );

      await tester.tapAt(tester.getTopLeft(slider) + const Offset(30, 10));
      await tester.pumpAndSettle();
      expect(app.engine.volume, lessThan(0.5));
      expect(app.preferences.getDouble('volume'), app.engine.volume);

      await tester.tap(find.byTooltip('Mute'));
      await tester.pumpAndSettle();
      expect(app.engine.volume, 0);
      await tester.tap(find.byTooltip('Unmute'));
      await tester.pumpAndSettle();
      expect(app.engine.volume, greaterThan(0));
    });

    testWidgets('holds play and pause whole, in the middle of the circle', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      await _play(tester);
      final bar = find.byType(NowPlayingBar);

      for (final (tooltip, icon) in [
        ('Pause', Icons.pause_rounded),
        ('Play', Icons.play_arrow_rounded),
      ]) {
        final button = find.ancestor(
          of: find.descendant(of: bar, matching: find.byTooltip(tooltip)),
          matching: find.byType(IconButton),
        );
        final glyph = find.descendant(of: button, matching: find.byIcon(icon));
        final size = tester.widget<IconButton>(button).iconSize!;
        // Squeezed smaller, the glyph spills out of its box low and right.
        expect(tester.getSize(glyph), Size.square(size), reason: tooltip);
        expect(
          tester.getCenter(glyph),
          tester.getCenter(button),
          reason: tooltip,
        );
        await tester.tap(button);
        await tester.pumpAndSettle();
      }
    });

    testWidgets('opens what is playing, the queue and the lyrics beside the '
        'page', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _play(tester);

      await tester.tap(find.byTooltip('Now playing view'));
      await tester.pumpAndSettle();
      final panel = find.byType(NowPlayingPanel);
      expect(panel, findsOneWidget);
      expect(
        find.descendant(of: panel, matching: find.text('Paranoid Android')),
        findsOneWidget,
      );
      expect(app.preferences.getString('right_panel'), 'nowPlaying');

      await tester.tap(find.byTooltip('Up next'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: panel, matching: find.byType(QueueView)),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Close the panel'));
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(app.preferences.getString('right_panel'), isNull);
    });

    testWidgets('leaves the panel out of a narrow window, and its buttons', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _play(tester);
      await tester.tap(find.byTooltip('Now playing view'));
      await tester.pumpAndSettle();
      expect(find.byType(NowPlayingPanel), findsOneWidget);

      resize(tester, const Size(1000, 800));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(NowPlayingPanel), findsNothing);
      expect(find.byTooltip('Now playing view'), findsNothing);
      // Still open where there is room for it again.
      expect(app.preferences.getString('right_panel'), 'nowPlaying');
      resize(tester, desktop);
      await tester.pumpAndSettle();
      expect(find.byType(NowPlayingPanel), findsOneWidget);
    });
  });

  group('on a phone', () {
    testWidgets('there are three tabs, and Settings is behind the account', (
      tester,
    ) async {
      await pumpApp(tester, phone, start: Destination.home);

      final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(bar.destinations, hasLength(3));
      expect(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text('Settings'),
        ),
        findsNothing,
      );

      await openSettings(tester);
      expect(find.text('Even out volume'), findsOneWidget);
    });

    testWidgets('the mini player comes when something plays, and opens the '
        'player', (tester) async {
      await pumpApp(tester, phone);
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.text('Nothing playing'), findsNothing);

      await _play(tester);
      final mini = find.byType(NowPlayingBar);
      expect(
        find.descendant(of: mini, matching: find.text('Paranoid Android')),
        findsOneWidget,
      );

      await tester.tap(mini);
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);
    });
  });
}
