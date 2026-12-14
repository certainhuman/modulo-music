// Skipping silences: where a song's levels say nothing is to be heard for
// a few seconds or more, and how the player goes on past it when the
// person has asked it to.

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/silences.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// Levels of a song [seconds] long, with nothing to hear in each of
/// [silent], given in seconds from its start.
Levels _levels(int seconds, List<(double, double)> silent) =>
    Levels.fromBytes(_bytes(seconds, silent));

Uint8List _bytes(int seconds, List<(double, double)> silent) => levelsBytes(
  frames: seconds * 20,
  value: (frame, band) {
    final at = frame / 20;
    return silent.any((span) => at >= span.$1 && at < span.$2) ? 0 : 180;
  },
);

Duration _s(double seconds) => Duration(milliseconds: (seconds * 1000).round());

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

/// The places the engine was told to go to, in milliseconds.
List<int> _seeks(TestApp app) => [
  for (final call in app.engine.calls)
    if (call.startsWith('seek ')) int.parse(call.substring(5)),
];

/// Plays Paranoid Android (6:24), whose levels are [levels], with silences
/// skipped or not.
Future<TestApp> _play(
  WidgetTester tester,
  Uint8List levels, {
  bool skipping = true,
}) async {
  final app = await pumpApp(
    tester,
    phone,
    server: FakeServer()..levelsOf[paranoidAndroidTrackId] = levels,
  );
  if (skipping) {
    await _container(tester).read(skipSilencesProvider.notifier).set(true);
  }
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  expect(_container(tester).read(playbackProvider).playing, isTrue);
  return app;
}

/// The engine says it is [seconds] into the song, and what that sets off
/// is let happen.
Future<void> _at(WidgetTester tester, TestApp app, double seconds) async {
  app.engine.reportPosition(_s(seconds));
  await tester.pumpAndSettle();
}

