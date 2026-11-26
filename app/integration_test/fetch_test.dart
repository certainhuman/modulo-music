// Has a real Modulo server fetch an album's audio from YouTube Music, and
// plays the first track that arrives.
//
// It needs a running test server (see `support/sign_in.dart`) that was
// started with `MODULO_YTDLP` set, so with yt-dlp and ffmpeg at hand, and
// that can reach MusicBrainz and YouTube. It adds Nine Inch Nails' "The
// Slip" to that server's library, an album its makers released under a
// Creative Commons license, and starts the server fetching all ten tracks.
// It is skipped unless it is given the server's address and told that all
// this is all right:
//
//   flutter test integration_test/fetch_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650 \
//     --dart-define=MODULO_TEST_FETCH=live
//
// The test ends once the first track plays. The server carries on fetching
// the rest unless it is stopped.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');
const _fetch = String.fromEnvironment('MODULO_TEST_FETCH');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'gets audio for an album from YouTube Music and plays it',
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

      await addAndOpenAlbum(
        tester,
        words: 'the slip nine inch nails',
        title: 'The Slip',
      );
      ListTile firstTrack() =>
          tester.widget<ListTile>(find.byType(ListTile).first);
      expect((firstTrack().title! as Text).data, '999,999');
      await saveScreenshot(tester, 'fetch-1-added');

      // On a server that has not fetched this album before, nothing plays
      // yet and the page offers to get the audio.
      if (!firstTrack().enabled) {
        await waitFor(
          tester,
          'the offer to get audio',
          () => shown(find.text('Get audio')),
        );
        await tester.tap(find.text('Get audio'));
        await waitFor(
          tester,
          'the fetch to be under way',
          () => shown(find.textContaining('to go')),
        );
        await saveScreenshot(tester, 'fetch-2-under-way');
      }

      // A track takes the server ten seconds or so.
      await waitFor(
        tester,
        'the first track to get its audio',
        () => firstTrack().enabled,
        timeout: const Duration(minutes: 3),
      );
      await saveScreenshot(tester, 'fetch-3-first-track');

      await tester.tap(find.byType(ListTile).first);
      await waitFor(
        tester,
        'playback to start and advance',
        () => playback().playing && position() > const Duration(seconds: 2),
      );
      expect(playback().current!.track.title, '999,999');
      // The track is 1:25 long, give or take what YouTube's copy adds.
      expect(playback().duration.inSeconds, inInclusiveRange(80, 92));
      expect(playback().error, isNull);
      await saveScreenshot(tester, 'fetch-4-playing');
    },
  );
}
