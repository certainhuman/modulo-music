// Getting around through a real Modulo server, which asks MusicBrainz, the
// Cover Art Archive and Wikimedia: an artist found by searching, their page
// with photo and discography, an album of theirs, and the names that lead
// from one to the other.
//
// It needs a running test server (see `support/sign_in.dart`) that can reach
// those services. It is skipped unless it is given the server's address:
//
//   flutter test integration_test/getting_around_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
//
// It prints how long the artist's page and photo took to come.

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
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

/// Taps the name [link] where it shows, inside [within] if given.
Future<void> _follow(WidgetTester tester, String link, {Finder? within}) async {
  await tester.tapOnText(
    find.textRange.ofSubstring(link, descendentOf: within),
  );
  await tester.pump();
}

Finder _covers() => find.descendant(
  of: find.byType(CustomScrollView),
  matching: find.byType(ArtImage),
);

int _coversShown(WidgetTester tester) => _covers().evaluate().length;

/// How many covers on screen have come and been drawn.
int _coversDrawn(WidgetTester tester) => tester
    .widgetList<RawImage>(
      find.descendant(of: _covers(), matching: find.byType(RawImage)),
    )
    .where((image) => image.image != null)
    .length;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'an artist is found, their page shows everything, and names lead on',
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
      await signInThroughTheApp(tester, libraryHasAlbums: false);

      // Artists, by searching.
      await tester.tap(section('Search'));
      // The search page itself: the library has a text field too.
      await waitFor(tester, 'search', () => shown(find.byType(SearchPage)));
      await tester.tap(chipNamed('Artists'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'radiohead');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      final radiohead = find.widgetWithText(ListTile, 'Radiohead');
      await waitThroughBusyAnswers(tester, 'the artists found', radiohead);
      await tester.pump(const Duration(seconds: 3));
      await saveScreenshot(tester, 'around-1-artists');

      // Their page.
      final asked = DateTime.now();
      await tester.tap(radiohead.first);
      await tester.pump();
      await waitThroughBusyAnswers(
        tester,
        'the artist page',
        find.textContaining('Group · GB'),
      );
      final pageCame = DateTime.now().difference(asked);
      await waitFor(
        tester,
        'the photo credit',
        () => shown(find.textContaining('Wikimedia Commons')),
        timeout: const Duration(seconds: 40),
      );
      final photoCame = DateTime.now().difference(asked);
      // Covers come in as they are fetched.
      final grid = DateTime.now();
      await waitFor(
        tester,
        'the covers on screen',
        () => _coversDrawn(tester) == _coversShown(tester),
      );
      final coversCame = DateTime.now().difference(grid);
      await saveScreenshot(tester, 'around-2-artist');
      expect(find.textContaining('Group · GB'), findsOneWidget);
      // Their albums are under the header and their popular songs.
      await tester.dragUntilVisible(
        find.text('Albums'),
        find.byType(CustomScrollView),
        const Offset(0, -200),
      );
      await tester.pumpAndSettle();
      expect(find.text('Albums'), findsOneWidget);

      // An album of theirs, looked at without adding it.
      // Its cover in the discography; its songs show it too, in a column.
      final okComputer = find.descendant(
        of: find.byType(CoverTile),
        matching: find.text('OK Computer'),
      );
      await tester.dragUntilVisible(
        okComputer,
        find.byType(CustomScrollView),
        const Offset(0, -200),
      );
      // Clear of the bar floating over the top of the page.
      await Scrollable.ensureVisible(
        tester.element(okComputer),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(okComputer);
      await tester.pump();
      await waitThroughBusyAnswers(
        tester,
        'the album',
        find.text('Paranoid Android'),
      );
      await tester.pump(const Duration(seconds: 3));
      await saveScreenshot(tester, 'around-3-album');

      // Its artist's name leads back to their page.
      await _follow(tester, 'Radiohead', within: find.byType(CollectionHeader));
      await waitFor(
        tester,
        'the artist page again',
        () => shown(find.textContaining('Group · GB')),
      );

      // Back, a page at a time, to the artists found.
      for (final what in ['the album', 'the artist page', 'the artists']) {
        await tester.tap(find.byTooltip('Back'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(shown(find.byTooltip('Back')), what != 'the artists');
      }
      expect(shown(radiohead), isTrue);

      // A song's album, from its row.
      await tester.tap(chipNamed('Songs'));
      await tester.pump();
      final song = find.textContaining('Radiohead · on ');
      await waitThroughBusyAnswers(tester, 'the songs found', song);
      await saveScreenshot(tester, 'around-4-songs');
      final albumTitle = RegExp(r'on (.+?) · ')
          .firstMatch(tester.widget<Text>(song.first).textSpan!.toPlainText());
      await _follow(
        tester,
        albumTitle!.group(1)!,
        within: find.ancestor(of: song.first, matching: find.byType(ListTile)),
      );
      await waitThroughBusyAnswers(
        tester,
        "the song's album",
        find.byWidgetPredicate(
          (widget) =>
              (widget is Tooltip && widget.message == 'Album options') ||
              (widget is Text && widget.data == 'Add to library'),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      await saveScreenshot(tester, 'around-5-song-album');

      // ignore: avoid_print
      print(
        'Artist page in ${pageCame.inMilliseconds} ms, '
        'photo and credit in ${photoCame.inMilliseconds} ms, '
        'covers on screen ${coversCame.inMilliseconds} ms after that',
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
