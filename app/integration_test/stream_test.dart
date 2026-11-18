// Plays a song straight from a search, through a real Modulo server that
// streams it from YouTube Music, then the songs after it on its album, and
// checks that the server kept a copy of what streamed.
//
// It needs a running test server (see `support/sign_in.dart`) that was
// started with `MODULO_YTDLP` set, so with yt-dlp and ffmpeg at hand, and
// that can reach MusicBrainz and YouTube. It plays songs from Nine Inch
// Nails' "The Slip", an album its makers released under a Creative Commons
// licence. It is skipped unless it is given the server's address and told
// that all this is all right:
//
//   flutter test integration_test/stream_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650 \
//     --dart-define=MODULO_TEST_FETCH=live
//
// It prints how long each song took to start: one readied by the search,
// one readied while the song before it played, and one skipped to before
// it could be.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');
const _fetch = String.fromEnvironment('MODULO_TEST_FETCH');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'plays a song from a search at once, and the rest of its album',
    skip: _server.isEmpty || _fetch != 'live',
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
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      PlaybackState playback() => container.read(playbackProvider);
      Duration position() =>
          container.read(playbackPositionProvider).value ?? Duration.zero;
      final controller = container.read(playbackProvider.notifier);

      // Every position the engine reports, in order.
      final positions = <Duration>[];
      container.listen(
        playbackPositionProvider,
        (_, next) => positions.add(next.value ?? Duration.zero),
      );

      /// Starts timing how long a song takes to be heard.
      (Stopwatch, int) startTiming() =>
          (Stopwatch()..start(), positions.length);

      /// Waits for the song at [index] to be heard, and says how long that
      /// took since [timing] started. A song is heard once its position has
      /// gone back to the start and then on, so the last position of the
      /// song before does not count.
      Future<Duration> heard(
        int index,
        (Stopwatch, int) timing,
        String what,
      ) async {
        final (since, from) = timing;
        bool started() {
          var fromTheStart = false;
          for (final at in positions.skip(from)) {
            if (at < const Duration(milliseconds: 250)) fromTheStart = true;
            if (fromTheStart && at > const Duration(milliseconds: 300)) {
              return true;
            }
          }
          return false;
        }

        await waitFor(
          tester,
          '$what to play',
          () => playback().index == index && playback().playing && started(),
          timeout: const Duration(seconds: 60),
        );
        final took = since.elapsed;
        expect(playback().error, isNull);
        // ignore: avoid_print
        print('$what started after ${took.inMilliseconds} ms');
        return took;
      }

      await tester.tap(section('Search'));
      // The search page itself: the library has a text field too.
      await waitFor(
        tester,
        'the search page',
        () => shown(find.byType(SearchPage)),
      );
      // Songs alone, rather than everything.
      await tester.tap(chipNamed('Songs'));
      await tester.pump();
      await tester.enterText(
        find.byType(TextField),
        'letting you nine inch nails',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      final onTheSlip = find.textContaining('Nine Inch Nails · on The Slip');
      await waitThroughBusyAnswers(tester, 'the song results', onTheSlip);
      await saveScreenshot(tester, 'stream-1-found');

      // The server readies the first few songs a search finds; give it the
      // while a person takes to choose. Three lookups at once take yt-dlp
      // about ten seconds on a modest machine.
      await tester.pump(const Duration(seconds: 15));
      final tapped = startTiming();
      await tester.tap(onTheSlip.first);
      final fromSearch = await heard(0, tapped, 'A song from the search');
      expect(playback().current!.track.title, 'Letting You');
      await saveScreenshot(tester, 'stream-2-playing');

      // The rest of the album follows it.
      await waitFor(
        tester,
        'the rest of the album to be queued',
        () => playback().queue.length > 1,
        timeout: const Duration(seconds: 30),
      );
      final upcoming = [for (final item in playback().queue) item.track.title];
      expect(upcoming.take(3), ['Letting You', 'Discipline', 'Echoplex']);

      // Seeking reads from further into what the source sends.
      await controller.seek(const Duration(seconds: 120));
      await waitFor(
        tester,
        'playback to go on from two minutes in',
        () => playback().playing && position() > const Duration(seconds: 121),
        timeout: const Duration(seconds: 30),
      );

      // The next song is readied while this one plays: by the server once
      // the app asked what follows, and by the engine opening it early.
      await tester.pump(const Duration(seconds: 15));
      final skipped = startTiming();
      await controller.next();
      final readied = await heard(1, skipped, 'The next song');
      expect(playback().current!.track.title, 'Discipline');
      // As it started, the server added it as a song of its own.
      await waitFor(
        tester,
        'the song to be added as it plays',
        () => !playback().current!.isUpcoming,
      );

      // Skipped to at once, the one after that has had little or no time
      // to be readied, and waits for the server to find it.
      final hurried = startTiming();
      await controller.next();
      final notReadied = await heard(2, hurried, 'A song skipped to at once');
      expect(playback().current!.track.title, 'Echoplex');
      await saveScreenshot(tester, 'stream-3-album');

      // Readied songs start quicker than finding and resolving one, which
      // takes yt-dlp five seconds or more.
      expect(fromSearch, lessThan(const Duration(seconds: 5)));
      expect(readied, lessThan(const Duration(seconds: 5)));
      expect(notReadied, lessThan(MediaKitEngine.networkTimeout));

      // The server keeps a copy of what streamed, fetched in the
      // background, and plays that from then on.
      final api = container.read(serverApiProvider);
      final first = playback().queue.first.track.id;
      final deadline = DateTime.now().add(const Duration(minutes: 3));
      while (!(await api.track(first)).isPlayable) {
        if (DateTime.now().isAfter(deadline)) {
          fail('Timed out waiting for the server to keep a copy');
        }
        await tester.pump(const Duration(seconds: 2));
      }
      await controller.stop();
    },
  );

  testWidgets(
    'looks at an album without adding it, and plays it',
    skip: _server.isEmpty || _fetch != 'live',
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
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      PlaybackState playback() => container.read(playbackProvider);
      Duration position() =>
          container.read(playbackPositionProvider).value ?? Duration.zero;

      await tester.tap(section('Search'));
      // The search page itself: the library has a text field too.
      await waitFor(
        tester,
        'the search page',
        () => shown(find.byType(SearchPage)),
      );
      await tester.enterText(
        find.byType(TextField),
        'the slip nine inch nails',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await waitThroughBusyAnswers(
        tester,
        'the album results',
        find.widgetWithText(ListTile, 'The Slip'),
      );
      await tester.tap(find.widgetWithText(ListTile, 'The Slip').first);
      await waitThroughBusyAnswers(
        tester,
        'the album to be looked up',
        find.text('Head Down'),
      );
      expect(find.text('Add to library'), findsOneWidget);
      await saveScreenshot(tester, 'preview-1-album');

      final tapped = Stopwatch()..start();
      await tester.tap(find.text('Head Down'));
      await waitFor(
        tester,
        'a track of it to play',
        () =>
            playback().playing &&
            playback().current?.track.title == 'Head Down' &&
            position() > const Duration(milliseconds: 300),
        timeout: const Duration(seconds: 60),
      );
      // ignore: avoid_print
      print(
        'A track of an album looked at started after '
        '${tapped.elapsed.inMilliseconds} ms',
      );
      expect(playback().error, isNull);
      // The rest of the album is queued after it, and it was not added.
      expect(playback().queue.length, greaterThan(5));
      await waitFor(
        tester,
        'the song to be added as it plays',
        () => !playback().current!.isUpcoming,
      );
      final albums = await container.read(serverApiProvider).albums();
      expect(albums.map((album) => album.title), isNot(contains('The Slip')));
      await saveScreenshot(tester, 'preview-2-playing');
      await container.read(playbackProvider.notifier).stop();
    },
  );
}
