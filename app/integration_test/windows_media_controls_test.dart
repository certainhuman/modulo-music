// Checks the app's media controls from Windows' side: what the system says
// is playing, and whether its pause, next and seek commands reach the app.
// These are the same commands the keyboard's media keys send.
//
// Windows only. Like the playback test, it needs a running test server
// whose first album has at least two playable tracks of 20 seconds or more:
//
//   flutter test integration_test/windows_media_controls_test.dart \
//     -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650

import 'dart:convert';
import 'dart:io';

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
import 'package:modulo/src/rust/frb_generated.dart';
import 'package:modulo/system/start_system_media_session.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:modulo/system/windows_media_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

/// PowerShell that finds this app among the system's media sessions,
/// optionally sends it a command, and prints what the system knows about it
/// as JSON. `$action` and `$seekSeconds` are set by [_windows].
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
$manager = Await ($managerType::RequestAsync()) $managerType
$sessions = @($manager.GetSessions())
$session = $sessions | Where-Object { $_.SourceAppUserModelId -like '*modulo*' } | Select-Object -First 1
if ($null -eq $session) {
  @{ found = $false; otherSessions = $sessions.Count } | ConvertTo-Json -Compress
  exit 0
}
switch ($action) {
  'pause' { [void](Await ($session.TryPauseAsync()) ([bool])) }
  'play'  { [void](Await ($session.TryPlayAsync()) ([bool])) }
  'next'  { [void](Await ($session.TrySkipNextAsync()) ([bool])) }
  'seek'  { [void](Await ($session.TryChangePlaybackPositionAsync([int64]$seekSeconds * 10000000)) ([bool])) }
}
$propertiesType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]
$properties = Await ($session.TryGetMediaPropertiesAsync()) $propertiesType
$info = $session.GetPlaybackInfo()
$timeline = $session.GetTimelineProperties()
@{
  found = $true
  title = $properties.Title
  artist = $properties.Artist
  album = $properties.AlbumTitle
  status = $info.PlaybackStatus.ToString()
  nextEnabled = [bool]$info.Controls.IsNextEnabled
  previousEnabled = [bool]$info.Controls.IsPreviousEnabled
  endSeconds = $timeline.EndTime.TotalSeconds
} | ConvertTo-Json -Compress
''';

/// Asks Windows about this app's media session, after sending it [action]
/// (`pause`, `play`, `next` or `seek`) if one is given.
Future<Map<String, dynamic>> _windows({
  String action = 'none',
  int seekSeconds = 0,
}) async {
  final script = "\$action = '$action'\n\$seekSeconds = $seekSeconds\n$_probe";
  // PowerShell takes an encoded command as base64 of UTF-16LE text.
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
    'Windows shows what is playing and its media commands reach the app',
    skip: !Platform.isWindows || _server.isEmpty,
    (tester) async {
      MediaKit.ensureInitialized();
      await RustLib.init();
      final systemMedia = await startSystemMediaSession();
      expect(systemMedia, isA<WindowsMediaSession>());
      SharedPreferences.setMockInitialValues({'server_url': _server});
      final preferences = await SharedPreferences.getInstance();

      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
            offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
            systemMediaSessionProvider.overrideWithValue(systemMedia),
          ],
          child: const ModuloApp(),
        ),
      );
      await signInThroughTheApp(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      PlaybackState playback() => container.read(playbackProvider);
      Duration position() =>
          container.read(playbackPositionProvider).value ?? Duration.zero;

      // Nothing is playing yet, so Windows should not list the app at all.
      expect((await _windows())['found'], isFalse);

      // Play the first track of the first album.
      final tiles = find.byType(ListTile);
      await waitFor(
        tester,
        'the album list',
        () => tiles.evaluate().isNotEmpty,
      );
      await tester.tap(tiles.first);
      await waitFor(
        tester,
        'the track list',
        () => find.byTooltip('Back to albums').evaluate().isNotEmpty,
      );
      await tester.tap(tiles.first);
      await waitFor(
        tester,
        'playback to start',
        () => playback().playing && playback().duration > Duration.zero,
      );
      final first = playback().current!;

      // Windows now knows the track, that it is playing, and how long it is.
      await tester.pump(const Duration(milliseconds: 500));
      var system = await _windows();
      expect(system['found'], isTrue, reason: '$system');
      expect(system['title'], first.track.title);
      expect(system['artist'], first.track.artist);
      expect(system['album'], first.albumTitle);
      expect(system['status'], 'Playing');
      expect(system['nextEnabled'], isTrue);
      expect(system['previousEnabled'], isTrue);
      expect(
        system['endSeconds'],
        closeTo(playback().duration.inMilliseconds / 1000, 0.5),
      );

      // Pause from Windows, as the pause key would.
      await _windows(action: 'pause');
      await waitFor(tester, 'the app to pause', () => !playback().playing);
      await tester.pump(const Duration(milliseconds: 500));
      expect((await _windows())['status'], 'Paused');

      // Resume from Windows.
      await _windows(action: 'play');
      await waitFor(tester, 'the app to resume', () => playback().playing);

      // Seek from Windows.
      await _windows(action: 'seek', seekSeconds: 12);
      await waitFor(
        tester,
        'the seek to land',
        () => position() >= const Duration(seconds: 12),
      );
      expect(position(), lessThan(const Duration(seconds: 18)));

      // Skip from Windows, as the next-track key would.
      await _windows(action: 'next');
      await waitFor(
        tester,
        'the next track',
        () =>
            playback().current!.track.id != first.track.id &&
            playback().playing,
      );
      await tester.pump(const Duration(milliseconds: 500));
      system = await _windows();
      expect(system['title'], playback().current!.track.title);
      expect(system['title'], isNot(first.track.title));
      expect(system['status'], 'Playing');

      // Stop the audio before the test ends.
      await container.read(playbackProvider.notifier).togglePlaying();
      await waitFor(tester, 'playback to pause', () => !playback().playing);
    },
  );
}
