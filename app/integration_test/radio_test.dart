// Radio through a real Modulo server: a station built around an artist,
// with songs from ListenBrainz that stream from YouTube Music, playing
// through a refill, adding nothing to the library, and keeping a copy of a
// song only once it is hearted.
//
// It needs a running test server (see `support/sign_in.dart`) started with
// `MODULO_YTDLP` set, that can reach ListenBrainz, MusicBrainz and YouTube.
// It is skipped unless it is given the server's address and told that all
// this is all right:
//
//   flutter test integration_test/radio_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651 \
//     --dart-define=MODULO_TEST_FETCH=live
//
// It prints how long the station took to start, and to refill.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');
const _fetch = String.fromEnvironment('MODULO_TEST_FETCH');

/// Nine Inch Nails, whose "The Slip" the streaming test plays.
const _nineInchNails = 'b7ffd2af-418f-4be2-bdd1-22f8b48613da';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'an artist\'s radio plays on, and keeps only what is hearted',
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
      await signInThroughTheApp(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      final api = container.read(serverApiProvider);
      final controller = container.read(playbackProvider.notifier);
      PlaybackState playback() => container.read(playbackProvider);
      Duration position() =>
          container.read(playbackPositionProvider).value ?? Duration.zero;
      final albumsBefore = (await api.albums()).length;

      // Started from an artist: their songs and others like them.
      final started = Stopwatch()..start();
      await controller.startRadio(
        const ArtistSeed(musicbrainzId: _nineInchNails),
        title: 'Nine Inch Nails',
      );
      final asked = started.elapsed;
      await waitFor(
        tester,
        'the first song to be heard',
        () => position() > const Duration(seconds: 1),
        timeout: const Duration(seconds: 60),
      );
      // ignore: avoid_print
      print(
        'radio: answered in ${asked.inMilliseconds} ms, heard after '
        '${started.elapsed.inMilliseconds} ms; '
        '${playback().queue.length} songs queued',
      );
      expect(playback().radio?.title, 'Nine Inch Nails');
      expect(playback().queue.length, greaterThan(4));
      final artists = {for (final item in playback().queue) item.track.artist};
      expect(artists.length, greaterThan(2), reason: '$artists');

      // Near the end of the queue, more come.
      final before = playback().queue.length;
      final refilled = Stopwatch()..start();
      await controller.jumpTo(before - 2);
      await waitFor(
        tester,
        'more songs from the station',
        () => playback().queue.length > before,
        timeout: const Duration(seconds: 60),
      );
      final added = playback().queue.skip(before).toList();
      // ignore: avoid_print
      print(
        'radio: refilled in ${refilled.elapsed.inMilliseconds} ms with '
        '${added.length} songs, by '
        '${{for (final item in added) item.track.artist}.join(', ')}',
      );
      expect(added.length, greaterThan(5));
      await waitFor(
        tester,
        'the song jumped to to be heard',
        () => position() > const Duration(seconds: 1),
        timeout: const Duration(seconds: 60),
      );
      await waitFor(
        tester,
        'the song to be added as it plays',
        () => !(playback().current?.isUpcoming ?? true),
        timeout: const Duration(seconds: 30),
      );
      final heard = playback().current!.track;

      // Nothing joined the library.
      expect((await api.albums()).length, albumsBefore);

      // Heard on radio, a song is not kept...
      Future<Track> again(Track track) =>
          api.listen(track.musicbrainzId ?? track.id);
      await tester.pump(const Duration(seconds: 20));
      expect((await again(heard)).renditions, isEmpty);

      // ...until it is hearted.
      await api.addFavourite(heard.id);
      final kept = Stopwatch()..start();
      var copy = await again(heard);
      while (copy.renditions.isEmpty && kept.elapsed.inSeconds < 120) {
        await tester.pump(const Duration(seconds: 3));
        copy = await again(heard);
      }
      // ignore: avoid_print
      print('radio: hearted song kept after ${kept.elapsed.inSeconds} s');
      expect(copy.renditions, isNotEmpty);
      await api.removeFavourite(heard.id);
      await controller.stop();
    },
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
