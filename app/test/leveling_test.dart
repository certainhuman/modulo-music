import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/loudness.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Rendition _measured(double lufs, {double peak = -1.5}) => Rendition(
  id: 'r',
  codec: 'flac',
  lossless: true,
  loudnessLufs: lufs,
  truePeakDbtp: peak,
);

const _unmeasured = Rendition(id: 'r', codec: 'opus', lossless: false);

Track _track(String id, Rendition rendition) => Track(
  id: id,
  title: 'Track $id',
  artists: const [],
  renditions: [rendition],
);

void main() {
  group('the gain for a track', () {
    const leveling = Leveling();

    test('brings it to the target loudness', () {
      expect(leveling.gainFor(_measured(-10)), closeTo(-8, 0.001));
      expect(
        const Leveling(target: LevelingTarget.louder).gainFor(_measured(-10)),
        closeTo(-4, 0.001),
      );
    });

    test('raises a quiet track only as far as its peaks allow', () {
      // 6 dB would take a -2 dBTP peak to +4: it stops at -1.
      expect(leveling.gainFor(_measured(-24, peak: -2)), closeTo(1, 0.001));
    });

    test('never raises or lowers by more than 12 dB', () {
      expect(leveling.gainFor(_measured(-40, peak: -30)), 12);
      expect(leveling.gainFor(_measured(4, peak: 1)), -12);
    });

    test('assumes a typical master for audio not measured yet', () {
      expect(leveling.gainFor(_unmeasured), closeTo(-6, 0.001));
      expect(leveling.gainFor(null), closeTo(-6, 0.001));
    });

    test('is nothing with leveling off', () {
      expect(const Leveling(enabled: false).gainFor(_measured(-5)), 0);
    });
  });

  group('playback', () {
    late FakeEngine engine;
    late ProviderContainer container;
    final album = AlbumDetail(
      album: const Album(id: 'album', title: 'Album', artists: []),
      tracks: [
        AlbumTrack(disc: 1, position: 1, track: _track('loud', _measured(-8))),
        AlbumTrack(
          disc: 1,
          position: 2,
          track: _track('quiet', _measured(-22, peak: -10)),
        ),
        AlbumTrack(disc: 1, position: 3, track: _track('new', _unmeasured)),
      ],
    );

    PlaybackController controller() =>
        container.read(playbackProvider.notifier);
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    setUp(() async {
      engine = FakeEngine();
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          playbackEngineProvider.overrideWithValue(engine),
          systemMediaSessionProvider.overrideWithValue(
            FakeSystemMediaSession(),
          ),
          offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
          serverApiProvider.overrideWithValue(
            ServerApi(
              baseUrl: Uri.parse('http://server.test:4650'),
              client: FakeServer().client,
              token: 'abc123',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(playbackProvider, (_, _) {});
    });

    test('plays each track at its own gain', () async {
      await controller().playAlbum(album, startTrackId: 'loud');
      await settle();
      expect(engine.gain, closeTo(-10, 0.001));

      await controller().next();
      await settle();
      expect(engine.gain, closeTo(4, 0.001));

      await controller().next();
      await settle();
      expect(engine.gain, closeTo(-6, 0.001));
    });

    test('follows the setting as it changes', () async {
      await controller().playAlbum(album, startTrackId: 'loud');
      await settle();

      await container
          .read(levelingProvider.notifier)
          .setTarget(LevelingTarget.louder);
      await settle();
      expect(engine.gain, closeTo(-6, 0.001));

      await container.read(levelingProvider.notifier).setEnabled(false);
      await settle();
      expect(engine.gain, 0);
    });
  });

  testWidgets('Settings say what it does to the song playing here', (
    tester,
  ) async {
    // Paranoid Android's one rendition.
    final server = FakeServer()
      ..loudnessOf['01a1e33e-1a88-7148-9dac-88ed33a5a603'] = (
        lufs: -8,
        peak: -0.5,
      );
    await pumpApp(tester, desktop, server: server);
    await openSettings(tester);
    expect(
      find.text('Every track at about the same loudness.'),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paranoid Android'));
    await tester.pumpAndSettle();
    await openSettings(tester);
    // −18 LUFS from −8, which its peaks allow.
    expect(find.text('This song \u221210.0 dB.'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Louder'));
    await tester.pumpAndSettle();
    expect(find.text('This song \u22126.0 dB.'), findsOneWidget);

    // Off, it says what it would do.
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(ListTile, 'Even out volume'),
        matching: find.byType(Switch),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Every track at about the same loudness.'),
      findsOneWidget,
    );
  });

  testWidgets('the setting is in Settings and is remembered', (tester) async {
    final app = await pumpApp(tester, desktop);
    await openSettings(tester);

    // Its switch at the end of its row.
    final toggle = find.descendant(
      of: find.widgetWithText(ListTile, 'Even out volume'),
      matching: find.byType(Switch),
    );
    expect(tester.widget<Switch>(toggle).value, isTrue);
    expect(find.text('Standard'), findsOneWidget);

    // Above the player bar, which covers the end of the page.
    await tester.ensureVisible(find.text('Louder'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Louder'));
    await tester.pumpAndSettle();
    expect(app.preferences.getString('leveling_target'), 'louder');

    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(toggle).value, isFalse);
    expect(app.preferences.getBool('leveling_enabled'), isFalse);
    // The choice of loudness goes with it.
    expect(find.text('Louder'), findsNothing);
  });
}
