// What moves with the music: behind the mini player and the bar, under the
// cover in the phone's full player, and behind the full player in a wide
// window; in either look; only while music plays, and not at all for a
// person who asks for less motion.

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/features/settings/settings_page.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/player_morph.dart';
import 'package:modulo/shell/player_showing.dart';
import 'package:modulo/shell/queue_view.dart';
import 'package:modulo/shell/visualizer.dart';
import 'package:modulo/shell/visualizer_looks.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/linked_text.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// Levels of the richer kind for the whole of Paranoid Android (6:24) that
/// never rest, and differ from one moment to the next.
final _song = richLevelsBytes(
  frames: 384000 ~/ 20,
  value: (frame, band) => 120 + (frame * 37 + band * 11) % 110,
);

/// The same of the kind servers made before send.
final _songBefore = levelsBytes(
  frames: 384000 ~/ 50,
  value: (frame, band) => 60 + (frame * 37 + band * 11) % 190,
);

/// Lets [time] pass a frame at a time: with music playing and things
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

/// Plays Paranoid Android from favorites, in a window of [size], and has
/// the engine say it is [at] that far in.
Future<TestApp> _play(
  WidgetTester tester, {
  Size size = phone,
  bool motion = true,
  bool visualizer = true,
  bool flash = true,
  String? look,
  Uint8List? levels,
  bool withLevels = true,
  Duration at = const Duration(seconds: 30),
}) async {
  final server = FakeServer()..favorites.add(paranoidAndroidTrackId);
  if (withLevels) server.levelsOf[paranoidAndroidTrackId] = levels ?? _song;
  final app = await pumpApp(
    tester,
    size,
    server: server,
    motion: motion,
    prepare: (app) async {
      if (!visualizer) await app.preferences.setBool('visualizer', false);
      if (!flash) await app.preferences.setBool('visualizer_flash', false);
      if (look != null) {
        await app.preferences.setString('visualizer_look', look);
      }
    },
  );
  await tapChip(tester, 'Playlists');
  await _run(tester, const Duration(milliseconds: 400));
  await tester.tap(find.text('Favorite songs'));
  await _run(tester, const Duration(milliseconds: 400));
  await tester.tap(find.text('Paranoid Android'));
  await _run(tester, const Duration(milliseconds: 200));
  app.engine.reportDuration(const Duration(minutes: 6, seconds: 24));
  app.engine.reportPosition(at);
  await _run(tester, const Duration(milliseconds: 500));
  return app;
}

/// Opens the full player from the mini player or the bar.
Future<void> _open(WidgetTester tester, {required bool wide}) async {
  if (wide) {
    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar).first,
        matching: find.byTooltip('Open the player'),
      ),
    );
  } else {
    await tester.tap(find.byType(NowPlayingBar));
  }
  await _run(tester, const Duration(milliseconds: 1200));
}

/// The visualizer drawn in [place].
Finder _in(VisualizerPlace place) => find.byWidgetPredicate(
  (widget) => widget is Visualizer && widget.place == place,
);

/// The mini player's button that says [tooltip].
Finder _inCard(String tooltip) => find.descendant(
  of: find.byType(NowPlayingBar),
  matching: find.byTooltip(tooltip),
);

/// What a visualizer draws just now.
class _Drawn implements Canvas {
  /// Each filled shape: its parts, and the paint it is drawn in.
  final filled = <(List<Rect>, Paint)>[];

  /// Each line: the box it lies in, how wide it is, and its color.
  final lines = <(Rect, double, Color)>[];

  /// Each plain rectangle, as the light along the foot is.
  final rects = <Rect>[];

  /// The parts of the first shape filled: the bars.
  List<Rect> get bars => filled.isEmpty ? const [] : filled.first.$1;

  bool get isEmpty => filled.isEmpty && lines.isEmpty && rects.isEmpty;

