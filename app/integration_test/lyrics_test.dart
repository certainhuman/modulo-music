// Lyrics as the song plays, through a real Modulo server and the real
// audio engine: the line being sung moves on with the song, and tapping a
// later line plays from there.
//
// It needs a running test server (see `support/sign_in.dart`) whose first
// album by title starts with a track that has an `.lrc` file beside it,
// with a line at 4 seconds called "Invented line two" and one at 13 seconds
// called "Invented line four":
//
//   flutter test integration_test/lyrics_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

/// Whether [text] is shown as the line being sung.
bool _sung(WidgetTester tester, String text) {
  final style = find.ancestor(
    of: find.text(text),
    matching: find.byType(AnimatedDefaultTextStyle),
  );
  return shown(style) &&
      tester.widget<AnimatedDefaultTextStyle>(style.first).style.fontWeight ==
          FontWeight.w800;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'lyrics follow the song, and a line tapped plays from there',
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
          ],
          child: const ModuloApp(),
        ),
      );
      await signInThroughTheApp(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      Duration position() =>
          container.read(playbackPositionProvider).value ?? Duration.zero;

      await openFirstAlbum(tester);
      await tester.tap(find.byType(ListTile).first);
      await waitFor(
        tester,
        'playback to start',
        () => container.read(playbackProvider).playing,
      );
      await tester.tap(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byTooltip('Open the player'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(
        find.descendant(
          of: find.byType(FullPlayer),
          matching: find.text('Lyrics'),
        ),
      );
      await waitFor(
        tester,
        'the lyrics',
        () => shown(find.text('Invented line two')),
      );

      await waitFor(
        tester,
        'the second line to be sung',
        () => _sung(tester, 'Invented line two'),
      );
      final sungAt = position();
      expect(sungAt, greaterThan(const Duration(milliseconds: 3500)));
      expect(sungAt, lessThan(const Duration(seconds: 7)));
      await saveScreenshot(tester, 'lyrics-1-following');

      await tester.tap(find.text('Invented line four'));
      await waitFor(
        tester,
        'the jump to the fourth line',
        () =>
            position() >= const Duration(seconds: 13) &&
            _sung(tester, 'Invented line four'),
      );
      expect(position(), lessThan(const Duration(seconds: 16)));
      await saveScreenshot(tester, 'lyrics-2-tapped');

      await container.read(playbackProvider.notifier).togglePlaying();
      await waitFor(
        tester,
        'playback to pause',
        () => !container.read(playbackProvider).playing,
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
