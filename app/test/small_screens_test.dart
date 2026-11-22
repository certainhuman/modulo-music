// Every main screen fits a small phone, 360 by 640, and a window, with
// text at the size it is and 1.3 times larger: nothing runs over its edge.
// A row or column that overflows reports an error, which fails the test.
//
// Text is set in the app's own typeface here, rather than the test font,
// whose every letter is a square as wide as it is high, so that what is
// measured is what people see.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/typography.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

const _smallPhone = Size(360, 640);

/// Scrolls the page down to its end and back, so all of it is laid out.
Future<void> _scrollThrough(WidgetTester tester) async {
  final list = pageList;
  if (list.evaluate().isEmpty) return;
  for (var i = 0; i < 6; i++) {
    await tester.drag(list, const Offset(0, -500), warnIfMissed: false);
    await tester.pumpAndSettle();
  }
  await tester.drag(list, const Offset(0, 3000), warnIfMissed: false);
  await tester.pumpAndSettle();
}

Future<void> _tapSection(WidgetTester tester, String label) async {
  await tester.tap(inNavigation(label));
  await tester.pumpAndSettle();
}

Future<void> _search(WidgetTester tester, String words) async {
  await tester.enterText(find.byType(TextField), words);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

/// Starts the app with a favourite or two, so every list has something.
Future<TestApp> _start(
  WidgetTester tester,
  Size size, {
  Destination start = Destination.library,
}) => pumpApp(
  tester,
  size,
  start: start,
  server: FakeServer()
    ..favourites.addAll([paranoidAndroidTrackId, nightDriveTrackId]),
);

void main() {
  setUpAll(() async {
    await (FontLoader(
      fontFamily,
    )..addFont(rootBundle.load('assets/fonts/Figtree-Variable.ttf'))).load();
  });

  for (final size in [_smallPhone, desktop]) {
    for (final scale in [1.0, 1.3]) {
      // A window at its usual text size is what every other test sees.
      if (size == desktop && scale == 1.0) continue;
      final at = '${size.width.round()}×${size.height.round()}, text ×$scale';

      group('at $at', () {
        setUp(() {
          TestWidgetsFlutterBinding
                  .instance
                  .platformDispatcher
                  .textScaleFactorTestValue =
              scale;
        });
        tearDown(
          TestWidgetsFlutterBinding
              .instance
              .platformDispatcher
              .clearTextScaleFactorTestValue,
        );

        testWidgets('Home fits', (tester) async {
          await _start(tester, size, start: Destination.home);
          await _scrollThrough(tester);
        });

        testWidgets('Search fits, empty and with results', (tester) async {
          await _start(tester, size, start: Destination.search);
          await _search(tester, 'radiohead');
          await _scrollThrough(tester);
          for (final kind in ['Albums', 'Songs', 'Artists']) {
            await tester.tap(chip(kind));
            await tester.pumpAndSettle();
            await _scrollThrough(tester);
          }
        });

        testWidgets('the library fits, in each of its lists', (tester) async {
          await _start(tester, size);
          for (final view in ['Albums', 'Artists', 'Songs', 'Playlists']) {
            await tester.tap(chip(view));
            await tester.pumpAndSettle();
            await _scrollThrough(tester);
          }
        });

        testWidgets('an album, an artist and favourites fit', (tester) async {
          await _start(tester, size);
          await tester.tap(find.text('OK Computer'));
          await tester.pumpAndSettle();
          await _scrollThrough(tester);

          await _tapSection(tester, 'Search');
          await tester.tap(chip('Artists'));
          await tester.pumpAndSettle();
          await _search(tester, 'radiohead');
          await tester.tap(find.text('Radiohead').first);
          await tester.pumpAndSettle();
          await _scrollThrough(tester);

          // Twice: once to go there, and again for its own page.
          await _tapSection(tester, 'Library');
          await _tapSection(tester, 'Library');
          await tester.tap(chip('Playlists'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Favourite songs'));
          await tester.pumpAndSettle();
          await _scrollThrough(tester);
        });

        testWidgets("the app's own title bar fits, over the pages", (
          tester,
        ) async {
          await pumpApp(tester, size, window: const WindowState());
          await _scrollThrough(tester);
          await openSettings(tester);
          await _scrollThrough(tester);
        });

        testWidgets('Settings fit', (tester) async {
          await _start(tester, size);
          await openSettings(tester);
          await _scrollThrough(tester);
        });

        testWidgets('Administration fits, with everything wrong at once', (
          tester,
        ) async {
          final server = FakeServer()
            ..addAccount('someone-with-a-rather-long-username', 'long enough');
          (server.status['youtube_music'] as Map<String, dynamic>)['streams'] =
              {'state': 'resting', 'resting_seconds': 600};
          final scan = server.status['scan'] as Map<String, dynamic>;
          scan['last_error'] = 'could not read the music folder /music';
          (scan['last_scan'] as Map<String, dynamic>)['failed'] = 12345;
          server.tools['ytdlp'] = {'state': 'not_found', 'version': null};
          (server.storage['disks'] as List<Map<String, dynamic>>).add({
            'holds': 'music',
            'free_bytes': 1536 * 1024 * 1024,
            'total_bytes': 16000 * 1024 * 1024 * 1024,
            'low': true,
          });
          for (var i = 0; i < 6; i++) {
            server.fetchFailures.add({
              'kind': 'upgrade',
              'title': 'A Song With a Title That Goes On for Quite a While',
              'artist': 'The Artist & Their Many Friends',
              'error': 'Soulseek: nobody shares a lossless copy of it.',
              'failed_at': 1793707200 + i,
            });
          }
          await pumpApp(tester, size, server: server);
          await openAdministration(tester);
          await _scrollThrough(tester);
        });

        testWidgets('the player fits, with its lyrics and what is next', (
          tester,
        ) async {
          await _start(tester, size);
          await tester.tap(chip('Playlists'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Favourite songs'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Paranoid Android'));
          await tester.pumpAndSettle();
          if (size == desktop) {
            await tester.tap(
              find.descendant(
                of: find.byType(NowPlayingBar),
                matching: find.byTooltip('Open the player'),
              ),
            );
          } else {
            await tester.tap(find.byType(NowPlayingBar));
          }
          await tester.pumpAndSettle();
          for (final showing in ['Lyrics', 'Up next']) {
            await tester.tap(find.text(showing).last);
            await tester.pumpAndSettle();
          }
        });

        testWidgets('signing in fits, and setting up', (tester) async {
          await pumpApp(tester, size, token: null);
          await pumpApp(tester, size, server: FakeServer.fresh(), token: null);
          expect(find.text('Create the first account'), findsOneWidget);
        });
      });
    }
  }
}
