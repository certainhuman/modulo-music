// Every screen telling the same story without the server: what is on the
// device can be played, what is not is grayed out and says why once, and
// nothing shows the server's raw error or claims what is not known. Walked
// through the real screens, on a desktop and on a phone.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/home/shortcuts.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/offline_banner.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/offline_restart.dart';

/// What says the server could not be reached, as a page in itself.
final _rawError = find.textContaining('Could not reach the server');

/// The words that say, once, why tracks are grayed out.
final _whyGrayed = find.text('Not downloaded. Plays when your server is back');

CoverTile _cover(WidgetTester tester, String title) => tester.widget(
  find
      .byWidgetPredicate(
        (widget) => widget is CoverTile && widget.title == title,
      )
      .first,
);

ListTile _row(WidgetTester tester, String title) => tester.widget(
  find.ancestor(of: find.text(title), matching: find.byType(ListTile)).first,
);

Future<void> _back(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Back'));
  await tester.pumpAndSettle();
}

void main() {
  for (final (name, size) in [('desktop', desktop), ('phone', phone)]) {
    group('on a $name', () {
      testWidgets('Home grays what is not on the device, and an album never '
          'opened shows what is saved of it', (tester) async {
        await restartOffline(tester, size, start: Destination.home);

        // Downloaded, as it was.
        expect(_cover(tester, 'OK Computer').dimmed, isFalse);
        expect(_cover(tester, 'OK Computer').onPlay, isNotNull);
        // In the library, but none of it here.
        expect(_cover(tester, 'Fixtures').dimmed, isTrue);
        expect(_cover(tester, 'Fixtures').onPlay, isNull);
        expect(
          find.descendant(
            of: find.byType(ShortcutGrid),
            matching: mark(Availability.notDownloaded),
          ),
          findsOneWidget,
        );

        await tester.tap(
          find.descendant(
            of: find.byType(ShortcutGrid),
            matching: find.text('Fixtures'),
          ),
        );
        await tester.pumpAndSettle();

        // Built from the saved lists: its title, who made it, its songs.
        expect(inHeader('Fixtures'), findsWidgets);
        expect(inHeader('The Placeholders'), findsWidgets);
        expect(_row(tester, 'Night Drive').enabled, isFalse);
        expect(_whyGrayed, findsOneWidget);
        expect(_rawError, findsNothing);
        // With none of it here, there is nothing to play or shuffle.
        expect(
          tester
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.shuffle).first,
              )
              .onPressed,
          isNull,
        );
        expect(
          tester.widget<ListPlayButton>(find.byType(ListPlayButton)).onPlay,
          isNull,
        );

        // After going away and coming back, the same.
        await _back(tester);
        expect(_cover(tester, 'Fixtures').dimmed, isTrue);
        expect(_rawError, findsNothing);
      });

      testWidgets('an artist page grays their albums not on the device', (
        tester,
      ) async {
        await restartOffline(tester, size);
        await tester.tap(find.text('OK Computer'));
        await tester.pumpAndSettle();
        // Their songs are on this device, so their page lists it as it is.
        await tester.tapOnText(find.textRange.ofSubstring('Radiohead').first);
        await tester.pumpAndSettle();
        expect(find.text('In your library'), findsOneWidget);
        expect(_cover(tester, 'OK Computer').dimmed, isFalse);

        // One whose albums are none of them here.
        await tester.tap(inNavigation('Home'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(ShortcutGrid),
            matching: find.text('Fixtures'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tapOnText(
          find.textRange.ofSubstring('The Placeholders').first,
        );
        await tester.pumpAndSettle();
        expect(find.text('In your library'), findsOneWidget);
        expect(_cover(tester, 'Fixtures').dimmed, isTrue);
        expect(_cover(tester, 'Fixtures').onPlay, isNull);
        expect(_rawError, findsNothing);
      });

      testWidgets('a playlist never opened has its name, and says it is not '
          'saved', (tester) async {
        final server = FakeServer()..addPlaylist('Road trip', [nightDrive]);
        await restartOffline(
          tester,
          size,
          server: server,
          libraryView: LibraryView.playlists,
        );
        await tester.tap(find.text('Road trip'));
        await tester.pumpAndSettle();

        expect(inHeader('Road trip'), findsWidgets);
        expect(find.text('Not saved for offline'), findsOneWidget);
        expect(find.text('Your downloads are in the library.'), findsOneWidget);
        expect(_rawError, findsNothing);

        await tester.tap(find.text('Open your library'));
        await tester.pumpAndSettle();
        expect(find.byType(LibraryPage), findsOneWidget);
      });

      testWidgets('Songs lists what is on the device, from the saved list', (
        tester,
      ) async {
        await restartOffline(tester, size, libraryView: LibraryView.songs);
        expect(find.text('Paranoid Android'), findsOneWidget);
        expect(find.text('Night Drive'), findsNothing);
        expect(find.text('No downloads'), findsNothing);
        expect(_rawError, findsNothing);
      });

      testWidgets('Settings does not say the server is connected', (
        tester,
      ) async {
        await restartOffline(tester, size);
        await openSettings(tester, section: 'Server');
        expect(
          find.text("Not connected. It can't be reached just now."),
          findsOneWidget,
        );
        expect(find.textContaining('Connected'), findsNothing);
      });

      testWidgets('the banner counts what waits to be sent, and shows no '
          'count while nothing does', (tester) async {
        await restartOffline(tester, size);
        final count = find.descendant(
          of: find.byType(OfflineBanner),
          matching: find.byIcon(PendingMark.icon),
        );
        expect(count, findsNothing);

        await containerOf(tester).read(outboxProvider.notifier).addAll([
          PlayReport(
            trackId: paranoidAndroid,
            playedAt: DateTime.utc(2026, 12, 10),
            listened: const Duration(minutes: 3),
          ),
          PinsChange(const [
            {'kind': 'favorites'},
          ]),
        ]);
        await tester.pumpAndSettle();

        expect(count, findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(OfflineBanner),
            matching: find.text('2'),
          ),
          findsOneWidget,
        );
        expect(
          find.byTooltip('To send when your server is back: 1 play, 1 change'),
          findsOneWidget,
        );
      });
    });
  }

  group('on a desktop', () {
    testWidgets('Administration says its cards need the server, not why '
        'they failed', (tester) async {
      await restartOffline(tester, desktop);
      await openAdministration(tester);
      expect(find.text('Shows here once your server is back.'), findsWidgets);
      expect(_rawError, findsNothing);
    });

    testWidgets('favorites with no saved copy are not said to be none', (
      tester,
    ) async {
      await restartOffline(tester, desktop, forget: {'favorites'});
      // Grayed out, as none of it is known to be here.
      await tester.tap(
        find.byTooltip(
          'Favorite songs. Not downloaded. Plays when your server is back',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Not saved for offline'), findsOneWidget);
      expect(find.text('No favorites yet'), findsNothing);
      expect(_rawError, findsNothing);
    });

    testWidgets('a pin whose list was never saved stays, grayed out, and '
        'does not open', (tester) async {
      final server = FakeServer()..addPlaylist('Dinner', [nightDrive]);
      final collection = server.addCollection(
        'Weekend',
        albums: [fixturesAlbumId],
      );
      server.pinsOf('admin').addAll([
        {'kind': 'collection', 'id': collection.id},
        {'kind': 'playlist', 'id': server.playlists.single.id},
        {'kind': 'album', 'id': okComputerAlbumId},
      ]);
      await restartOffline(
        tester,
        desktop,
        server: server,
        sidebarFolded: false,
        // The list of collections, as if never seen.
        forget: {'collections'},
      );
      Finder inSidebar(String text) =>
          find.descendant(of: find.byType(Sidebar), matching: find.text(text));

      expect(inSidebar('Weekend'), findsOneWidget);
      expect(inSidebar('OK Computer'), findsOneWidget);
      expect(inSidebar('Dinner'), findsOneWidget);
      final grayed = find.descendant(
        of: find.byType(Sidebar),
        matching: mark(Availability.notDownloaded),
      );
      // The collection, unknown, and the playlist, none of it here.
      expect(grayed, findsNWidgets(2));

      final before = currentSection(tester);
      await tester.tap(inSidebar('Weekend'));
      await tester.pumpAndSettle();
      expect(currentSection(tester), before);
      expect(_rawError, findsNothing);
    });
  });

  group('in a web browser', () {
    testWidgets('shows what it saved, grayed, and says music needs the '
        'server', (tester) async {
      final first = await pumpApp(tester, desktop, browser: true);
      expect(find.text('Fixtures'), findsOneWidget);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await closeApp(tester);
      first.server.unreachable = true;

      await pumpApp(
        tester,
        desktop,
        server: first.server,
        browser: true,
        prepare: (app) async =>
            app.offline.documents.addAll(first.offline.documents),
      );

      expect(find.text('Offline. Music needs the server.'), findsOneWidget);
      expect(find.text('No downloads'), findsNothing);
      expect(_cover(tester, 'Fixtures').dimmed, isTrue);
      expect(_cover(tester, 'OK Computer').dimmed, isTrue);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is CoverTile &&
              widget.badge?.label == 'Plays when your server is back',
        ),
        findsNWidgets(2),
      );

      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      expect(find.text('Plays when your server is back'), findsOneWidget);
      expect(_rawError, findsNothing);

      // One never opened: there is nothing saved of its songs here.
      await _back(tester);
      await tester.tap(find.text('Fixtures'));
      await tester.pumpAndSettle();
      expect(inHeader('Fixtures'), findsWidgets);
      expect(find.text('Not saved for offline'), findsOneWidget);
      expect(
        find.text('It shows here once your server is back.'),
        findsOneWidget,
      );
      expect(_rawError, findsNothing);
    });

    for (final (name, size) in [('desktop', desktop), ('phone', phone)]) {
      testWidgets('on a $name, a collection whose contents were never saved '
          'says so, rather than loading for ever', (tester) async {
        final server = FakeServer()
          ..addCollection('Mornings', albums: [okComputerAlbumId]);
        final evenings = server.addCollection(
          'Evenings',
          albums: [fixturesAlbumId],
        );
        final first = await pumpApp(
          tester,
          desktop,
          server: server,
          browser: true,
          libraryView: LibraryView.collections,
        );
        expect(find.text('Evenings'), findsOneWidget);
        await closeApp(tester);
        server.unreachable = true;

        await pumpApp(
          tester,
          size,
          server: server,
          browser: true,
          libraryView: LibraryView.collections,
          prepare: (app) async => app.offline.documents.addAll({
            for (final MapEntry(:key, :value)
                in first.offline.documents.entries)
              if (key != 'collection-${evenings.id}') key: value,
          }),
        );

        expect(find.text('Evenings'), findsOneWidget);
        expect(_cover(tester, 'Not saved for offline').dimmed, isTrue);
        expect(_cover(tester, 'Not saved for offline').onTap, isNull);
        // What it holds that was saved, grayed: nothing plays here.
        expect(_cover(tester, 'OK Computer').dimmed, isTrue);
        expect(_rawError, findsNothing);
      });
    }
  });
}
