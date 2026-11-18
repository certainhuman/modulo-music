// The shell around the pages: the desktop sidebar with the library, Settings
// as a page, the player bar's volume and panels, and a phone's tabs and
// mini player.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/sidebar.dart';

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

    testWidgets('marks the album playing', (tester) async {
      await pumpApp(tester, desktop, sidebarFolded: false);
      await _play(tester);

      expect(
        _inSidebar(
          find.byWidgetPredicate(
            (widget) => widget is Icon && widget.semanticLabel == 'Playing',
          ),
        ),
        findsOneWidget,
      );
    });

    testWidgets('folds to covers, and is remembered so', (tester) async {
      final app = await pumpApp(tester, desktop, sidebarFolded: false);

      await tester.tap(find.byTooltip('Fold your library away'));
      await tester.pumpAndSettle();
      expect(_inSidebar(find.text('Your library')), findsNothing);
      expect(app.preferences.getBool('sidebar_collapsed'), isTrue);

      // Folded, the library icon still leads to the library's page.
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Your library'));
      await tester.pumpAndSettle();
      expect(currentSection(tester), Destination.library);

      await tester.tap(find.byTooltip('Show your library'));
      await tester.pumpAndSettle();
      expect(_inSidebar(find.text('Your library')), findsOneWidget);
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
