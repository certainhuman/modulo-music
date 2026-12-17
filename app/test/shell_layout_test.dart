// The shell around the pages: the desktop sidebar with the library, Settings
// as a page, the player bar's volume and panels, and a phone's tabs and
// mini player.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/queue_view.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';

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
    testWidgets('lists what is pinned, and opens it', (tester) async {
      final server = FakeServer()
        ..addPlaylist('Mix')
        ..pinEverything = true;
      await pumpApp(tester, desktop, server: server, sidebarFolded: false);

      final listed = _listed(tester);
      expect(listed.first, 'Favorite songs');
      expect(listed, containsAll(['Mix', 'OK Computer', 'Fixtures']));

      // An album opens in the library, wherever one is.
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();
      await tester.tap(_inSidebar(find.text('OK Computer')));
      await tester.pumpAndSettle();
      expect(currentSection(tester), Destination.library);
      expect(find.text('Paranoid Android'), findsOneWidget);
    });

    testWidgets('marks the album playing, as its rows are, and paused', (
      tester,
    ) async {
      await pumpApp(
        tester,
        desktop,
        server: FakeServer()..pinEverything = true,
        sidebarFolded: false,
      );
      await _play(tester);

      final mark = _inSidebar(find.byType(PlayingMark));
      expect(mark, findsOneWidget);
      expect(tester.widget<PlayingMark>(mark).playing, isTrue);

      await tester.tap(find.byTooltip('Pause'));
      await tester.pumpAndSettle();
      expect(tester.widget<PlayingMark>(mark).playing, isFalse);
    });

    testWidgets('marks what a song is played from, and not its album', (
      tester,
    ) async {
      final server = FakeServer()..favorites.add(paranoidAndroidTrackId);
      await pumpApp(tester, desktop, server: server, sidebarFolded: false);
      await tester.tap(_inSidebar(find.text('Favorite songs')));
      await tester.pumpAndSettle();
      await tester.tap(_inPage(find.text('Paranoid Android')));
      await tester.pumpAndSettle();

      final mark = _inSidebar(find.byType(PlayingMark));
      expect(mark, findsOneWidget);
      final row = find.ancestor(of: mark, matching: find.byType(InkWell)).first;
      expect(
        find.descendant(of: row, matching: find.text('Favorite songs')),
        findsOneWidget,
      );
    });

    testWidgets('folded, marks the cover of what is playing', (tester) async {
      await pumpApp(
        tester,
        desktop,
        server: FakeServer()..pinEverything = true,
        sidebarFolded: true,
      );
      await _play(tester);

      expect(_inSidebar(find.byType(PlayingMark)), findsOneWidget);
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
      await tester.tap(find.byTooltip('Collapse library'));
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

      await tester.tap(find.byTooltip('Expand library'));
      await tester.pumpAndSettle();
      expect(_inSidebar(find.text('Your library')), findsOneWidget);
      expect(app.preferences.getBool('sidebar_collapsed'), isFalse);
    });

    testWidgets('folded, lines its icons up over the covers', (tester) async {
      await pumpApp(tester, desktop, start: Destination.home);
      final middle = tester.getCenter(find.byType(Sidebar)).dx;
      double center(Finder finder) => tester.getCenter(_inSidebar(finder)).dx;

      expect(
        center(find.byIcon(Icons.library_music_outlined)),
        moreOrLessEquals(middle),
      );
      expect(center(find.byIcon(Icons.home)), moreOrLessEquals(middle));
      expect(
        center(find.byIcon(Icons.chevron_right)),
        moreOrLessEquals(middle),
      );
      expect(
        center(find.byType(CollectionArtView).first),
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
      final unfold = tile('Expand library');
      final cover = tile('Favorite songs');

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
      expect(find.byTooltip('Expand library'), findsNothing);
    });

    testWidgets('folds and unfolds in one smooth movement: its words go '
        'first, its icons stay, and the page beside it follows its edge', (
      tester,
    ) async {
      await pumpApp(tester, desktop, sidebarFolded: false, motion: true);
      // Fixed steps: with motion, the screen never quite settles.
      Future<void> wait() async {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      }

      await wait();
      final sidebar = find.byType(Sidebar);
      double width() => tester.getSize(sidebar).width;
      // How much of something in the sidebar shows, through what fades it.
      double shownOf(Finder finder) {
        if (finder.evaluate().isEmpty) return 0;
        return tester
            .widgetList<Opacity>(
              find.ancestor(of: finder.first, matching: find.byType(Opacity)),
            )
            .fold(1.0, (shown, opacity) => shown * opacity.opacity);
      }

      double shown(String text) => shownOf(_inSidebar(find.text(text)));
      final chevron = find.byTooltip('Expand library');

      // Where the icons and the first cover are across.
      List<double> icons() => [
        for (final icon in [
          find.byIcon(Icons.home_outlined),
          find.byIcon(Icons.library_music),
          find.byType(CollectionArtView),
        ])
          tester.getCenter(_inSidebar(icon).first).dx,
      ];
      final page = find.byType(CurrentPage);
      final unfolded = width();
      final way = unfolded - SidebarLayout.collapsedWidth;
      final iconsAt = icons();
      final pageBeside = tester.getSize(page).width;
      final pageEnd = tester.getRect(page).right;

      // In how many frames the words, and the chevron, are part faded.
      var wordsFading = 0;
      var chevronFading = 0;

      /// Its width in each frame on the way, until it is at rest.
      Future<List<double>> go() async {
        wordsFading = 0;
        chevronFading = 0;
        final widths = [width()];
        // The first frame only starts the clock.
        await tester.pump(const Duration(milliseconds: 16));
        for (var frame = 0; frame < 40; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final now = width();
          widths.add(now);
          // Its words are as good as gone by the time its edge reaches
          // any of them.
          if (unfolded - now > 8) {
            expect(shown('Search'), lessThan(0.2), reason: 'at $now');
          }
          if (unfolded - now > 30) {
            expect(shown('Search'), lessThan(0.02), reason: 'at $now');
            expect(shown('Favorite songs'), lessThan(0.02), reason: 'at $now');
          }
          bool fading(double shown) => shown > 0.02 && shown < 0.98;
          if (fading(shown('Search'))) wordsFading++;
          if (fading(shownOf(chevron))) chevronFading++;
          for (final (index, at) in icons().indexed) {
            expect(at, moreOrLessEquals(iconsAt[index], epsilon: 4.5));
          }
          // The page's left moves with the sidebar's edge, and what is at
          // its right stays there.
          expect(
            tester.getSize(page).width,
            moreOrLessEquals(pageBeside + unfolded - now),
          );
          expect(tester.getRect(page).right, pageEnd);
        }
        return widths;
      }

      await tester.tap(find.byTooltip('Collapse library'));
      final folding = await go();
      expect(folding.last, SidebarLayout.collapsedWidth);
      for (var frame = 1; frame < folding.length; frame++) {
        expect(folding[frame], lessThanOrEqualTo(folding[frame - 1]));
        // No more than a quarter of the way in a frame.
        expect(folding[frame - 1] - folding[frame], lessThan(way / 4));
      }
      // What goes, and what comes, fades over frames, rather than going at
      // once.
      expect(wordsFading, greaterThanOrEqualTo(6));
      expect(chevronFading, greaterThanOrEqualTo(6));
      // At rest, only the folded layout is there.
      expect(_inSidebar(find.text('Your library')), findsNothing);
      expect(_inSidebar(find.text('Search')), findsNothing);
      expect(find.byTooltip('Expand library'), findsOneWidget);
      expect(
        tester.getSize(page).width,
        pageBeside + unfolded - SidebarLayout.collapsedWidth,
      );

      await tester.tap(find.byTooltip('Expand library'));
      final unfolding = await go();
      expect(unfolding.last, unfolded);
      for (var frame = 1; frame < unfolding.length; frame++) {
        expect(unfolding[frame], greaterThanOrEqualTo(unfolding[frame - 1]));
        expect(unfolding[frame] - unfolding[frame - 1], lessThan(way / 4));
      }
      expect(wordsFading, greaterThanOrEqualTo(6));
      expect(chevronFading, greaterThanOrEqualTo(6));
      expect(shown('Search'), 1);
      expect(shown('Favorite songs'), 1);
      expect(find.byTooltip('Expand library'), findsNothing);
      expect(tester.getSize(page).width, pageBeside);
    });

    testWidgets('the covers beside it go from the rows they had to those '
        'they will have, without a jump', (tester) async {
      final server = FakeServer();
      for (var count = 0; count < 14; count++) {
        server.addPlaylist('Mix $count');
      }
      await pumpApp(
        tester,
        desktop,
        server: server,
        sidebarFolded: false,
        motion: true,
        libraryView: LibraryView.playlists,
      );
      Future<void> wait() async {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      }

      await wait();
      await tester.tap(find.byTooltip('Show as covers'));
      await wait();
      final covers = _inPage(find.byType(CoverTile));
      final page = find.byType(CurrentPage);
      // Each cover on screen: where it is on the page, and how much of it
      // shows.
      Map<String, (Rect, double)> placed() => {
        for (final element in covers.evaluate())
          (element.widget as CoverTile).title: (
            tester
                .getRect(find.byWidget(element.widget))
                .translate(-tester.getTopLeft(page).dx, 0),
            tester
                .widget<Opacity>(
                  find
                      .ancestor(
                        of: find.byWidget(element.widget),
                        matching: find.byType(Opacity),
                      )
                      .first,
                )
                .opacity,
          ),
      };
      int across() {
        final places = placed().values.map((place) => place.$1);
        final top = places.map((rect) => rect.top).reduce(math.min);
        return places.where((rect) => rect.top == top).length;
      }

      Future<void> go() async {
        var before = placed();
        await tester.pump(const Duration(milliseconds: 16));
        for (var frame = 0; frame < 40; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final now = placed();
          for (final MapEntry(key: title, value: (rect, shown))
              in now.entries) {
            final (was, wasShown) = before[title] ?? (rect, shown);
            // Never a different size from one frame to the next, beyond
            // the little a frame of the easing between them takes.
            expect((rect.width - was.width).abs(), lessThan(2), reason: title);
            // One that moves far on the page is one faded out to move.
            if ((rect.center - was.center).distance > 40) {
              expect(math.min(shown, wasShown), lessThan(0.05), reason: title);
            }
          }
          before = now;
        }
      }

      expect(across(), 5);
      await tester.tap(find.byTooltip('Collapse library'));
      await go();
      expect(across(), 6);
      await tester.tap(find.byTooltip('Expand library'));
      await go();
      expect(across(), 5);
    });

    testWidgets('let go just as a drag folds it, it folds on from where it '
        'was', (tester) async {
      await pumpApp(tester, desktop, sidebarFolded: false, motion: true);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      final sidebar = find.byType(Sidebar);
      double width() => tester.getSize(sidebar).width;
      final left = tester.getTopLeft(sidebar).dx;

      // Narrowed first, then on past halfway to covers and let go, which
      // saves the width it had before the drag.
      final gesture = await tester.startGesture(
        Offset(left + width() - 2, 400),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(Offset(left + 250 - 2, 400));
      await tester.pump(const Duration(milliseconds: 16));
      expect(width(), 250);
      await gesture.moveTo(Offset(left + 100, 400));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.up();
      var last = width();
      for (var frame = 0; frame < 40; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(width(), lessThanOrEqualTo(last));
        last = width();
      }
      expect(last, SidebarLayout.collapsedWidth);
      await gesture.removePointer();
    });

    testWidgets('with as little motion as can be, folds and unfolds at once', (
      tester,
    ) async {
      await pumpApp(tester, desktop, sidebarFolded: false);
      final sidebar = find.byType(Sidebar);
      final page = find.byType(CurrentPage);
      final pageBeside = tester.getSize(page).width;

      await tester.tap(find.byTooltip('Collapse library'));
      await tester.pump();
      expect(tester.getSize(sidebar).width, SidebarLayout.collapsedWidth);
      expect(_inSidebar(find.text('Your library')), findsNothing);
      expect(find.byTooltip('Expand library'), findsOneWidget);

      await tester.tap(find.byTooltip('Expand library'));
      await tester.pump();
      expect(tester.getSize(sidebar).width, SidebarLayout.defaultWidth);
      expect(_inSidebar(find.text('Your library')), findsOneWidget);
      expect(find.byTooltip('Expand library'), findsNothing);
      expect(tester.getSize(page).width, pageBeside);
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

    testWidgets('opens the lyrics and the queue beside the page, together, '
        'one over the other, and closes each alone', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _play(tester);
      final page = find.byType(CurrentPage);
      final pageAlone = tester.getSize(page).width;

      await tester.tap(find.byTooltip('Lyrics'));
      await tester.pumpAndSettle();
      final panels = find.byType(SidePanels);
      final lyrics = find.descendant(
        of: panels,
        matching: find.byType(LyricsView),
      );
      final queue = find.descendant(
        of: panels,
        matching: find.byType(QueueView),
      );
      expect(lyrics, findsOneWidget);
      expect(app.preferences.getStringList('right_panels'), ['lyrics']);
      final pageBeside = tester.getSize(page).width;
      expect(pageBeside, pageAlone - 340 - Space.sm);

      await tester.tap(find.byTooltip('Up next'));
      await tester.pumpAndSettle();
      expect(lyrics, findsOneWidget);
      expect(queue, findsOneWidget);
      // Up next under Lyrics, as wide, and the page as it was.
      expect(
        tester.getRect(queue).top,
        greaterThan(tester.getRect(lyrics).bottom),
      );
      expect(tester.getRect(queue).left, tester.getRect(lyrics).left);
      expect(tester.getSize(page).width, pageBeside);
      expect(app.preferences.getStringList('right_panels'), [
        'lyrics',
        'queue',
      ]);
      // Both buttons lit.
      for (final tooltip in ['Lyrics', 'Up next']) {
        expect(
          tester
              .widget<IconButton>(
                find.ancestor(
                  of: find.byTooltip(tooltip),
                  matching: find.byType(IconButton),
                ),
              )
              .isSelected,
          isTrue,
          reason: tooltip,
        );
      }

      // Each closes alone, and the other takes its room.
      await tester.tap(find.byTooltip('Close Lyrics'));
      await tester.pumpAndSettle();
      expect(lyrics, findsNothing);
      expect(queue, findsOneWidget);
      expect(tester.getRect(panels).top, Space.sm);
      expect(app.preferences.getStringList('right_panels'), ['queue']);

      await tester.tap(find.byTooltip('Close Up next'));
      await tester.pumpAndSettle();
      expect(panels, findsNothing);
      expect(tester.getSize(page).width, pageAlone);
      expect(app.preferences.getStringList('right_panels'), isEmpty);
    });

    testWidgets('stacks them in the order of their buttons, Devices and the '
        'listen party keeping their own height, whatever order they open '
        'in', (tester) async {
      await pumpApp(tester, desktop);
      await _play(tester);
      for (final tooltip in ['Devices', 'Up next', 'Lyrics']) {
        await tester.tap(
          find.descendant(
            of: find.byType(NowPlayingBar),
            matching: find.byTooltip(tooltip),
          ),
        );
        await tester.pumpAndSettle();
      }
      final lyrics = tester.getRect(find.byType(LyricsView));
      final queue = tester.getRect(find.byType(QueueView));
      final devices = tester.getRect(find.byType(DevicesList));
      expect(lyrics.top, lessThan(queue.top));
      expect(queue.top, lessThan(devices.top));
      // Devices at the foot, as tall as it wants; the other two share the
      // rest.
      final column = tester.getRect(find.byType(SidePanels));
      expect(devices.bottom, column.bottom);
      expect(tester.takeException(), isNull);
      final heights = stackHeights(
        [RightPanel.lyrics, RightPanel.queue, RightPanel.devices],
        column.height,
        share: 0.45,
      );
      final devicesCard = find
          .ancestor(
            of: find.byType(DevicesList),
            matching: find.byType(Material),
          )
          .first;
      expect(tester.getSize(devicesCard).height, heights[RightPanel.devices]);
      expect(
        heights[RightPanel.lyrics]! + heights[RightPanel.queue]!,
        column.height - heights[RightPanel.devices]! - 2 * Space.sm,
      );
    });

    testWidgets('opens again the panels left open', (tester) async {
      await pumpApp(
        tester,
        desktop,
        prepare: (app) =>
            app.preferences.setStringList('right_panels', ['queue', 'devices']),
      );
      await _play(tester);
      expect(find.byType(QueueView), findsOneWidget);
      expect(find.byType(DevicesList), findsOneWidget);
      expect(find.byType(LyricsView), findsNothing);
    });

    testWidgets('the gap between Lyrics and Up next drags, to give one more '
        'of the height they share, and is kept for next time', (tester) async {
      final app = await pumpApp(
        tester,
        desktop,
        prepare: (app) =>
            app.preferences.setStringList('right_panels', ['lyrics', 'queue']),
      );
      await _play(tester);
      final lyrics = find.ancestor(
        of: find.byType(LyricsView),
        matching: find.byType(Material),
      );
      final queue = find.ancestor(
        of: find.byType(QueueView),
        matching: find.byType(Material),
      );
      final lyricsWas = tester.getSize(lyrics.first).height;
      final queueWas = tester.getSize(queue.first).height;
      // In the gap between them.
      final gap = Offset(
        tester.getCenter(lyrics.first).dx,
        tester.getRect(lyrics.first).bottom + Space.sm / 2,
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: gap);
      addTearDown(mouse.removePointer);
      await tester.pump();
      await mouse.down(gap);
      for (var step = 0; step < 6; step++) {
        await mouse.moveBy(const Offset(0, 20));
        await tester.pump();
      }
      await mouse.up();
      await tester.pumpAndSettle();
      expect(
        tester.getSize(lyrics.first).height,
        moreOrLessEquals(lyricsWas + 120, epsilon: 1),
      );
      expect(
        tester.getSize(queue.first).height,
        moreOrLessEquals(queueWas - 120, epsilon: 1),
      );
      expect(
        app.preferences.getDouble('right_panels_lyrics_share'),
        greaterThan(0.4),
      );
    });

    testWidgets('leaves the panel out of a narrow window, and its buttons', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _play(tester);
      await tester.tap(find.byTooltip('Lyrics'));
      await tester.pumpAndSettle();
      expect(find.byType(SidePanels), findsOneWidget);

      resize(tester, const Size(1000, 800));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(SidePanels), findsNothing);
      expect(find.byTooltip('Lyrics'), findsNothing);
      // Still open where there is room for it again.
      expect(app.preferences.getStringList('right_panels'), ['lyrics']);
      resize(tester, desktop);
      await tester.pumpAndSettle();
      expect(find.byType(SidePanels), findsOneWidget);
    });

    testWidgets('opens no panel where the Now playing one was left open, '
        'and has no button for it', (tester) async {
      final app = await pumpApp(
        tester,
        desktop,
        prepare: (app) =>
            app.preferences.setString('right_panel', 'nowPlaying'),
      );
      await _play(tester);

      expect(find.byType(SidePanels), findsNothing);
      expect(find.byTooltip('Now playing view'), findsNothing);
      expect(find.byTooltip('Lyrics'), findsOneWidget);
      expect(find.byTooltip('Up next'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // And one opened is kept as the others now are.
      await tester.tap(find.byTooltip('Up next'));
      await tester.pumpAndSettle();
      expect(app.preferences.getStringList('right_panels'), ['queue']);
      expect(app.preferences.getString('right_panel'), isNull);
    });

    /// Opens [panel] at the right, as its button in the player bar does.
    void show(WidgetTester tester, RightPanel panel) =>
        ProviderScope.containerOf(tester.element(find.byType(Sidebar)))
            .read(rightPanelsProvider.notifier)
            .show(panel);

    testWidgets('the panel opens and closes in one movement, what is in it '
        'staying in its place and fading, and the page follows its edge', (
      tester,
    ) async {
      await pumpApp(tester, desktop, motion: true);
      Future<void> wait() async {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      }

      await wait();
      final page = find.byType(CurrentPage);
      final panel = find.byType(SidePanels);
      final pageAlone = tester.getSize(page).width;
      final pageStart = tester.getRect(page).left;
      final pageEnd = tester.getRect(page).right;
      // Open, the panel and the gap before it.
      const taken = 340 + Space.sm;
      // In how many frames what is in it is part faded.
      var fading = 0;

      /// Where the page ends in each frame on the way, until it is at rest.
      Future<List<double>> go() async {
        fading = 0;
        final ends = [tester.getRect(page).right];
        // The first frame only starts the clock.
        await tester.pump(const Duration(milliseconds: 16));
        for (var frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final end = tester.getRect(page).right;
          ends.add(end);
          // The page's start stays, and its end is the panel's edge.
          expect(tester.getRect(page).left, pageStart);
          if (panel.evaluate().isEmpty) continue;
          // Laid out as wide as it is open all the way, in its place at the
          // window's edge, rather than moved or laid out again.
          expect(
            tester.getRect(panel),
            rectMoreOrLessEquals(
              Rect.fromLTRB(
                desktop.width - Space.sm - 340,
                Space.sm,
                desktop.width - Space.sm,
                tester.getRect(panel).bottom,
              ),
            ),
          );
          final shown = tester
              .widgetList<Opacity>(
                find.ancestor(of: panel, matching: find.byType(Opacity)),
              )
              .fold(1.0, (shown, opacity) => shown * opacity.opacity);
          // Nothing of it shows while only a sliver of it is open.
          if ((pageEnd - end) / taken < 0.02) {
            expect(shown, lessThan(0.01));
          }
          if (shown > 0.02 && shown < 0.98) fading++;
        }
        return ends;
      }

      show(tester, RightPanel.queue);
      final opening = await go();
      var onTheWay = 0;
      for (var frame = 1; frame < opening.length; frame++) {
        expect(opening[frame], lessThanOrEqualTo(opening[frame - 1]));
        // No more than a quarter of the way in a frame.
        expect(opening[frame - 1] - opening[frame], lessThan(taken / 4));
        if (opening[frame] < opening.first && opening[frame] > opening.last) {
          onTheWay++;
        }
      }
      expect(onTheWay, greaterThanOrEqualTo(10));
      expect(fading, greaterThanOrEqualTo(6));
      expect(opening.first - opening.last, taken);
      expect(tester.getSize(page).width, pageAlone - taken);
      expect(tester.getSize(panel).width, 340);

      await tester.tap(find.byTooltip('Close Up next'));
      final closing = await go();
      onTheWay = 0;
      for (var frame = 1; frame < closing.length; frame++) {
        expect(closing[frame], greaterThanOrEqualTo(closing[frame - 1]));
        expect(closing[frame] - closing[frame - 1], lessThan(taken / 4));
        if (closing[frame] > closing.first && closing[frame] < closing.last) {
          onTheWay++;
        }
      }
      expect(onTheWay, greaterThanOrEqualTo(10));
      expect(fading, greaterThanOrEqualTo(6));
      expect(panel, findsNothing);
      expect(tester.getSize(page).width, pageAlone);
    });

    testWidgets('one opening beside another grows in its place, the other '
        'making room, and one closing shrinks away, not pressed as it goes', (
      tester,
    ) async {
      await pumpApp(tester, desktop, motion: true);
      Future<void> wait() async {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      }

      final page = find.byType(CurrentPage);
      show(tester, RightPanel.devices);
      await wait();
      final column = tester.getRect(find.byType(SidePanels));
      final pageWidth = tester.getSize(page).width;
      final devices = find.byType(DevicesList);
      final party = find.byType(PartyList);
      double shownOf(Finder finder) => tester
          .widgetList<Opacity>(
            find.ancestor(of: finder, matching: find.byType(Opacity)),
          )
          .fold(1.0, (shown, opacity) => shown * opacity.opacity);
      expect(tester.getRect(devices).top, lessThan(column.top + 60));

      show(tester, RightPanel.party);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // The party on its way in, over Devices, which is on its way down;
      // the column and the page as they were.
      expect(shownOf(party), inExclusiveRange(0, 1));
      expect(tester.getRect(devices).top, greaterThan(column.top + 60));
      expect(tester.getRect(find.byType(SidePanels)), column);
      expect(tester.getSize(page).width, pageWidth);

      await wait();
      expect(shownOf(party), 1);
      expect(
        tester.getRect(party).bottom,
        lessThan(tester.getRect(devices).top),
      );

      await tester.tap(find.byTooltip('Close Listen party'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(party, findsOneWidget);
      expect(shownOf(party), inExclusiveRange(0, 1));
      // What goes is not pressed.
      expect(
        tester
            .widgetList<IgnorePointer>(
              find.ancestor(of: party, matching: find.byType(IgnorePointer)),
            )
            .any((ignore) => ignore.ignoring),
        isTrue,
      );
      await wait();
      expect(party, findsNothing);
      expect(tester.getRect(devices).top, lessThan(column.top + 60));
    });

    testWidgets('with as little motion as can be, the panel opens and closes '
        'at once', (tester) async {
      await pumpApp(tester, desktop);
      final page = find.byType(CurrentPage);
      final pageAlone = tester.getSize(page).width;

      show(tester, RightPanel.queue);
      await tester.pump();
      expect(tester.getSize(find.byType(SidePanels)).width, 340);
      expect(tester.getSize(page).width, pageAlone - 340 - Space.sm);

      show(tester, RightPanel.devices);
      await tester.pump();
      expect(find.byTooltip('Close Up next'), findsOneWidget);
      expect(find.byType(DevicesList), findsOneWidget);

      await tester.tap(find.byTooltip('Close Up next'));
      await tester.pump();
      expect(find.byTooltip('Close Up next'), findsNothing);
      await tester.tap(find.byTooltip('Close Devices'));
      await tester.pump();
      expect(find.byType(SidePanels), findsNothing);
      expect(tester.getSize(page).width, pageAlone);
    });
  });

  group('the panels at the right share the height', () {
    const all = [RightPanel.lyrics, RightPanel.queue, RightPanel.devices];

    test('Devices as tall as it wants where there is the room', () {
      final heights = stackHeights(all, 1200, share: 0.5);
      expect(heights[RightPanel.devices], 388);
      expect(heights[RightPanel.lyrics], (1200 - 388 - 16) / 2);
      expect(heights[RightPanel.queue], (1200 - 388 - 16) / 2);
    });

    test('beside Lyrics or Up next, two fifths of it at most, and no less '
        'than its least', () {
      final short = stackHeights(all, 704, share: 0.5);
      expect(short[RightPanel.devices], (688 * 0.4).floorToDouble());
      expect(
        short[RightPanel.lyrics]! + short[RightPanel.queue]!,
        688 - (688 * 0.4).floorToDouble(),
      );
      final shorter = stackHeights(all, 600, share: 0.5);
      expect(shorter[RightPanel.devices], 272);
      expect(shorter[RightPanel.lyrics]! + shorter[RightPanel.queue]!, 312);
    });

    test('Lyrics with its share of what it shares with Up next', () {
      final heights = stackHeights(
        [RightPanel.lyrics, RightPanel.queue],
        808,
        share: 0.25,
      );
      expect(heights[RightPanel.lyrics], 200);
      expect(heights[RightPanel.queue], 600);
    });

    test('with neither, the last takes what the others leave', () {
      final heights = stackHeights(
        [RightPanel.party, RightPanel.devices],
        984,
        share: 0.5,
      );
      expect(heights[RightPanel.party], 200);
      expect(heights[RightPanel.devices], 984 - 200 - 8);
      expect(stackHeights([RightPanel.devices], 984, share: 0.5), {
        RightPanel.devices: 984,
      });
    });
  });

  group('the panels at the right are as wide as their edge is left', () {
    /// Their edge, in the gap before them.
    final edge = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics && widget.properties.label == 'Panel width',
    );
    final panels = find.byType(SidePanels);
    final page = find.byType(CurrentPage);

    double width(WidgetTester tester) => tester.getSize(panels).width;

    /// How lit their edge is.
    double lit(WidgetTester tester) => tester
        .widget<AnimatedOpacity>(
          find.descendant(of: edge, matching: find.byType(AnimatedOpacity)),
        )
        .opacity;

    /// Starts the app with Lyrics and Up next open at the right, as [wide]
    /// as left, or, with all, every panel.
    Future<TestApp> open(
      WidgetTester tester, {
      Size size = desktop,
      double? wide,
      bool all = false,
      bool sidebarFolded = true,
      WindowState? window,
    }) => pumpApp(
      tester,
      size,
      sidebarFolded: sidebarFolded,
      window: window,
      prepare: (app) async {
        await app.preferences.setStringList('right_panels', [
          for (final panel in RightPanel.values)
            if (all || panel.index < 2) panel.name,
        ]);
        if (wide != null) {
          await app.preferences.setDouble('right_panels_width', wide);
        }
      },
    );

    test('they leave the page its least, and are never narrower than '
        'their narrowest', () {
      expect(DesktopPanels.widthIn(500, room: 2000), 500);
      expect(DesktopPanels.widthIn(800, room: 2000), DesktopPanels.widest);
      expect(DesktopPanels.widthIn(500, room: 800), 800 - 400);
      expect(DesktopPanels.widthIn(500, room: 500), DesktopPanels.narrowest);
      expect(DesktopPanels.widthIn(100, room: 2000), DesktopPanels.narrowest);
    });

    testWidgets('pointed at, their edge lights and shows it resizes; dragged, '
        'it stays under the pointer, the page follows, and the width is '
        'kept once let go', (tester) async {
      final app = await open(tester);
      final pageWas = tester.getSize(page).width;
      expect(width(tester), DesktopPanels.standardWidth);
      expect(lit(tester), 0);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(640, 400));
      addTearDown(mouse.removePointer);
      var pointer = tester.getCenter(edge);
      await mouse.moveTo(pointer);
      await tester.pumpAndSettle();
      expect(
        // A mouse in a test is device 1.
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.resizeColumn,
      );
      expect(lit(tester), 1);

      // Where the pointer is from their edge, which holds there.
      final grabbed = tester.getRect(panels).left - pointer.dx;
      await mouse.down(pointer);
      for (var step = 0; step < 10; step++) {
        pointer += const Offset(-12, 0);
        await mouse.moveTo(pointer);
        await tester.pump();
        expect(tester.getRect(panels).left - pointer.dx, grabbed);
      }
      expect(width(tester), DesktopPanels.standardWidth + 120);
      expect(tester.getSize(page).width, pageWas - 120);
      // Nothing is kept until it is let go.
      expect(app.preferences.getDouble('right_panels_width'), isNull);
      for (var step = 0; step < 5; step++) {
        pointer += const Offset(12, 0);
        await mouse.moveTo(pointer);
        await tester.pump();
      }
      await mouse.up();
      await tester.pumpAndSettle();
      expect(width(tester), DesktopPanels.standardWidth + 60);
      expect(tester.getSize(page).width, pageWas - 60);
      expect(
        app.preferences.getDouble('right_panels_width'),
        DesktopPanels.standardWidth + 60,
      );

      // Pointed elsewhere, it goes out.
      await mouse.moveTo(const Offset(640, 400));
      await tester.pumpAndSettle();
      expect(lit(tester), 0);
    });

    testWidgets('they stop at their narrowest and widest, and follow the '
        'pointer again only once it is back where it grabbed', (tester) async {
      await open(tester);
      final start = tester.getCenter(edge);
      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      addTearDown(gesture.removePointer);
      Future<void> to(double dx) async {
        await gesture.moveTo(start + Offset(dx, 0));
        await tester.pump();
      }

      await to(300);
      expect(width(tester), DesktopPanels.narrowest);
      await to(80);
      expect(width(tester), DesktopPanels.narrowest);
      await to(40);
      expect(width(tester), DesktopPanels.standardWidth - 40);
      await to(-400);
      expect(width(tester), DesktopPanels.widest);
      await to(-250);
      expect(width(tester), DesktopPanels.widest);
      await to(-200);
      expect(width(tester), DesktopPanels.standardWidth + 200);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('in a narrow window they give way to the page down to their '
        'narrowest, and are as wide again in a wider one', (tester) async {
      final app = await open(
        tester,
        size: const Size(DesktopPanels.from, 800),
        sidebarFolded: false,
        wide: DesktopPanels.widest,
      );
      // The sidebar, and the gaps either side of the page and at the
      // window's edges.
      const sides = SidebarLayout.defaultWidth + 4 * Space.sm;
      expect(tester.getSize(page).width, DesktopPanels.pageLeast);
      expect(
        width(tester),
        DesktopPanels.from - sides - DesktopPanels.pageLeast,
      );
      // Their edge drags no wider.
      final gesture = await tester.startGesture(
        tester.getCenter(edge),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(-100, 0));
      await tester.pump();
      expect(tester.getSize(page).width, DesktopPanels.pageLeast);
      await gesture.cancel();
      await tester.pumpAndSettle();
      await gesture.removePointer();

      resize(tester, const Size(1600, 800));
      await tester.pumpAndSettle();
      expect(width(tester), DesktopPanels.widest);
      expect(app.preferences.getDouble('right_panels_width'), 560);

      // With the sidebar at its widest too, they are at their narrowest
      // and the page has what is left.
      resize(tester, const Size(DesktopPanels.from, 800));
      ProviderScope.containerOf(tester.element(find.byType(Sidebar)))
          .read(sidebarLayoutProvider.notifier)
          .drag(SidebarLayout.widest);
      await tester.pumpAndSettle();
      expect(width(tester), DesktopPanels.narrowest);
      expect(
        tester.getSize(page).width,
        DesktopPanels.from -
            SidebarLayout.widest -
            4 * Space.sm -
            DesktopPanels.narrowest,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('their width is kept when the app starts again', (
      tester,
    ) async {
      final app = await open(tester);
      await tester.dragFrom(
        tester.getCenter(edge),
        const Offset(-100, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      final kept = app.preferences.getDouble('right_panels_width');
      expect(kept, DesktopPanels.standardWidth + 100);

      await tester.pumpWidget(const SizedBox());
      await open(tester, wide: kept);
      expect(width(tester), DesktopPanels.standardWidth + 100);
    });

    testWidgets('double-clicked, their edge makes them as wide as at first; '
        'neither that nor a drag of it does anything to the window', (
      tester,
    ) async {
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(WindowChrome.channel, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(WindowChrome.channel, null),
      );
      final app = await open(tester, wide: 480, window: const WindowState());
      expect(width(tester), 480);

      final at = tester.getCenter(edge);
      await tester.tapAt(at, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(at, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(width(tester), DesktopPanels.standardWidth);
      expect(app.preferences.getDouble('right_panels_width'), isNull);

      await tester.dragFrom(
        tester.getCenter(edge),
        const Offset(-60, 20),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(width(tester), DesktopPanels.standardWidth + 60);
      expect(calls, isNot(contains('toggleMaximize')));
      expect(calls, isNot(contains('startDrag')));
    });

    testWidgets('focused, their edge widens them with Left and narrows them '
        'with Right, as a screen reader can, as a slider', (tester) async {
      final app = await open(tester);
      SemanticsNode node() =>
          find.semantics.byLabel('Panel width').evaluate().single;
      expect(node().value, '340');
      expect(node().increasedValue, '356');
      expect(node().decreasedValue, '324');
      expect(node().flagsCollection.isSlider, isTrue);
      expect(
        node().getSemanticsData().hasAction(SemanticsAction.focus),
        isTrue,
      );

      Focus.of(
        tester.element(
          find.descendant(of: edge, matching: find.byType(GestureDetector)),
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(width(tester), DesktopPanels.standardWidth + 32);
      expect(
        app.preferences.getDouble('right_panels_width'),
        DesktopPanels.standardWidth + 32,
      );
      // Lit while focused from the keyboard.
      expect(lit(tester), 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(width(tester), DesktopPanels.standardWidth + 16);

      // No narrower than their narrowest.
      for (var press = 0; press < 10; press++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await tester.pumpAndSettle();
      expect(width(tester), DesktopPanels.narrowest);
      expect(
        node().getSemanticsData().hasAction(SemanticsAction.decrease),
        isFalse,
      );

      node().owner!.performAction(node().id, SemanticsAction.increase);
      await tester.pumpAndSettle();
      expect(width(tester), DesktopPanels.narrowest + 16);
    });

    for (final wide in [DesktopPanels.narrowest, DesktopPanels.widest]) {
      testWidgets('nothing in any of them overflows at ${wide.round()} wide, '
          'with text at 1.3 times and the window\'s buttons over them', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await open(
          tester,
          size: const Size(1440, 900),
          wide: wide,
          all: true,
          window: const WindowState(),
        );
        await _play(tester);
        expect(width(tester), wide);
        expect(find.byType(DevicesList), findsOneWidget);
        expect(find.byType(PartyList), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('on a phone 360 wide, with text at 1.3 times, there are '
        'neither they nor their edge, whatever width was left', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(
        tester,
        size: const Size(360, 800),
        wide: DesktopPanels.widest,
        all: true,
      );
      await _play(tester);
      expect(panels, findsNothing);
      expect(edge, findsNothing);
      expect(tester.takeException(), isNull);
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