void main() {
  group('the silences in a song', () {
    test('are what it starts and ends with, where no band rises off its '
        'floor for three seconds or more', () {
      final silences = silencesIn(
        _levels(240, [(0, 90), (120, 122), (150, 170), (230, 240)]),
      );
      // Those in the middle are part of the song, however long.
      expect(silences, [
        (start: _s(0), end: _s(90)),
        (start: _s(230), end: _s(240)),
      ]);
    });

    test('are not the second or two a song is cut with at either end', () {
      expect(silencesIn(_levels(200, [(0, 2), (198.5, 200)])), isEmpty);
      expect(silencesIn(_levels(200, [(0, 2), (190, 200)])), [
        (start: _s(190), end: _s(200)),
      ]);
    });

    test('are one, of a song with nothing in it at all', () {
      expect(silencesIn(_levels(30, [(0, 30)])), [(start: _s(0), end: _s(30))]);
    });

    test('are none in a song that never stops', () {
      expect(silencesIn(_levels(200, const [])), isEmpty);
    });

    test('take a band barely off its floor for silence, and one that is '
        'clearly off it for sound', () {
      Levels hum(int value) => Levels.fromBytes(
        levelsBytes(
          frames: 400,
          value: (frame, band) => frame < 200 ? (band == 4 ? value : 0) : 180,
        ),
      );
      expect(silencesIn(hum(2)), [(start: _s(0), end: _s(10))]);
      expect(silencesIn(hum(40)), isEmpty);
    });

    test('are found the same in levels of the richer kind, which are not '
        'scaled to the song: under each band\'s own floor', () {
      // A song at -20 dBFS (202), 50 frames a second. Its floor is 40 dB
      // under that: 95.
      Levels song(int Function(double at, int band) quiet) => Levels.fromBytes(
        richLevelsBytes(
          frames: 240 * 50,
          value: (frame, band) {
            final at = frame / 50;
            final silent = at < 90 || (at >= 150 && at < 170) || at >= 230;
            return silent ? quiet(at, band) : 202;
          },
        ),
      );

      // Digital nothing, and hiss well under the floor.
      for (final quiet in [0, 60]) {
        expect(silencesIn(song((at, band) => quiet)), [
          (start: _s(0), end: _s(90)),
          (start: _s(230), end: _s(240)),
        ], reason: '$quiet');
      }
      // A band barely over its floor is silence still; one clearly over
      // it is sound.
      expect(silencesIn(song((at, band) => band == 4 ? 97 : 0)), hasLength(2));
      expect(silencesIn(song((at, band) => band == 4 ? 120 : 0)), isEmpty);
    });
  });

  group('where to go on from', () {
    final silences = [
      (start: _s(0), end: _s(90)),
      (start: _s(150), end: _s(160)),
    ];

    test('in a silence, is a little short of its end', () {
      expect(pastSilence(silences, _s(0)), _s(89.7));
      expect(pastSilence(silences, _s(42)), _s(89.7));
      expect(pastSilence(silences, _s(150.2)), _s(159.7));
    });

    test('is nowhere else while there is sound', () {
      expect(pastSilence(silences, _s(90)), isNull);
      expect(pastSilence(silences, _s(120)), isNull);
      expect(pastSilence(silences, _s(200)), isNull);
    });

    test('is nowhere else so near the end of a silence that it is as well '
        'to play on', () {
      expect(pastSilence(silences, _s(89)), isNull);
      expect(pastSilence(silences, _s(89.8)), isNull);
    });
  });

  group('as a song plays', () {
    testWidgets('nothing is skipped unless the person asked for it', (
      tester,
    ) async {
      final app = await _play(tester, _bytes(384, [(0, 90)]), skipping: false);
      expect(_container(tester).read(skipSilencesProvider), isFalse);
      await _at(tester, app, 0.2);
      await _at(tester, app, 1);
      expect(_seeks(app), isEmpty);
      // Nor is anything fetched for it.
      expect(app.server.levelsRequests, isEmpty);
    });

    testWidgets('the silence it starts with is skipped, to just before the '
        'music', (tester) async {
      final app = await _play(tester, _bytes(384, [(0, 90)]));
      // The first word of where it is has its silences asked for.
      await _at(tester, app, 0.2);
      await _at(tester, app, 0.4);
      expect(_seeks(app), [89700]);
      // There, it plays on.
      await _at(tester, app, 89.9);
      await _at(tester, app, 95);
      expect(_seeks(app), [89700]);
    });

    testWidgets('one in the middle of it is played through', (tester) async {
      final app = await _play(tester, _bytes(384, [(100, 130)]));
      await _at(tester, app, 50);
      await _at(tester, app, 100.1);
      await _at(tester, app, 115);
      expect(_seeks(app), isEmpty);
    });

    testWidgets('one the song ends in is skipped to the end of the song', (
      tester,
    ) async {
      final app = await _play(tester, _bytes(384, [(300, 384)]));
      await _at(tester, app, 299);
      await _at(tester, app, 300.3);
      expect(_seeks(app), [383700]);
    });

    testWidgets('gone back into one, it is skipped again', (tester) async {
      final app = await _play(tester, _bytes(384, [(0, 90)]));
      await _at(tester, app, 0.2);
      await _at(tester, app, 0.4);
      expect(_seeks(app), [89700]);
      await tester.pump(const Duration(seconds: 5));
      await _at(tester, app, 120);
      // The person drags back to the start.
      await _container(tester).read(playbackProvider.notifier).seek(_s(10));
      await tester.pumpAndSettle();
      await _at(tester, app, 10.2);
      expect(_seeks(app), [89700, 10000, 89700]);
    });

    testWidgets('paused in one, it stays there', (tester) async {
      final app = await _play(tester, _bytes(384, [(0, 90)]));
      await _container(tester).read(playbackProvider.notifier).pause();
      await tester.pumpAndSettle();
      await _at(tester, app, 0.2);
      await _at(tester, app, 0.4);
      expect(_seeks(app), isEmpty);
    });

    testWidgets('the silences of what plays next are found out ahead, so '
        'that it starts past its own', (tester) async {
      final server = FakeServer()
        ..addPlaylist('Mix', [paranoidAndroidTrackId, nightDriveTrackId])
        ..levelsOf[paranoidAndroidTrackId] = _bytes(384, const [])
        ..levelsOf[nightDriveTrackId] = _bytes(200, [(0, 12)]);
      final app = await pumpApp(tester, desktop, server: server);
      await _container(tester).read(skipSilencesProvider.notifier).set(true);
      await tapChip(tester, 'Playlists');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mix'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Play Mix'));
      await tester.pumpAndSettle();
      expect(
        _container(tester).read(playbackProvider).current?.track.id,
        paranoidAndroidTrackId,
      );

      await _at(tester, app, 1);
      expect({
        for (final request in server.levelsRequests) request.track,
      }, containsAll([paranoidAndroidTrackId, nightDriveTrackId]));
      expect(_seeks(app), isEmpty);

      // The next begins, and is past its silence at the first word of it.
      await _container(tester).read(playbackProvider.notifier).next();
      await tester.pumpAndSettle();
      final asked = server.levelsRequests.length;
      app.engine.reportPosition(_s(0.1));
      await tester.pump();
      expect(_seeks(app), [11700]);
      expect(server.levelsRequests, hasLength(asked));
    });

    testWidgets('while the server works its levels out, they are asked for '
        'again, and the silence is skipped once they come', (tester) async {
      final server = FakeServer()..levelsPending.add(paranoidAndroidTrackId);
      final app = await pumpApp(tester, phone, server: server);
      await _container(tester).read(skipSilencesProvider.notifier).set(true);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await _at(tester, app, 0.2);
      await _at(tester, app, 0.4);
      expect(_seeks(app), isEmpty);
      final asked = server.levelsRequests
          .where((request) => request.track == paranoidAndroidTrackId)
          .length;
      // Not asked for at every word of where it is.
      await _at(tester, app, 0.6);
      await _at(tester, app, 0.8);
      expect(
        server.levelsRequests
            .where((request) => request.track == paranoidAndroidTrackId)
            .length,
        asked,
      );

      server
        ..levelsPending.clear()
        ..levelsOf[paranoidAndroidTrackId] = _bytes(384, [(0, 90)]);
      await tester.pump(const Duration(seconds: 4));
      await _at(tester, app, 4.2);
      expect(_seeks(app), [89700]);
    });
  });

  testWidgets('the setting is with the others for playback, off until '
      'turned on, and remembered', (tester) async {
    final app = await pumpApp(tester, phone);
    await openSettings(tester);
    final tile = find.widgetWithText(SwitchListTile, 'Skip silences');
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    expect(app.preferences.getBool('skip_silences'), isTrue);
    expect(_container(tester).read(skipSilencesProvider), isTrue);
  });
}
