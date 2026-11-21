// The bars behind the mini player: the levels they are drawn from, as the
// server sends them and as the app keeps them, and the bars themselves,
// which move only while music plays, and not at all for a person who asks
// for less motion.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/levels_backdrop.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/player_morph.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

/// Paranoid Android's one rendition, in the recorded responses.
const _paranoidAndroidRendition = '01a1e33e-1a88-7148-9dac-88ed33a5a603';

/// Levels for the whole of Paranoid Android (6:24) that never rest, and
/// differ from one moment to the next.
final _song = levelsBytes(
  frames: 384000 ~/ 50,
  value: (frame, band) => 60 + (frame * 37 + band * 11) % 190,
);

ServerApi _api(FakeServer server) => ServerApi(
  baseUrl: _server,
  client: server.client,
  token: FakeServer.adminToken,
);

/// Just what levels need: the server and the device's store.
ProviderContainer _container(FakeServer server, OfflineStore store) {
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      offlineStoreProvider.overrideWithValue(store),
      serverApiProvider.overrideWithValue(_api(server)),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Lets requests and what follows from them finish, with no time passing.
Future<void> _settle(WidgetTester tester) async {
  for (var round = 0; round < 5; round++) {
    await tester.pump();
  }
}

/// Lets [time] pass a frame at a time: with music playing and the bars
/// moving, nothing settles.
Future<void> _run(
  WidgetTester tester, [
  Duration time = const Duration(seconds: 1),
]) async {
  const frame = Duration(milliseconds: 16);
  for (var passed = Duration.zero; passed < time; passed += frame) {
    await tester.pump(frame);
  }
}

/// Plays Paranoid Android from favourites, on a phone, where the mini
/// player is, and has the engine say it is [at] that far in.
Future<TestApp> _play(
  WidgetTester tester, {
  bool motion = true,
  bool visualizer = true,
  bool levels = true,
  Duration at = const Duration(seconds: 30),
}) async {
  final server = FakeServer()..favourites.add(paranoidAndroidTrackId);
  if (levels) server.levelsOf[paranoidAndroidTrackId] = _song;
  final app = await pumpApp(
    tester,
    phone,
    server: server,
    motion: motion,
    prepare: (app) async {
      if (!visualizer) await app.preferences.setBool('visualizer', false);
    },
  );
  await tester.tap(chip('Playlists'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Favourite songs'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await _run(tester, const Duration(milliseconds: 200));
  app.engine.reportPosition(at);
  await _run(tester, const Duration(milliseconds: 500));
  return app;
}

/// The bars behind the mini player's card.
final _cardBars = find.descendant(
  of: find.byType(NowPlayingBar),
  matching: find.byType(LevelsBackdrop),
);

/// The mini player's button that says [tooltip].
Finder _inCard(String tooltip) => find.descendant(
  of: find.byType(NowPlayingBar),
  matching: find.byTooltip(tooltip),
);

/// What [backdrop] draws just now: each bar, and the paint it is drawn in.
List<(RRect, Paint)> _drawn(WidgetTester tester, Finder backdrop) {
  final canvas = find.descendant(
    of: backdrop,
    matching: find.byType(CustomPaint),
  );
  if (canvas.evaluate().isEmpty) return const [];
  final paint = tester.widget<CustomPaint>(canvas.first).painter!;
  final recorder = _Recorder();
  paint.paint(recorder, tester.getSize(canvas.first));
  return recorder.bars;
}

/// A canvas that only notes the rounded rectangles drawn on it.
class _Recorder implements Canvas {
  final bars = <(RRect, Paint)>[];

  @override
  void drawRRect(RRect rrect, Paint paint) => bars.add((rrect, paint));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

void main() {
  group('levels as the server sends them', () {
    test('are read: bands, frame after frame, little-endian', () {
      final levels = Levels.fromBytes(
        levelsBytes(
          frames: 3,
          bands: 2,
          frameMs: 40,
          value: (frame, band) => frame * 10 + band,
        ),
      );

      expect((levels.bands, levels.frameMs, levels.frames), (2, 40, 3));
      expect(levels.at(0, 0), 0);
      expect(levels.at(2, 1), 21);
      // Silent before the song and after it.
      expect(levels.at(-1, 0), 0);
      expect(levels.at(3, 1), 0);
    });

    test('read their lengths in the right order of bytes', () {
      // 0x0132 milliseconds, 0x00010002 frames: wrong way round, both
      // would be far off.
      final levels = Levels.fromBytes(
        levelsBytes(frames: 0x00010002, bands: 1, frameMs: 0x0132),
      );

      expect(levels.frameMs, 306);
      expect(levels.frames, 65538);
    });

    test('are refused under another name', () {
      final bytes = levelsBytes(frames: 2)..[0] = 0x58;

      expect(() => Levels.fromBytes(bytes), throwsFormatException);
    });

    test('are refused in a format this app does not know', () {
      final bytes = levelsBytes(frames: 2)..[4] = 2;

      expect(() => Levels.fromBytes(bytes), throwsFormatException);
    });

    test('are refused cut short, or with more than they say', () {
      final bytes = levelsBytes(frames: 4);

      expect(
        () => Levels.fromBytes(Uint8List.sublistView(bytes, 0, 8)),
        throwsFormatException,
      );
      expect(
        () =>
            Levels.fromBytes(Uint8List.sublistView(bytes, 0, bytes.length - 1)),
        throwsFormatException,
      );
      expect(
        () => Levels.fromBytes(Uint8List.fromList([...bytes, 0])),
        throwsFormatException,
      );
    });
  });

  group('a moment of a song', () {
    test('lies between the two frames nearest it', () {
      // Rising, so nothing earlier is louder: 0, 50, 100, ...
      final levels = Levels.fromBytes(
        levelsBytes(
          frames: 5,
          bands: 1,
          frameMs: 100,
          value: (frame, _) => frame * 50,
        ),
      );

      // Frame 1 is centred at 150 ms, frame 2 at 250 ms.
      expect(
        LevelsFrame.at(levels, const Duration(milliseconds: 150)).values[0],
        closeTo(50 / 255, 1e-9),
      );
      expect(
        LevelsFrame.at(levels, const Duration(milliseconds: 200)).values[0],
        closeTo(75 / 255, 1e-9),
      );
      expect(
        LevelsFrame.at(levels, const Duration(milliseconds: 225)).values[0],
        closeTo(87.5 / 255, 1e-9),
      );
    });

    test('rises at once and falls away over a few frames', () {
      // One loud frame, then silence.
      final levels = Levels.fromBytes(
        levelsBytes(
          frames: 10,
          bands: 1,
          frameMs: 100,
          value: (frame, _) => frame == 0 ? 255 : 0,
        ),
      );
      double at(int milliseconds) => LevelsFrame.at(
        levels,
        Duration(milliseconds: milliseconds),
      ).values[0];

      expect(at(50), 1);
      // A frame later, and each after, a little less is left.
      final falling = [
        for (final ms in [150, 250, 350, 450]) at(ms),
      ];
      expect(falling[0], closeTo(LevelsFrame.fall, 1e-9));
      for (var i = 1; i < falling.length; i++) {
        expect(falling[i], lessThan(falling[i - 1]));
        expect(falling[i], greaterThan(0));
      }
      // And then it is gone.
      expect(at(550), 0);
      expect(at(900), 0);
    });

    test('is the same whenever it is asked for', () {
      final levels = Levels.fromBytes(_song);
      const moment = Duration(seconds: 61, milliseconds: 234);

      expect(
        LevelsFrame.at(levels, moment).values,
        LevelsFrame.at(levels, moment).values,
      );
    });

    test('is at rest once the song is over', () {
      final levels = Levels.fromBytes(levelsBytes(frames: 4, frameMs: 100));

      expect(LevelsFrame.at(levels, const Duration(seconds: 1)).isRest, isTrue);
      expect(LevelsFrame.at(levels, const Duration(hours: 1)).isRest, isTrue);
      expect(LevelsFrame.rest(16).isRest, isTrue);
      expect(
        LevelsFrame.at(levels, const Duration(milliseconds: 150)).isRest,
        isFalse,
      );
    });

    test('draws a smooth curve through every band', () {
      const values = [0, 255, 128, 64, 255, 0, 30, 200];
      final frame = LevelsFrame.at(
        Levels.fromBytes(
          levelsBytes(
            frames: 1,
            bands: values.length,
            value: (_, band) => values[band],
          ),
        ),
        // The middle of the one frame: exactly its values.
        const Duration(milliseconds: 25),
      );

      for (var band = 0; band < values.length; band++) {
        expect(
          heightAt(frame, (band + 0.5) / values.length),
          closeTo(values[band] / 255, 1e-9),
        );
      }
      for (var across = 0.0; across <= 1; across += 0.01) {
        expect(heightAt(frame, across), inInclusiveRange(0, 1));
      }
    });
  });

  group('the server', () {
    test('sends levels, of the rendition asked for', () async {
      final server = FakeServer()..levelsOf[paranoidAndroidTrackId] = _song;

      final bytes = await _api(server)
          .levels(paranoidAndroidTrackId, rendition: _paranoidAndroidRendition);

      expect(bytes, _song);
      expect(server.levelsRequests.single, (
        track: paranoidAndroidTrackId,
        rendition: _paranoidAndroidRendition,
      ));
    });

    test('says when it is still working them out', () async {
      final server = FakeServer()..levelsPending.add(paranoidAndroidTrackId);

      await expectLater(
        _api(server).levels(paranoidAndroidTrackId),
        throwsA(isA<LevelsPendingException>()),
      );
    });

    test('says when there are none', () async {
      expect(await _api(FakeServer()).levels(paranoidAndroidTrackId), isNull);
    });

    test('says when there is no such track', () async {
      await expectLater(
        _api(FakeServer()).levels('no-such-track'),
        throwsA(
          isA<ServerException>().having((e) => e.code, 'code', 'not_found'),
        ),
      );
    });
  });

  group('the levels of what plays', () {
    const streamed = (track: paranoidAndroidTrackId, rendition: null);
    const saved = (
      track: paranoidAndroidTrackId,
      rendition: _paranoidAndroidRendition,
    );

    testWidgets('are asked for again while the server works them out', (
      tester,
    ) async {
      final server = FakeServer()..levelsPending.add(paranoidAndroidTrackId);
      final store = MemoryOfflineStore();
      final container = _container(server, store);
      final watching = container.listen(levelsProvider(streamed), (_, _) {});
      await _settle(tester);
      expect(watching.read().value, isNull);
      expect(server.levelsRequests, hasLength(1));

      await tester.pump(levelsRetry);
      await _settle(tester);
      expect(server.levelsRequests, hasLength(2));

      server.levelsPending.clear();
      server.levelsOf[paranoidAndroidTrackId] = _song;
      await tester.pump(levelsRetry);
      await _settle(tester);
      expect(watching.read().value?.frames, 384000 ~/ 50);

      // Nothing more to ask once they are here.
      await tester.pump(levelsRetry * 3);
      await _settle(tester);
      expect(server.levelsRequests, hasLength(3));
      // Streamed, so only kept in memory.
      expect(store.documents.keys, isNot(contains(startsWith('levels-'))));
      watching.close();
      container.dispose();
    });

    testWidgets('are no longer asked for once nothing shows them', (
      tester,
    ) async {
      final server = FakeServer()..levelsPending.add(paranoidAndroidTrackId);
      final container = _container(server, MemoryOfflineStore());
      final watching = container.listen(levelsProvider(streamed), (_, _) {});
      await _settle(tester);
      expect(server.levelsRequests, hasLength(1));

      // Another track plays.
      watching.close();
      await _settle(tester);
      await tester.pump(levelsRetry * 3);
      await _settle(tester);

      expect(server.levelsRequests, hasLength(1));
      container.dispose();
    });

    testWidgets('of audio saved on the device are read from there, offline', (
      tester,
    ) async {
      final server = FakeServer()..unreachable = true;
      final store = MemoryOfflineStore();
      await store.writeDocument(
        LevelsLibrary.documentFor(_paranoidAndroidRendition),
        {'data': base64Encode(_song)},
      );
      final container = _container(server, store);
      final watching = container.listen(levelsProvider(saved), (_, _) {});
      await _settle(tester);

      expect(watching.read().value?.frames, 384000 ~/ 50);
      expect(server.levelsRequests, isEmpty);
      watching.close();
      container.dispose();
    });

    testWidgets('are left for later when the server cannot be reached', (
      tester,
    ) async {
      final server = FakeServer()..unreachable = true;
      final container = _container(server, MemoryOfflineStore());
      final watching = container.listen(levelsProvider(saved), (_, _) {});
      await _settle(tester);

      expect(watching.read().value, isNull);
      expect(watching.read().hasError, isFalse);
      watching.close();
      container.dispose();
    });
  });

  group('the bars behind the mini player', () {
    testWidgets('moving: rise and fall with the music while it plays', (
      tester,
    ) async {
      final app = await _play(tester);
      final card = tester.getSize(find.byKey(miniPlayerCard));
      final cardColour = tester
          .widget<Material>(find.byKey(miniPlayerCard))
          .color!;

      final now = _drawn(tester, _cardBars);
      expect(now, isNotEmpty);
      for (final (bar, paint) in now) {
        // Standing on the card's foot, no higher than most of the way up,
        // and faint.
        expect(bar.bottom, closeTo(card.height, 1));
        expect(bar.height, lessThanOrEqualTo(card.height * 0.7 + 0.01));
        expect(bar.width, LevelsBackdrop.barWidth);
        // A deeper shade of the card's colour.
        expect(
          paint.color.computeLuminance(),
          lessThan(cardColour.computeLuminance()),
        );
      }
      // Bass on the left, treble on the right, across the card.
      expect(now.first.$1.left, lessThan(card.width * 0.1));
      expect(now.last.$1.right, greaterThan(card.width * 0.9));

      // A moment later, without the engine saying anything new: worked out
      // from where it last said and how long ago that was.
      await _run(tester, const Duration(milliseconds: 300));
      final later = _drawn(tester, _cardBars);
      expect(later, isNotEmpty);
      expect([
        for (final (bar, _) in later) bar.top,
      ], isNot([for (final (bar, _) in now) bar.top]));

      // Somewhere else in the song, something else.
      app.engine.reportPosition(const Duration(minutes: 3));
      await _run(tester, const Duration(milliseconds: 100));
      expect([
        for (final (bar, _) in _drawn(tester, _cardBars)) bar.top,
      ], isNot([for (final (bar, _) in later) bar.top]));
      // Asked for as streamed: the server's best audio, which it streams.
      expect(
        app.server.levelsRequests.map((request) => request.rendition),
        everyElement(isNull),
      );
    });

    testWidgets('moving: settle when the music pauses, and stop', (
      tester,
    ) async {
      await _play(tester);
      expect(_drawn(tester, _cardBars), isNotEmpty);

      await tester.tap(_inCard('Pause'));
      // Would time out if anything still moved.
      await tester.pumpAndSettle();

      expect(_drawn(tester, _cardBars), isEmpty);
      // And rise again when it plays.
      await tester.tap(_inCard('Play'));
      await _run(tester, const Duration(milliseconds: 500));
      expect(_drawn(tester, _cardBars), isNotEmpty);
    });

    testWidgets('moving: are not drawn until there are levels', (tester) async {
      final app = await _play(tester, levels: false);

      expect(_drawn(tester, _cardBars), isEmpty);
      // The server said there are none: it is not asked again and again.
      expect(app.server.levelsRequests, hasLength(1));
    });

    testWidgets('keep still, and away, for a person who asks for less '
        'motion', (tester) async {
      final app = await _play(tester, motion: false);
      await tester.pumpAndSettle();

      expect(find.byType(NowPlayingBar), findsOneWidget);
      expect(
        find.descendant(of: _cardBars, matching: find.byType(CustomPaint)),
        findsNothing,
      );
      // Nor are levels fetched for nothing.
      expect(app.server.levelsRequests, isEmpty);
    });

    testWidgets('moving: are not drawn when turned off', (tester) async {
      final app = await _play(tester, visualizer: false);

      expect(
        find.descendant(of: _cardBars, matching: find.byType(CustomPaint)),
        findsNothing,
      );
      expect(app.server.levelsRequests, isEmpty);
    });

    testWidgets('moving: go up with the card into the full player, the '
        'same bars as the card', (tester) async {
      await _play(tester);

      await tester.tap(find.byType(NowPlayingBar));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 64));
      final likeness = find.descendant(
        of: find.byType(MorphFrame),
        matching: find.byType(LevelsBackdrop),
      );
      expect(likeness, findsOneWidget);
      final drawn = _drawn(tester, likeness);
      expect(drawn, isNotEmpty);
      // What the card under it draws at the same moment.
      expect(
        [for (final (bar, _) in drawn) bar],
        [for (final (bar, _) in _drawn(tester, _cardBars)) bar],
      );
      // Fading as the heart and play do.
      final fade = tester.widget<FadeTransition>(
        find
            .ancestor(of: likeness, matching: find.byType(FadeTransition))
            .first,
      );
      expect(fade.opacity.value, lessThan(1));

      // Gone once the player is up.
      await _run(tester);
      expect(likeness, findsNothing);
    });

    testWidgets('can be turned off in settings', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openSettings(tester);

      final tile = find.widgetWithText(
        SwitchListTile,
        'Bars behind the player',
      );
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);

      await tester.tap(tile);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(app.preferences.getBool('visualizer'), isFalse);
    });
  });
}
