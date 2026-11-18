// Finds an album on the real MusicBrainz through a real Modulo server, adds
// it to the library, and opens it there.
//
// It needs a running test server (see `support/sign_in.dart`) that can reach
// MusicBrainz, and it adds Radiohead's "Kid A" to that server's library. It
// is skipped unless it is given the server's address and told that asking
// the real MusicBrainz is all right:
//
//   flutter test integration_test/search_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650 \
//     --dart-define=MODULO_TEST_MUSICBRAINZ=live
//
// MusicBrainz turns away a share of all requests when it is busy. The test
// does what a person would: it presses "Try again".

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
import 'package:modulo/features/search/search_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');
const _musicBrainz = String.fromEnvironment('MODULO_TEST_MUSICBRAINZ');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'finds an album on MusicBrainz, adds it, and opens it in the library',
    skip: _server.isEmpty || _musicBrainz != 'live',
    (tester) async {
      // The player bar is part of the app, whatever the test is about.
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
      await signInThroughTheApp(tester, libraryHasAlbums: false);

      await tester.tap(section('Search'));
      // The search page itself: the library has a text field too.
      await waitFor(
        tester,
        'the search page',
        () => shown(find.byType(SearchPage)),
      );
      await saveScreenshot(tester, 'search-1-empty');

      // Title and artist together, the artist last: albums alone.
      await tester.tap(chipNamed('Albums'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'kid a radiohead');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      final kidA = find.widgetWithText(ListTile, 'Kid A');
      await waitThroughBusyAnswers(tester, 'the album results', kidA);
      await saveScreenshot(tester, 'search-2-albums');

      // The album itself comes before its singles and tributes.
      final best = tester.widget<ListTile>(find.byType(ListTile).first);
      expect((best.title! as Text).data, 'Kid A');
      expect(
        find.descendant(
          of: find.byType(ListTile).first,
          matching: find.textContaining('Radiohead · 2000'),
        ),
        findsOneWidget,
      );

      // Add it, unless an earlier run already has.
      final row = find.byType(ListTile).first;
      Finder inRow(String tooltip) =>
          find.descendant(of: row, matching: find.byTooltip(tooltip));
      if (!shown(inRow(openTooltip('Kid A')))) {
        await tester.tap(inRow(addTooltip('Kid A')));
        await tester.pump();
        await waitThroughBusyAnswers(
          tester,
          'the album to be added',
          inRow(openTooltip('Kid A')),
          pressAgain: inRow(addTooltip('Kid A')),
        );
      }
      await saveScreenshot(tester, 'search-3-added');

      // The same words find the title song, on the album now in the library.
      await tester.tap(chipNamed('Songs'));
      await tester.pump();
      await waitThroughBusyAnswers(tester, 'the song results', kidA);
      await saveScreenshot(tester, 'search-4-songs');
      final song = tester.widget<ListTile>(find.byType(ListTile).first);
      expect((song.title! as Text).data, 'Kid A');
      expect(
        find.descendant(
          of: find.byType(ListTile).first,
          matching: find.textContaining('Radiohead · on Kid A'),
        ),
        findsOneWidget,
      );
      final songRow = find.byType(ListTile).first;
      final open = find.descendant(
        of: songRow,
        matching: find.byTooltip(openTooltip('Kid A')),
      );
      expect(open, findsOneWidget);

      // Open it: the library's page for the album, with its tracks.
      await tester.tap(open);
      await waitFor(
        tester,
        'the album in the library',
        () =>
            shown(find.byTooltip('Back')) &&
            shown(find.text('Everything in Its Right Place')),
      );
      await saveScreenshot(tester, 'search-5-in-library');
      // Further down, under the album's header.
      await tester.dragUntilVisible(
        find.text('Idioteque'),
        find.byType(CustomScrollView),
        const Offset(0, -200),
      );
      expect(find.text('Idioteque'), findsOneWidget);

      // And the album list has it.
      await tester.tap(section('Library'));
      await waitFor(tester, 'the album list', () => shown(find.text('Kid A')));
    },
  );
}
