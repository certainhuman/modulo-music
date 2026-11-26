// Finding something to play: Home's shortcuts, Search's "All" with its top
// result and its recent searches, and the library's Saved chip and album
// column.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/home/shortcuts.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/shelf.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _inShortcuts(Finder finder) =>
    find.descendant(of: find.byType(ShortcutGrid), matching: finder);

Future<void> _search(WidgetTester tester, String words) async {
  await tester.enterText(find.byType(TextField), words);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

void main() {
  group('Home', () {
    testWidgets('starts with shortcuts: favorites, then albums', (
      tester,
    ) async {
      final server = FakeServer()..favorites.add(karmaPoliceTrackId);
      await pumpApp(tester, desktop, server: server, start: Destination.home);

      final titles = [
        for (final text in tester.widgetList<Text>(
          _inShortcuts(find.byType(Text)),
        ))
          text.data,
      ];
      expect(titles.first, 'Favorite songs');
      expect(titles, containsAll(['OK Computer', 'Fixtures']));
      expect(titles.length, lessThanOrEqualTo(8));

      await tester.tap(_inShortcuts(find.text('Favorite songs')));
      await tester.pumpAndSettle();
      expect(find.text('Karma Police'), findsOneWidget);
    });

    testWidgets('a shortcut plays its album from the button that comes up', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, start: Destination.home);
      final shortcut = _inShortcuts(find.text('OK Computer'));

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(shortcut));
      await tester.pumpAndSettle();
      await tester.tap(_inShortcuts(find.byTooltip('Play OK Computer')));
      await tester.pumpAndSettle();

      expect(app.engine.queue, isNotEmpty);
      expect(find.byTooltip('Back'), findsNothing);
    });
  });

  group('Search', () {
    testWidgets('finds everything at once, the likeliest first', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      await _search(tester, 'radiohead');

      expect(app.server.searches, [
        'albums: radiohead',
        'tracks: radiohead',
        'artists: radiohead',
      ]);
      // An artist of just that name is the top result.
      expect(find.text('Top result'), findsOneWidget);
      expect(find.text('Artist'), findsWidgets);
      expect(find.text('Songs'), findsWidgets);
      expect(find.text('Albums'), findsWidgets);

      // Each kind shows whole from its chip, without asking again.
      await tester.tap(chip('Albums'));
      await tester.pumpAndSettle();
      expect(find.text('Top result'), findsNothing);
      expect(app.server.searches, hasLength(3));
    });

    testWidgets('an album found plays from the button over its cover', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      await _search(tester, 'radiohead');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      /// Points at the album titled [title] on the albums shelf, and gives
      /// the button that comes up over it, if one does.
      Future<Finder> pointAt(String title) async {
        final cover = find.descendant(
          of: find.byWidgetPredicate(
            (widget) => widget is Shelf && widget.title == 'Albums',
          ),
          matching: find.ancestor(
            of: find.text(title),
            matching: find.byType(CoverTile),
          ),
        );
        await scrollTo(tester, cover);
        await mouse.moveTo(tester.getCenter(cover));
        await tester.pumpAndSettle();
        return find.descendant(
          of: cover,
          matching: find.byTooltip('Play $title'),
        );
      }

      await tester.tap(await pointAt('OK Computer'));
      await tester.pumpAndSettle();

      expect(app.engine.queue, isNotEmpty);
      // As the catalog has it, from the first that has audio, still here.
      final playback = ProviderScope.containerOf(
        tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
      ).read(playbackProvider);
      expect(playback.current?.track.id, paranoidAndroidTrackId);
      expect(find.text('Top result'), findsOneWidget);
      // One not in the catalog only streams, which this server cannot do.
      expect(await pointAt('Pablo Honey'), findsNothing);
    });

    testWidgets('remembers what was searched for, to search for again', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      await _search(tester, 'radiohead');
      await _search(tester, 'karma police');

      // Cleared, the search shows them.
      await tester.tap(find.byTooltip('Clear'));
      await tester.pumpAndSettle();
      expect(find.text('Recent searches'), findsOneWidget);

      expect(app.offline.documents['recent-searches']?['words'], [
        'karma police',
        'radiohead',
      ]);
    });

    testWidgets('recent searches are offered, forgotten and cleared', (
      tester,
    ) async {
      await pumpApp(
        tester,
        desktop,
        prepare: (app) async => app.offline.documents['recent-searches'] = {
          'words': ['radiohead', 'karma police'],
        },
      );
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();

      expect(find.text('Recent searches'), findsOneWidget);
      await tester.tap(find.byTooltip('Forget "karma police"'));
      await tester.pumpAndSettle();
      expect(find.text('karma police'), findsNothing);

      await tester.tap(find.text('radiohead'));
      await tester.pumpAndSettle();
      expect(find.text('Top result'), findsOneWidget);
    });

    testWidgets('recent searches go with whoever signs out', (tester) async {
      final app = await pumpApp(
        tester,
        desktop,
        prepare: (app) async => app.offline.documents['recent-searches'] = {
          'words': ['radiohead'],
        },
      );
      await tester.tap(find.byTooltip('Account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      expect(app.offline.documents['recent-searches'], isNull);
    });
  });

  group('the library', () {
    testWidgets('shows only what is downloaded from its chip', (tester) async {
      await pumpApp(tester, desktop);

      expect(
        find.byTooltip('Only what is downloaded to this device'),
        findsOne,
      );
      await tester.tap(find.widgetWithText(FilterChip, 'Downloaded'));
      await tester.pumpAndSettle();
      expect(find.text('Nothing is downloaded to this device'), findsOneWidget);
    });

    testWidgets('lists songs with their albums in a column, on a wide '
        'screen', (tester) async {
      await pumpApp(tester, desktop);
      await tester.tap(chip('Songs'));
      await tester.pumpAndSettle();

      expect(find.text('Album'), findsOneWidget);

      resize(tester, phone);
      await tester.pumpAndSettle();
      expect(find.text('Album'), findsNothing);
      expect(find.text('Radiohead · OK Computer'), findsWidgets);
    });
  });
}
