// Downloads an album from a real server onto the real file system, then
// starts the app again with the server unreachable and plays it.
//
// Like the playback test, it needs a running test server whose first album
// has at least two playable tracks of 20 seconds or more:
//
//   flutter test integration_test/offline_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/file_offline_store.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/stream_quality.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:path_provider/path_provider.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

/// An HTTP client for which the server is unreachable, as on a device with
/// no network.
class _NoNetwork extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw http.ClientException('Network is unreachable', request.url);
}

/// The real audio engine, noting what it is asked to play.
class _WatchedEngine implements PlaybackEngine {
  final _real = MediaKitEngine();

  /// The queue most recently opened.
  List<Uri> opened = const [];

  @override
  Future<void> open(
    List<Uri> queue, {
    required int startAt,
    Map<String, String> headers = const {},
    Set<Uri> stored = const {},
    Duration at = Duration.zero,
    bool play = true,
  }) {
    opened = queue;
    return _real.open(
      queue,
      startAt: startAt,
      headers: headers,
      stored: stored,
      at: at,
      play: play,
    );
  }

  @override
  Stream<bool> get playing => _real.playing;
  @override
  Stream<Duration> get position => _real.position;
  @override
  Stream<Duration> get duration => _real.duration;
  @override
  Stream<int> get index => _real.index;
  @override
  Stream<String> get errors => _real.errors;
  @override
  Stream<bool> get buffering => _real.buffering;
  @override
  Future<void> append(
    List<Uri> queue, {
    Map<String, String> headers = const {},
    Set<Uri> stored = const {},
  }) => _real.append(queue, headers: headers, stored: stored);
  @override
  Future<void> insert(
    int index,
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) => _real.insert(index, url, headers: headers, stored: stored);
  @override
  Future<void> replace(
    int index,
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) => _real.replace(index, url, headers: headers, stored: stored);
  @override
  Future<void> move(int from, int to) => _real.move(from, to);
  @override
  Future<void> remove(int index) => _real.remove(index);
  @override
  Future<void> jump(int index) => _real.jump(index);
  @override
  Future<void> setRepeat(Repeat mode) => _real.setRepeat(mode);
  @override
  Future<void> play() => _real.play();
  @override
  Future<void> pause() => _real.pause();
  @override
  Future<void> seek(Duration position) => _real.seek(position);
  @override
  Future<void> next() => _real.next();
  @override
  Future<void> previous() => _real.previous();
  @override
  Future<void> setGain(double decibels) => _real.setGain(decibels);

  @override
  Future<void> setVolume(double level) => _real.setVolume(level);
  @override
  Future<Duration?> sounding() => _real.sounding();
  @override
  Future<void> setRate(double rate) => _real.setRate(rate);
  @override
  Future<void> setQuality(StreamQuality quality) => _real.setQuality(quality);
  @override
  Future<void> stop() => _real.stop();
  @override
  Future<void> dispose() => _real.dispose();
}

bool _shown(Finder finder) => finder.evaluate().isNotEmpty;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a downloaded album plays with the server unreachable',
    skip: _server.isEmpty,
    (tester) async {
      MediaKit.ensureInitialized();
      // Real files, in a folder of their own that is emptied first.
      final folder = Directory(
        '${(await getTemporaryDirectory()).path}/modulo_offline_e2e',
      );
      if (folder.existsSync()) folder.deleteSync(recursive: true);
      addTearDown(() {
        if (folder.existsSync()) folder.deleteSync(recursive: true);
      });
      final store = FileOfflineStore(folder);
      // What a device carries from one run of the app to the next.
      SharedPreferences.setMockInitialValues({'server_url': _server});
      final preferences = await SharedPreferences.getInstance();
      final tokens = MemoryTokenStore();

      Future<ProviderContainer> startApp({
        required http.Client client,
        required PlaybackEngine engine,
      }) async {
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            retry: (_, _) => null,
            overrides: [
              sharedPreferencesProvider.overrideWithValue(preferences),
              tokenStoreProvider.overrideWithValue(tokens),
              offlineStoreProvider.overrideWithValue(store),
              httpClientProvider.overrideWithValue(client),
              playbackEngineProvider.overrideWithValue(engine),
              coreVersionProvider.overrideWithValue('not loaded'),
            ],
            child: const ModuloApp(),
          ),
        );
        return ProviderScope.containerOf(
          tester.element(find.byType(ModuloApp)),
        );
      }

      // --- First run, online: sign in and download the first album. -------
      final onlineClient = http.Client();
      final firstEngine = _WatchedEngine();
      var container = await startApp(client: onlineClient, engine: firstEngine);
      await signInThroughTheApp(tester);

      await openFirstAlbum(tester);
      await waitFor(
        tester,
        'the album to open',
        () => _shown(find.byTooltip('Download album')),
      );
      await tester.tap(find.byTooltip('Download album'));
      await waitFor(
        tester,
        'the download to finish',
        () => _shown(find.byTooltip('Remove download')),
        timeout: const Duration(seconds: 60),
      );

      final saved = container.read(downloadsProvider).saved;
      expect(saved.length, greaterThanOrEqualTo(2));
      for (final location in saved.values) {
        final file = File.fromUri(location);
        expect(file.existsSync(), isTrue, reason: '$location');
        expect(file.lengthSync(), greaterThan(1000), reason: '$location');
        expect(file.path, contains('modulo_offline_e2e'));
      }
      // Nothing half-finished is left lying about.
      final leftovers = folder
          .listSync(recursive: true)
          .where((entry) => entry.path.endsWith('.part'));
      expect(leftovers, isEmpty);

      // --- Second run: the same device, with no way to reach the server. --
      await firstEngine.dispose();
      onlineClient.close();
      final offlineEngine = _WatchedEngine();
      addTearDown(offlineEngine.dispose);
      container = await startApp(client: _NoNetwork(), engine: offlineEngine);

      await waitFor(
        tester,
        'the app to open offline',
        () => _shown(find.textContaining('Offline.')),
      );
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsNothing);

      // The downloaded album is listed; open it and play its first track.
      final covers = find.byType(CoverTile);
      await waitFor(tester, 'the saved album', () => _shown(covers));
      await tester.tap(covers.first);
      await waitFor(
        tester,
        'the saved album to open',
        () => _shown(find.byTooltip('Remove download')),
      );
      await tester.tap(find.byType(ListTile).first);

      PlaybackState playback() => container.read(playbackProvider);
      Duration position() =>
          container.read(playbackPositionProvider).value ?? Duration.zero;
      await waitFor(
        tester,
        'playback from the device to start and advance',
        () => playback().playing && position() > const Duration(seconds: 1),
      );

      // Everything queued is a file on this device, so nothing can have
      // come from the network.
      expect(offlineEngine.opened.length, saved.length);
      expect(offlineEngine.opened.map((uri) => uri.scheme).toSet(), {'file'});
      expect(playback().duration, greaterThan(const Duration(seconds: 19)));
      expect(playback().error, isNull);

      // Skipping stays on the device too.
      final first = playback().current!.track.id;
      await tester.tap(find.byTooltip('Next').first);
      await waitFor(
        tester,
        'the next saved track',
        () => playback().current!.track.id != first && playback().playing,
      );

      await container.read(playbackProvider.notifier).togglePlaying();
      await waitFor(tester, 'playback to pause', () => !playback().playing);
    },
  );
}
