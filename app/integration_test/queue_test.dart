// The queue on the real audio engine: tracks put in next and at the end,
// moved, taken out and jumped to, with libmpv playing what the app says it
// is; and, on Windows, the album's cover beside what is playing in the
// system's media controls.
//
// It needs a running test server (see `support/sign_in.dart`) whose first
// album by title has at least three playable tracks and, for the cover, a
// picture: a `cover.jpg` beside its files will do.
//
//   flutter test integration_test/queue_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
//
// It only reads what Windows shows, and sends it no commands, so another
// copy of the app running alongside is left alone.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/file_offline_store.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/src/rust/frb_generated.dart';
import 'package:modulo/system/start_system_media_session.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

/// PowerShell that finds the system's media session showing `$title` and
/// prints, as JSON, whether it has a picture. (Windows PowerShell cannot
/// read the picture itself: its streams do not convert.)
const _probe = r'''
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
  $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
  $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1
function Await($operation, [Type]$resultType) {
  $task = $asTask.MakeGenericMethod($resultType).Invoke($null, @($operation))
  [void]$task.Wait(10000)
  $task.Result
}
$managerType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$propertiesType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]
$manager = Await ($managerType::RequestAsync()) $managerType
foreach ($session in @($manager.GetSessions())) {
  if ($session.SourceAppUserModelId -notlike '*modulo*') { continue }
  $properties = Await ($session.TryGetMediaPropertiesAsync()) $propertiesType
  if ($properties.Title -ne $title) { continue }
  @{ found = $true; thumbnail = ($null -ne $properties.Thumbnail) } | ConvertTo-Json -Compress
  exit 0
}
@{ found = $false } | ConvertTo-Json -Compress
''';

/// What Windows shows for the media session playing [title].
Future<Map<String, dynamic>> _windows(String title) async {
  final script = "\$title = '${title.replaceAll("'", "''")}'\n$_probe";
  final utf16 = <int>[
    for (final unit in script.codeUnits) ...[unit & 0xff, unit >> 8],
  ];
  final result = await Process.run('powershell', [
    '-NoProfile',
    '-NonInteractive',
    '-EncodedCommand',
    base64.encode(utf16),
  ]);
  expect(result.exitCode, 0, reason: 'PowerShell failed: ${result.stderr}');
  final lastLine = (result.stdout as String).trim().split('\n').last;
  return jsonDecode(lastLine) as Map<String, dynamic>;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'the queue is edited as it plays, and Windows shows the cover',
    skip: _server.isEmpty,
    (tester) async {
      MediaKit.ensureInitialized();
      await RustLib.init();
      final systemMedia = await startSystemMediaSession();
      SharedPreferences.setMockInitialValues({'server_url': _server});
      final preferences = await SharedPreferences.getInstance();
      final engine = MediaKitEngine();
      addTearDown(engine.dispose);
      // On disk, as in the app, so that a cover is a file Windows can read.
      final folder = Directory(
        '${(await getTemporaryDirectory()).path}/modulo_queue_e2e',
      );
      if (folder.existsSync()) folder.deleteSync(recursive: true);
      addTearDown(() {
        if (folder.existsSync()) folder.deleteSync(recursive: true);
      });

      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
            offlineStoreProvider.overrideWithValue(FileOfflineStore(folder)),
            systemMediaSessionProvider.overrideWithValue(systemMedia),
            playbackEngineProvider.overrideWithValue(engine),
          ],
          child: const ModuloApp(),
        ),
      );
      await signInThroughTheApp(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      PlaybackState playback() => container.read(playbackProvider);
      PlaybackController controller() =>
          container.read(playbackProvider.notifier);

      /// Whether libmpv is playing the track the app says is playing.
      bool inStep() {
        final current = playback().current;
        final url = engine.playingUrl;
        return current != null && url != null && url.contains(current.track.id);
      }

      // Play the first album from its first track.
      await openFirstAlbum(tester);
      final tracks = tester
          .widgetList<ListTile>(find.byType(ListTile))
          .map((tile) => (tile.title! as Text).data!)
          .toList();
      expect(tracks.length, greaterThanOrEqualTo(3));
      await tester.tap(find.text(tracks[0]));
      await waitFor(
        tester,
        'the first track to play',
        () => playback().playing && inStep(),
      );
      final queue = [for (final item in playback().queue) item.track.title];
      expect(queue, tracks.take(queue.length));

      // The last moved up to play next, without interrupting what plays.
      final last = queue.length - 1;
      await controller().moveInQueue(last, 1);
      await tester.pump(const Duration(milliseconds: 500));
      expect(playback().current!.track.title, tracks[0]);
      expect(inStep(), isTrue);
      await controller().next();
      await waitFor(
        tester,
        'the moved track to play',
        () => playback().current!.track.title == queue[last] && inStep(),
      );

      // The one played first, put in again at the end, then taken out.
      final played = playback().queue.first;
      await controller().enqueue([played], next: false);
      await tester.pump(const Duration(milliseconds: 300));
      expect(playback().queue.last.track.title, tracks[0]);
      await controller().removeFromQueue(playback().queue.length - 1);
      await tester.pump(const Duration(milliseconds: 300));
      expect(playback().queue.length, queue.length);
      expect(inStep(), isTrue);

      // Jump to the last.
      await controller().jumpTo(playback().queue.length - 1);
      await waitFor(
        tester,
        'the jump',
        () =>
            playback().index == playback().queue.length - 1 &&
            inStep() &&
            playback().playing,
      );

      // The full player, with what is up next.
      await controller().jumpTo(0);
      await waitFor(tester, 'the first again', () => playback().index == 0);
      await tester.tap(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byTooltip('Open the player'),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await saveScreenshot(tester, 'queue-1-full-player');

      // Windows shows the album's cover beside it.
      if (Platform.isWindows) {
        final title = playback().current!.track.title;
        Map<String, dynamic> shown = const {};
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        while (DateTime.now().isBefore(deadline)) {
          shown = await _windows(title);
          if (shown['thumbnail'] == true) break;
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(shown['found'], isTrue, reason: '$shown');
        expect(shown['thumbnail'], isTrue, reason: '$shown');
      }

      await controller().togglePlaying();
      await waitFor(tester, 'playback to pause', () => !playback().playing);
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
