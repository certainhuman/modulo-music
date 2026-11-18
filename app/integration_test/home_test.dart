// Home through a real Modulo server: the rows it shows someone who has
// added and played an album and follows an artist, and that their covers
// lead on.
//
// It needs a running test server (see `support/sign_in.dart`) where the test
// account has added an album and played some of it, and follows an artist
// who has released something in the last 90 days, and which has been
// started again since, so that it has fetched what recommendations draw on
// (it does so when it starts). It is skipped unless it is given the
// server's address:
//
//   flutter test integration_test/home_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
//
// It prints how long Home took to show, and how many of its covers came.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/features/home/home_page.dart';
import 'package:modulo/features/home/shortcuts.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

/// The row of Home titled [title].
Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(Column)).first;

Finder _covers(Finder within) =>
    find.descendant(of: within, matching: find.byType(ArtImage));

/// How many of the covers in [within] have come and been drawn.
int _drawn(WidgetTester tester, Finder within) => tester
    .widgetList<RawImage>(
      find.descendant(of: _covers(within), matching: find.byType(RawImage)),
    )
    .where((image) => image.image != null)
    .length;

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find
        .descendant(
          of: find.byType(HomePage),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Home shows rows to start from, and their covers lead on',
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

      // Home's rows.
      final asked = DateTime.now();
      await tester.tap(section('Home'));
      await tester.pump();
      await waitFor(
        tester,
        'Home',
        () => shown(find.byType(ShortcutGrid)),
        timeout: const Duration(seconds: 40),
      );
      final homeCame = DateTime.now().difference(asked);
      expect(find.text('Recently added'), findsOneWidget);

      // Covers come in as they are fetched; the shortcuts' albums are from
      // the catalog, which has their covers.
      await waitFor(
        tester,
        'the covers of the shortcuts',
        () => _drawn(tester, find.byType(ShortcutGrid)) > 0,
        timeout: const Duration(seconds: 40),
      );
      final coversCame = DateTime.now().difference(asked);
      await tester.pump(const Duration(seconds: 5));
      final home = find.byType(HomePage);
      final shownCovers = _covers(home).evaluate().length;
      final drawnCovers = _drawn(tester, home);
      await saveScreenshot(tester, 'home-1');

      // A new release opens in Home without being added. Its row is below
      // the fold.
      await _scrollTo(tester, find.text('New from artists you follow'));
      final release = find
          .descendant(
            of: _row('New from artists you follow'),
            matching: find.byType(CoverTile),
          )
          .first;
      await _scrollTo(tester, release);
      await tester.pump(const Duration(seconds: 3));
      await saveScreenshot(tester, 'home-2-new-releases');
      await tester.tap(release);
      await tester.pump();
      await waitThroughBusyAnswers(
        tester,
        'the new release',
        find.text('Add to library'),
      );
      await tester.pump(const Duration(seconds: 2));
      await saveScreenshot(tester, 'home-3-new-release');
      expect(
        ProviderScope.containerOf(
          // Kept, out of sight, under the page opened over it.
          tester.element(find.byType(HomePage, skipOffstage: false)),
        ).read(selectedDestinationProvider),
        Destination.home,
      );
      await tester.tap(find.byTooltip('Back'));
      await tester.pump(const Duration(milliseconds: 300));

      // An artist to try opens their page.
      const toTry = 'Artists you might like';
      await _scrollTo(tester, find.text(toTry));
      final artist = find
          .descendant(of: _row(toTry), matching: find.byType(CoverTile))
          .first;
      await _scrollTo(tester, artist);
      await tester.pump(const Duration(seconds: 3));
      await saveScreenshot(tester, 'home-4-lower');
      final name = tester.widget<CoverTile>(artist).title;
      await tester.tap(artist);
      await tester.pump();
      await waitThroughBusyAnswers(
        tester,
        "the artist's page",
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              (widget.data == 'Follow' || widget.data == 'Following'),
        ),
      );
      await tester.pump(const Duration(seconds: 3));
      await saveScreenshot(tester, 'home-5-artist');
      expect(find.text(name), findsWidgets);

      // And back to Home, where it was.
      await tester.tap(find.byTooltip('Back'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(toTry), findsOneWidget);
      expect(shown(find.byTooltip('Back')), isFalse);

      // ignore: avoid_print
      print(
        'Home in ${homeCame.inMilliseconds} ms, the first cover in '
        '${coversCame.inMilliseconds} ms, and 5 s later $drawnCovers of the '
        '$shownCovers covers built had come',
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