  @override
  void drawPath(Path path, Paint paint) {
    if (paint.style == PaintingStyle.stroke) {
      lines.add((path.getBounds(), paint.strokeWidth, paint.color));
      return;
    }
    filled.add((
      [
        for (final part in path.computeMetrics())
          part.extractPath(0, part.length).getBounds(),
      ],
      paint,
    ));
  }

  @override
  void drawRect(Rect rect, Paint paint) => rects.add(rect);

  @override
  void saveLayer(Rect? bounds, Paint paint) {}

  @override
  void restore() {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

/// What the visualizer found by [visualizer] draws just now, in its own
/// room; nothing if it has no painter.
_Drawn _drawn(WidgetTester tester, Finder visualizer) {
  final drawn = _Drawn();
  final canvas = find.descendant(
    of: visualizer,
    matching: find.byType(CustomPaint),
  );
  if (canvas.evaluate().isEmpty) return drawn;
  final painter = tester.widget<CustomPaint>(canvas.first).painter;
  painter?.paint(drawn, tester.getSize(canvas.first));
  return drawn;
}

/// Where the player's cover is drawn: the largest picture that is all on
/// screen. The one blurred behind the player in a wide window reaches past
/// its edges.
Rect _cover(WidgetTester tester) {
  final screen =
      Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;
  final covers =
      [
        for (final cover in find.byType(ArtImage).evaluate())
          tester.getRect(find.byWidget(cover.widget)),
      ].where(
        (cover) =>
            screen.contains(cover.topLeft) &&
            screen.contains(cover.bottomRight - const Offset(1, 1)),
      );
  return covers.reduce((one, other) => other.width > one.width ? other : one);
}

void main() {
  group('behind the mini player', () {
    final card = _in(VisualizerPlace.card);

    testWidgets('moving: bars rise and fall with the music while it plays', (
      tester,
    ) async {
      final app = await _play(tester);
      final size = tester.getSize(find.byKey(miniPlayerCard));

      final now = _drawn(tester, card).bars;
      expect(now, isNotEmpty);
      for (final bar in now) {
        // Standing on the card's foot, no higher than most of the way up.
        expect(bar.bottom, closeTo(size.height, 1));
        expect(bar.height, lessThanOrEqualTo(size.height * 0.76 + 0.01));
        expect(bar.width, closeTo(5, 0.01));
      }
      // Across the card: bass on the left, treble on the right. A band at
      // rest has no bar, so not every place has one.
      expect(now.first.left, lessThan(size.width * 0.2));
      expect(now.last.right, greaterThan(size.width * 0.8));

      // A moment later, without the engine saying anything new: worked out
      // from where it last said and how long ago that was.
      await _run(tester, const Duration(milliseconds: 300));
      final later = _drawn(tester, card).bars;
      expect(later, isNotEmpty);
      expect(later, isNot(now));

      // Somewhere else in the song, something else.
      app.engine.reportPosition(const Duration(minutes: 3));
      await _run(tester, const Duration(milliseconds: 100));
      expect(_drawn(tester, card).bars, isNot(later));
      // Asked for as streamed: the server's best audio, which it streams.
      expect(
        app.server.levelsRequests.map((request) => request.rendition),
        everyElement(isNull),
      );
    });

    testWidgets('moving: is drawn from levels of the kind servers made '
        'before send, too', (tester) async {
      await _play(tester, levels: _songBefore);

      final now = _drawn(tester, card).bars;
      expect(now, isNotEmpty);
      await _run(tester, const Duration(milliseconds: 300));
      expect(_drawn(tester, card).bars, isNot(now));
    });

    testWidgets('moving: settles when the music pauses, and stops', (
      tester,
    ) async {
      await _play(tester);
      expect(_drawn(tester, card).bars, isNotEmpty);

      await tester.tap(_inCard('Pause'));
      // Would time out if anything still moved.
      await tester.pumpAndSettle();

      expect(_drawn(tester, card).isEmpty, isTrue);
      // And rises again when it plays.
      await tester.tap(_inCard('Play'));
      await _run(tester, const Duration(milliseconds: 500));
      expect(_drawn(tester, card).bars, isNotEmpty);
    });

    testWidgets('moving: goes on as the song comes to play from the device, '
        'while its levels are asked for again', (tester) async {
      final app = await _play(tester);
      expect(_drawn(tester, card).bars, isNotEmpty);

      // Saved on the device as it plays, while the server is busy.
      app.server.levelsPending.add(paranoidAndroidTrackId);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      final listed = container.read(playbackProvider).current!.listed;
      await container.read(downloadsProvider.notifier).keepSong(listed);
      await _run(tester, const Duration(milliseconds: 500));
      expect(
        container.read(downloadsProvider).renditionFor(paranoidAndroidTrackId),
        isNotNull,
      );

      expect(_drawn(tester, card).bars, isNotEmpty);
      expect(app.server.levelsRequests.last.rendition, isNotNull);
    });

    testWidgets('moving: is not drawn until there are levels', (tester) async {
      final app = await _play(tester, withLevels: false);

      expect(_drawn(tester, card).isEmpty, isTrue);
      // The server said there are none: it is not asked again and again.
      expect(app.server.levelsRequests, hasLength(1));
    });

    testWidgets('keeps still, and away, for a person who asks for less '
        'motion', (tester) async {
      final app = await _play(tester, motion: false);
      await tester.pumpAndSettle();

      expect(find.byType(NowPlayingBar), findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.byType(CustomPaint)),
        findsNothing,
      );
      // Nor are levels fetched for nothing.
      expect(app.server.levelsRequests, isEmpty);
    });

    testWidgets('moving: is not drawn when turned off', (tester) async {
      final app = await _play(tester, visualizer: false);

      expect(
        find.descendant(of: card, matching: find.byType(CustomPaint)),
        findsNothing,
      );
      expect(app.server.levelsRequests, isEmpty);
    });

    testWidgets('moving: its light along the foot stays under the names', (
      tester,
    ) async {
      await _play(tester);
      final box = tester.getRect(find.byKey(miniPlayerCard));
      final names = tester.getRect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.text('Radiohead'),
        ),
      );

      expect(
        names.bottom,
        lessThanOrEqualTo(
          box.bottom - Look.underglowHeight(VisualizerPlace.card),
        ),
      );
      // Whatever light there is just now is no higher than that.
      for (final light in _drawn(tester, card).rects) {
        expect(
          light.height,
          lessThanOrEqualTo(Look.underglowHeight(VisualizerPlace.card)),
        );
      }
    });

    testWidgets('moving: goes up with the card into the full player, the '
        'same as the card', (tester) async {
      await _play(tester);

      await tester.tap(find.byType(NowPlayingBar));
      await tester.pump();
      await _run(tester, const Duration(milliseconds: 64));
      final likeness = find.descendant(
        of: find.byType(MorphFrame),
        matching: card,
      );
      expect(likeness, findsOneWidget);
      final drawn = _drawn(tester, likeness).bars;
      expect(drawn, isNotEmpty);
      // What the card under it draws at the same moment.
      expect(drawn, _drawn(tester, card.first).bars);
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

    testWidgets('moving: as ridges, is lines in a deeper shade of the card', (
      tester,
    ) async {
      await _play(tester, look: 'ridges');
      final color = tester.widget<Material>(find.byKey(miniPlayerCard)).color!;

      final now = _drawn(tester, card);
      // What sounds now, and the five moments after it.
      expect(now.lines, hasLength(6));
      for (final (_, width, ink) in now.lines) {
        expect(width, lessThanOrEqualTo(2));
        expect(
          ink.computeLuminance(),
          lessThanOrEqualTo(color.computeLuminance()),
        );
      }
      await _run(tester, const Duration(milliseconds: 300));
      expect([
        for (final (box, _, _) in _drawn(tester, card).lines) box,
      ], isNot([for (final (box, _, _) in now.lines) box]));
    });
  });

  group('in the phone\'s full player', () {
    final under = _in(VisualizerPlace.phone);

    testWidgets('moving: bars are a row of pills between the cover and the '
        'names', (tester) async {
      await _play(tester, size: const Size(400, 860));
      await _open(tester, wide: false);

      final room = tester.getRect(under);
      final cover = _cover(tester);
      final names = tester.getRect(
        find.descendant(
          of: find.byType(FullPlayer),
          matching: find.text('Paranoid Android'),
        ),
      );
      // It is told where the cover really is.
      expect(
        tester.widget<Visualizer>(under).cover!.shift(room.topLeft),
        within<Rect>(distance: 1, from: cover),
      );
      final pills = _drawn(tester, under).bars;
      expect(pills.length, greaterThan(20));
      for (final pill in pills.map((pill) => pill.shift(room.topLeft))) {
        expect(pill.top, greaterThan(cover.bottom));
        expect(pill.bottom, lessThan(names.top));
        expect(pill.left, greaterThanOrEqualTo(cover.left - 0.01));
        expect(pill.right, lessThanOrEqualTo(cover.right + 0.01));
        // Open about one line.
        expect(pill.center.dy, closeTo(pills.first.center.dy + room.top, 0.01));
      }
      // Some open, some at rest: dots as wide as they are high.
      expect(pills.map((pill) => pill.height).toSet().length, greaterThan(3));
    });

    testWidgets('moving: paused, the pills come to rest as a row of dots', (
      tester,
    ) async {
      await _play(tester, size: const Size(400, 860));
      await _open(tester, wide: false);

      await tester.tap(find.byTooltip('Pause').last);
      await tester.pumpAndSettle();

      final dots = _drawn(tester, under).bars;
      expect(dots, isNotEmpty);
      for (final dot in dots) {
        expect(dot.height, closeTo(dot.width, 0.01));
      }
    });

    testWidgets('the cover moves up for it, as large as it was', (
      tester,
    ) async {
      for (final size in const [Size(400, 860), phone]) {
        Future<Rect> coverWith({required bool visualizer}) async {
          await _play(tester, size: size, visualizer: visualizer);
          await _open(tester, wide: false);
          final cover = _cover(tester);
          await tester.pumpWidget(const SizedBox.shrink());
          return cover;
        }

        final plain = await coverWith(visualizer: false);
        final moved = await coverWith(visualizer: true);
        expect(moved.size, plain.size, reason: '$size');
        expect(moved.left, plain.left, reason: '$size');
        expect(moved.top, lessThan(plain.top), reason: '$size');
      }
    });

    testWidgets('on a phone too short to spare the room, nothing is drawn '
        'there and the cover is where it was', (tester) async {
      const short = Size(360, 600);
      Future<Rect> coverWith({required bool visualizer}) async {
        await _play(tester, size: short, visualizer: visualizer);
        await _open(tester, wide: false);
        final cover = _cover(tester);
        if (visualizer) expect(under, findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        return cover;
      }

      expect(
        await coverWith(visualizer: true),
        await coverWith(visualizer: false),
      );
    });

    testWidgets('moving: as ridges, is a land that fades out above the '
        'names', (tester) async {
      await _play(tester, size: const Size(400, 860), look: 'ridges');
      await _open(tester, wide: false);

      final room = tester.getRect(under);
      final cover = _cover(tester);
      final now = _drawn(tester, under);
      // What sounds now, and the ten moments after it.
      expect(now.lines, hasLength(11));
      for (final (box, _, _) in now.lines) {
        expect(box.shift(room.topLeft).bottom, greaterThan(cover.bottom));
      }
      // The nearest is drawn last, lowest and brightest.
      final nearest = now.lines.last;
      expect(nearest.$1.bottom, greaterThan(now.lines.first.$1.bottom));
      expect(nearest.$3.a, greaterThan(now.lines.first.$3.a));
    });
  });

  group('in a wide window', () {
    testWidgets('moving: bars are behind the bar along the foot, under its '
        'names', (tester) async {
      await _play(tester, size: desktop);
      final bar = _in(VisualizerPlace.bar);
      final box = tester.getRect(find.byType(NowPlayingBar).first);

      expect(tester.getRect(bar), box);
      final bars = _drawn(tester, bar).bars;
      expect(bars, isNotEmpty);
      for (final one in bars) {
        expect(one.bottom, closeTo(box.height, 1));
        expect(one.height, lessThanOrEqualTo(box.height * 0.8 + 0.01));
      }
      final names = tester.getRect(
        find.descendant(
          of: find.byType(NowPlayingBar).first,
          matching: find.textContaining('Radiohead'),
        ),
      );
      expect(
        names.bottom,
        lessThanOrEqualTo(
          box.bottom - Look.underglowHeight(VisualizerPlace.bar),
        ),
      );
    });

    testWidgets('moving: in the full player, bars have a band along the '
        'foot, each with the same height to rise through', (tester) async {
      await _play(tester, size: desktop);
      await _open(tester, wide: true);
      final wide = _in(VisualizerPlace.wide);
      final band = tester.getRect(wide);

      // Across the foot of the window.
      expect(
        (band.left, band.right, band.bottom),
        (0, desktop.width, desktop.height),
      );
      final drawn = _drawn(tester, wide);
      expect(drawn.bars.length, greaterThan(40));
      for (final bar in drawn.bars) {
        // Standing on the foot, and no higher than the band, less the
        // room for its marker: wherever across the window it is.
        expect(bar.bottom, closeTo(band.height, 1));
        expect(bar.height, lessThanOrEqualTo(band.height - 8 + 0.01));
      }
      // From edge to edge, the bass in the middle: the same either side.
      expect(drawn.bars.first.left, lessThan(20));
      expect(drawn.bars.last.right, greaterThan(desktop.width - 20));
      expect(drawn.bars.first.height, closeTo(drawn.bars.last.height, 0.01));
      // And over them, their markers, within the band too.
      final markers = drawn.filled[1].$1;
      expect(markers.length, greaterThanOrEqualTo(drawn.bars.length));
      for (final marker in markers) {
        expect(marker.height, closeTo(2.5, 0.01));
        expect(marker.top, greaterThanOrEqualTo(0));
      }
    });

    testWidgets('moving: the band is clear of the cover, the names, the '
        'lyrics and what is up next, in either look', (tester) async {
      for (final look in ['bars', 'ridges']) {
        final server = FakeServer()
          ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId])
          ..levelsOf[paranoidAndroidTrackId] = _song
          ..lyricsOf[paranoidAndroidTrackId] = {
            'lines': [
              for (var line = 0; line < 40; line++)
                {'time_ms': line * 4000, 'text': 'An invented line $line'},
            ],
            'plain': 'An invented line',
            'instrumental': false,
            'source': 'lrclib',
          };
        final app = await pumpApp(
          tester,
          desktop,
          server: server,
          motion: true,
          prepare: (app) => app.preferences.setString('visualizer_look', look),
        );
        await tapChip(tester, 'Playlists');
        await _run(tester, const Duration(milliseconds: 400));
        await tester.tap(find.text('Favorite songs'));
        await _run(tester, const Duration(milliseconds: 400));
        await tester.tap(find.text('Paranoid Android'));
        await _run(tester, const Duration(milliseconds: 200));
        app.engine.reportDuration(const Duration(minutes: 6, seconds: 24));
        app.engine.reportPosition(const Duration(seconds: 30));
        await _open(tester, wide: true);
        ProviderScope.containerOf(tester.element(find.byType(FullPlayer)))
            .read(playerShowingProvider.notifier)
            .show(PlayerShowing.queue);
        await _run(tester);
        app.engine.reportPosition(const Duration(seconds: 40));
        await _run(tester, const Duration(milliseconds: 100));

        final wide = _in(VisualizerPlace.wide);
        final band = tester.getRect(wide);
        Finder inPlayer(Finder finder) =>
            find.descendant(of: find.byType(FullPlayer), matching: finder);
        for (final (what, above) in [
          ('the cover', _cover(tester)),
          ('the names', tester.getRect(inPlayer(find.byType(LinkedText)))),
          ('the lyrics', tester.getRect(inPlayer(find.byType(LyricsView)))),
          ('what is up next', tester.getRect(inPlayer(find.byType(QueueView)))),
        ]) {
          expect(
            above.bottom,
            lessThanOrEqualTo(band.top),
            reason: '$look, $what',
          );
        }
        // And nothing of it is drawn out of the band.
        final drawn = _drawn(tester, wide);
        expect(drawn.isEmpty, isFalse, reason: look);
        for (final part in [
          for (final (parts, _) in drawn.filled) ...parts,
          for (final (box, _, _) in drawn.lines) box,
        ]) {
          expect(part.top, greaterThanOrEqualTo(-0.5), reason: look);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('moving: as ridges, the land lies in the band, the nearest '
        'ridge in front', (tester) async {
      final app = await _play(tester, size: desktop, look: 'ridges');
      await _open(tester, wide: true);
      final wide = _in(VisualizerPlace.wide);
      final band = tester.getSize(wide);
      // The engine says where it is again, as it does many times a second:
      // left unsaid for a second, playback is taken to have stopped.
      app.engine.reportPosition(const Duration(seconds: 40));
      await _run(tester, const Duration(milliseconds: 100));

      final now = _drawn(tester, wide);
      // What sounds now, and the ten moments after it.
      expect(now.lines, hasLength(11));
      for (final (box, _, _) in now.lines) {
        expect(box.top, greaterThanOrEqualTo(-0.5));
        expect(box.bottom, lessThanOrEqualTo(band.height));
      }
      expect(now.lines.last.$1.bottom, greaterThan(now.lines.first.$1.bottom));
      expect(now.lines.last.$1.width, closeTo(desktop.width, 1));
      // Coming nearer as their time comes: lower, until each has passed
      // and the one behind takes its place.
      await _run(tester, const Duration(milliseconds: 32));
      final later = _drawn(tester, wide);
      expect(later.lines[5].$1.bottom, isNot(now.lines[5].$1.bottom));
    });
  });

  group('the flash on beats', () {
    /// The light along the foot of what [visualizer] draws over the next
    /// second: one rectangle for each frame it showed in.
    Future<List<Rect>> flashes(WidgetTester tester, Finder visualizer) async {
      final lights = <Rect>[];
      for (var frame = 0; frame < 60; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        lights.addAll(_drawn(tester, visualizer).rects);
      }
      return lights;
    }

    testWidgets('moving: lights the foot of the bar, the mini player and the '
        'full player in a wide window', (tester) async {
      await _play(tester, size: desktop);
      expect(await flashes(tester, _in(VisualizerPlace.bar)), isNotEmpty);

      await _open(tester, wide: true);
      expect(await flashes(tester, _in(VisualizerPlace.wide)), isNotEmpty);
    });

    testWidgets('moving: lights the foot of the mini player', (tester) async {
      await _play(tester);
      expect(await flashes(tester, _in(VisualizerPlace.card)), isNotEmpty);
    });

    testWidgets('moving: turned off, is drawn nowhere, the bars as they '
        'were', (tester) async {
      await _play(tester, size: desktop, flash: false);
      final bar = _in(VisualizerPlace.bar);
      expect(_drawn(tester, bar).bars, isNotEmpty);
      expect(await flashes(tester, bar), isEmpty);

      await _open(tester, wide: true);
      final wide = _in(VisualizerPlace.wide);
      expect(_drawn(tester, wide).bars, isNotEmpty);
      expect(await flashes(tester, wide), isEmpty);
    });

    testWidgets('moving: turned off, is not drawn behind the mini player', (
      tester,
    ) async {
      await _play(tester, flash: false);
      final card = _in(VisualizerPlace.card);
      expect(_drawn(tester, card).bars, isNotEmpty);
      expect(await flashes(tester, card), isEmpty);
    });

    testWidgets('moving: turned off, is not drawn behind ridges either', (
      tester,
    ) async {
      await _play(tester, size: desktop, look: 'ridges', flash: false);
      final bar = _in(VisualizerPlace.bar);
      expect(_drawn(tester, bar).lines, isNotEmpty);
      expect(await flashes(tester, bar), isEmpty);
    });

    testWidgets('moving: turned off in settings, goes from the bar in view '
        'at once, and is remembered', (tester) async {
      final app = await _play(tester, size: desktop);
      // As openSettings does, without waiting for what moves to settle.
      await tester.tap(find.byTooltip('Account').first);
      await _run(tester, const Duration(milliseconds: 400));
      await tester.tap(find.text('Settings').last);
      await _run(tester, const Duration(milliseconds: 600));
      await tester.tap(
        find.descendant(
          of: find.byKey(SettingsPage.sectionsKey),
          matching: find.text('Visualizer'),
        ),
      );
      await _run(tester, const Duration(milliseconds: 300));
      final bar = _in(VisualizerPlace.bar);
      final tile = find.widgetWithText(SwitchListTile, 'Flash on beats');
      await tester.ensureVisible(tile);
      await _run(tester, const Duration(milliseconds: 400));
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      expect(await flashes(tester, bar), isNotEmpty);

      await tester.tap(tile);
      await _run(tester, const Duration(milliseconds: 100));

      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(app.preferences.getBool('visualizer_flash'), isFalse);
      expect(_drawn(tester, bar).bars, isNotEmpty);
      expect(await flashes(tester, bar), isEmpty);

      await tester.tap(tile);
      await _run(tester, const Duration(milliseconds: 100));

      expect(app.preferences.getBool('visualizer_flash'), isTrue);
      expect(await flashes(tester, bar), isNotEmpty);
    });

    testWidgets('turned off before, stays off', (tester) async {
      final app = await pumpApp(
        tester,
        desktop,
        prepare: (app) => app.preferences.setBool('visualizer_flash', false),
      );
      await openSettings(tester, section: 'Visualizer');
      final tile = find.widgetWithText(SwitchListTile, 'Flash on beats');
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(app.preferences.getBool('visualizer_flash'), isFalse);
    });
  });

  group('in settings', () {
    testWidgets('it can be turned off', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openSettings(tester, section: 'Visualizer');

      final tile = find.widgetWithText(SwitchListTile, 'Visualizer');
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);

      await tester.tap(tile);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(app.preferences.getBool('visualizer'), isFalse);
      // With nothing to choose a look for, nor a flash.
      expect(find.widgetWithText(ChoiceChip, 'Ridges'), findsNothing);
      expect(
        find.widgetWithText(SwitchListTile, 'Flash on beats'),
        findsNothing,
      );
    });

    testWidgets('its look is chosen, and remembered', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openSettings(tester, section: 'Visualizer');
      ChoiceChip chip(String label) =>
          tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label));
      await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Ridges'));
      await tester.pumpAndSettle();
      expect((chip('Bars').selected, chip('Ridges').selected), (true, false));

      await tester.tap(find.widgetWithText(ChoiceChip, 'Ridges'));
      await tester.pumpAndSettle();

      expect((chip('Bars').selected, chip('Ridges').selected), (false, true));
      expect(app.preferences.getString('visualizer_look'), 'ridges');
    });
  });
}
