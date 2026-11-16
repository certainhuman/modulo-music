// Plays music from a real Modulo server through the real audio engine.
//
// It needs a running server whose first album has at least two playable
// tracks, each at least 20 seconds long, and it is skipped unless the
// server's address is given:
//
//   flutter test integration_test/playback_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

/// Pumps frames until [condition] holds, failing after [timeout].
Future<void> _waitFor(
  WidgetTester tester,
  String what,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('Timed out waiting for $what');
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'plays, seeks and skips through an album streamed from the server',
    skip: _server.isEmpty,
    (tester) async {
      MediaKit.ensureInitialized();
      // In-memory preferences, so the test neither reads nor changes the
      // address saved by a real installation of the app.
      SharedPreferences.setMockInitialValues({'server_url': _server});
      final preferences = await SharedPreferences.getInstance();

      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            coreVersionProvider.overrideWithValue('not loaded'),
          ],
          child: const ModuloApp(),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      PlaybackState playback() => container.read(playbackProvider);
      Duration position() =>
          container.read(playbackPositionProvider).value ?? Duration.zero;

      // Open the first album in the library.
      final tiles = find.byType(ListTile);
      await _waitFor(
        tester,
        'the album list',
        () => tiles.evaluate().isNotEmpty,
      );
      await tester.tap(tiles.first);
      await _waitFor(
        tester,
        'the track list',
        () =>
            find.byTooltip('Back to albums').evaluate().isNotEmpty &&
            tiles.evaluate().isNotEmpty,
      );

      // Tap its first track.
      await tester.tap(tiles.first);
      await _waitFor(
        tester,
        'playback to start and advance',
        () => playback().playing && position() > const Duration(seconds: 1),
      );
      final first = playback().current!.track;
      expect(playback().duration, greaterThan(const Duration(seconds: 19)));
      expect(find.byTooltip('Pause'), findsOneWidget);

      // Seeking forward needs the server to honour a range request.
      await container
          .read(playbackProvider.notifier)
          .seek(const Duration(seconds: 12));
      await _waitFor(
        tester,
        'the seek to land',
        () => position() >= const Duration(seconds: 12),
      );
      expect(position(), lessThan(const Duration(seconds: 17)));

      // Skip to the next track with the button a person would press.
      await tester.tap(find.byTooltip('Next'));
      await _waitFor(
        tester,
        'the next track to play',
        () =>
            playback().current!.track.id != first.id &&
            playback().playing &&
            position() > Duration.zero &&
            position() < const Duration(seconds: 10),
      );

      // Pause, and check that the position really stops moving. The engine
      // reports "paused" a moment before the last position updates arrive,
      // so let it settle before taking the first reading.
      await tester.tap(find.byTooltip('Pause'));
      await _waitFor(tester, 'playback to pause', () => !playback().playing);
      await tester.pump(const Duration(milliseconds: 500));
      final pausedAt = position();
      await tester.pump(const Duration(seconds: 2));
      expect(position() - pausedAt, lessThan(const Duration(milliseconds: 50)));
      expect(playback().error, isNull);
    },
  );
}
