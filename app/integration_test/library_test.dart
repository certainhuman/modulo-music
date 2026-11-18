// One person's library through a real Modulo server: two albums added from
// MusicBrainz, then the library as covers, its artists with their photos,
// its songs, put in order and filtered, an album taken out and put back,
// and an artist followed.
//
// It needs a running test server (see `support/sign_in.dart`) that can reach
// MusicBrainz, the Cover Art Archive and Wikimedia, and whose music folder
// has the album the other tests use. It is skipped unless it is given the
// server's address:
//
//   flutter test integration_test/library_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

/// The titles of the covers on screen, in order.
List<String> _covers(WidgetTester tester) => [
  for (final cover in tester.widgetList<CoverTile>(find.byType(CoverTile)))
    cover.title,
];

Future<void> _show(WidgetTester tester, String view) async {
  await tester.tap(
    find.descendant(
      of: find.byWidgetPredicate((widget) => widget is SegmentedButton),
      matching: find.text(view),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

/// Waits until every cover on screen has its picture or has none.
Future<void> _coversIn(WidgetTester tester) async {
  await waitFor(
    tester,
    'the pictures',
    () => tester
        .widgetList<RawImage>(
          find.descendant(
            of: find.byType(CoverTile),
            matching: find.byType(RawImage),
          ),
        )
        .every((image) => image.image != null),
    timeout: const Duration(seconds: 40),
  );
  await tester.pump(const Duration(seconds: 2));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a library of one\'s own, shown, ordered, filtered and changed',
    skip: _server.isEmpty,
    (tester) async {
      MediaKit.ensureInitialized();
      SharedPreferences.setMockInitialValues({'server_url': _server});
      final preferences = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
            offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
            coreVersionProvider.overrideWithValue('not loaded'),
          ],
          child: const ModuloApp(),
        ),
      );
      await signInThroughTheApp(tester);

      // Two albums from MusicBrainz, beside the music folder's.
      for (final (words, title) in [
        ('ok computer radiohead', 'OK Computer'),
        ('in rainbows radiohead', 'In Rainbows'),
      ]) {
        await addAndOpenAlbum(tester, words: words, title: title);
        await tester.tap(find.byTooltip('Back'));
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.tap(section('Library'));
      await waitFor(
        tester,
        'the albums added',
        () =>
            _covers(tester).take(2).toList().toString() ==
            ['In Rainbows', 'OK Computer'].toString(),
      );
      await _coversIn(tester);
      await saveScreenshot(tester, 'library-1-albums');

      // In order by year, and filtered.
      await tester.tap(find.byTooltip('Order'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<VoidCallback>, 'Year'),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        _covers(tester).indexOf('In Rainbows'),
        lessThan(_covers(tester).indexOf('OK Computer')),
      );
      await tester.enterText(find.byType(TextField), 'radiohead');
      await tester.pump(const Duration(milliseconds: 300));
      expect(_covers(tester), ['In Rainbows', 'OK Computer']);
      await saveScreenshot(tester, 'library-2-filtered');

      // Taken out from its menu, and put back.
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(CoverTile, 'OK Computer'),
          matching: find.byTooltip('Album options'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Remove from library'));
      await waitFor(
        tester,
        'the album to go',
        () => _covers(tester).toString() == ['In Rainbows'].toString(),
      );
      await waitFor(tester, 'the way back', () => shown(find.text('Undo')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Undo'));
      await waitFor(
        tester,
        'the album to come back',
        () => _covers(tester).contains('OK Computer'),
      );
      await tester.tap(find.byTooltip('Clear filter'));
      await tester.pump(const Duration(milliseconds: 300));

      // Artists, with their photos.
      await _show(tester, 'Artists');
      await waitFor(
        tester,
        'the artists',
        () => _covers(tester).contains('Radiohead'),
      );
      await _coversIn(tester);
      await saveScreenshot(tester, 'library-3-artists');

      // Followed from their page.
      await tester.tap(find.widgetWithText(CoverTile, 'Radiohead'));
      await waitThroughBusyAnswers(
        tester,
        'the artist page',
        find.text('Follow'),
      );
      await tester.tap(find.text('Follow'));
      await waitFor(
        tester,
        'the artist to be followed',
        () => shown(find.text('Following')),
      );
      await tester.tap(find.byTooltip('Back'));
      await tester.pump(const Duration(milliseconds: 300));

      // Songs, by title.
      await _show(tester, 'Songs');
      await waitFor(
        tester,
        'the songs',
        () =>
            shown(find.text('Paranoid Android')) || shown(find.text('15 Step')),
      );
      await tester.tap(find.byTooltip('Order'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<VoidCallback>, 'Title'),
      );
      await tester.pump(const Duration(seconds: 2));
      await saveScreenshot(tester, 'library-4-songs');
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
