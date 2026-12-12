// A picture on screen, as another copy of it comes in: sharper, as the
// full player's cover is once it is fetched, or at another size. The one
// drawn stays until the next is ready to draw, with no frame of the
// placeholder between them.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/widgets/art_image.dart';

const _album = ArtSource.album('an-album');
const _other = ArtSource.album('another-album');

/// Pictures as a test hands them over: what is in memory, and what was
/// asked for and has not come yet.
class _HeldArt implements ArtCache {
  final _known = <String, Uint8List?>{};
  final _asked = <String, Completer<Uint8List?>>{};

  /// Puts [bytes] in memory, and gives them to whatever waits for them.
  void arrive(ArtSource source, int size, Uint8List? bytes) {
    _known[source.key(size)] = bytes;
    _asked.remove(source.key(size))?.complete(bytes);
  }

  bool waitedFor(ArtSource source, int size) =>
      _asked.containsKey(source.key(size));

  @override
  ({Uint8List? bytes})? peek(ArtSource source, int size) {
    final key = source.key(size);
    return _known.containsKey(key) ? (bytes: _known[key]) : null;
  }

  @override
  Future<Uint8List?> load(ArtSource source, int size) {
    final known = peek(source, size);
    if (known != null) return SynchronousFuture(known.bytes);
    return (_asked[source.key(size)] ??= Completer()).future;
  }

  /// Another size in memory, larger first, as the app's cache has it.
  @override
  Uint8List? peekOtherSize(ArtSource source, int size) {
    for (final other in [
      ...artSizes.where((other) => other > size),
      ...artSizes.reversed.where((other) => other < size),
    ]) {
      if (peek(source, other)?.bytes case final bytes?) return bytes;
    }
    return null;
  }

  /// None from the device while one is asked for: each test hands over
  /// what it asks for.

  @override
  Future<Uint8List?>? standIn(ArtSource source, int size) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A square picture [across] pixels wide, of one [color], as a PNG.
Future<Uint8List> _png(WidgetTester tester, int across, Color color) async =>
    (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(color, BlendMode.src);
      final image = await recorder.endRecording().toImage(across, across);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return png!.buffer.asUint8List();
    }))!;

Future<void> _show(
  WidgetTester tester,
  _HeldArt art, {
  required ArtSource source,
  required double size,
}) => tester.pumpWidget(
  ProviderScope(
    overrides: [artCacheProvider.overrideWithValue(art)],
    child: MaterialApp(
      home: Center(
        child: ArtImage(source: source, size: size, icon: Icons.music_note),
      ),
    ),
  ),
);

/// The picture drawn, or `null` where there is none on screen.
ui.Image? _drawn(WidgetTester tester) {
  final pictures = find.byType(RawImage).evaluate();
  return pictures.isEmpty ? null : (pictures.single.widget as RawImage).image;
}

final _placeholder = find.byIcon(Icons.music_note);

/// Lets frames pass, pictures being decoded meanwhile, until [done], and
/// gives what was drawn in each: the picture, or `null` for a frame with
/// the placeholder or nothing.
Future<List<ui.Image?>> _framesUntil(
  WidgetTester tester,
  bool Function() done,
) async {
  final frames = <ui.Image?>[];
  for (var frame = 0; frame < 200; frame++) {
    await tester.pump(const Duration(milliseconds: 4));
    frames.add(_placeholder.evaluate().isEmpty ? _drawn(tester) : null);
    if (done()) return frames;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  fail('It never came: ${frames.length} frames passed');
}

void main() {
  setUp(() {
    // Nothing decoded by a test before is ready for this one.
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  testWidgets('a sharper copy takes the place of the one standing in for '
      'it, with no frame of the placeholder between them', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final small = await _png(tester, 250, const Color(0xff336699));
    final large = await _png(tester, 1200, const Color(0xff336699));
    final art = _HeldArt()..arrive(_album, 250, small);

    // The cover of the full player: wanted at its largest, with the small
    // copy a list left in memory standing in for it.
    await _show(tester, art, source: _album, size: 600);
    expect(art.waitedFor(_album, 1200), isTrue);
    await _framesUntil(tester, () => _drawn(tester) != null);
    final soft = _drawn(tester)!;
    expect(soft.width, 250);
    expect(_placeholder, findsNothing);

    // The large one comes. Decoding it takes frames, each of which still
    // draws the one before.
    art.arrive(_album, 1200, large);
    final frames = await _framesUntil(
      tester,
      () => (_drawn(tester)?.width ?? 0) > soft.width,
    );
    expect(frames, hasLength(greaterThan(1)));
    expect(frames, everyElement(isNotNull));
    expect(frames.last!.width, greaterThan(soft.width));
    expect(_placeholder, findsNothing);
  });

  testWidgets('a picture decoded once nothing wants it any more is let '
      'go, as when memory runs short meanwhile', (tester) async {
    final cover = await _png(tester, 500, const Color(0xff993366));
    final stream = ShrunkImage(cover, 100).resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((_, _) {});
    stream
      ..addListener(listener)
      ..removeListener(listener);
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    // The cache lets go of it after a frame, before it is decoded.
    tester.binding.scheduleFrame();
    await tester.pump();
    // Its decoding goes on, a step at a time, between frames.
    for (var step = 0; step < 20; step++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('shown at another size, it is drawn as it was until it is '
      'ready at that size', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cover = await _png(tester, 500, const Color(0xff993366));
    final art = _HeldArt()..arrive(_album, 500, cover);

    await _show(tester, art, source: _album, size: 300);
    await _framesUntil(tester, () => _drawn(tester) != null);
    final before = _drawn(tester)!;

    // As a window dragged wider has it.
    await _show(tester, art, source: _album, size: 420);
    await tester.pump();
    expect(_placeholder, findsNothing);
    expect(_drawn(tester), isNotNull);
    expect(before.debugDisposed, isFalse);
  });

  testWidgets('another picture known already takes its place the same way, '
      'and one not known yet leaves the placeholder', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final one = await _png(tester, 250, const Color(0xff336699));
    final two = await _png(tester, 300, const Color(0xff669933));
    final art = _HeldArt()
      ..arrive(_album, 250, one)
      ..arrive(_other, 250, two);

    await _show(tester, art, source: _album, size: 200);
    await _framesUntil(tester, () => _drawn(tester) != null);
    expect(_drawn(tester)!.width, 250);

    // The next track's cover, in memory: this one until that is decoded.
    await _show(tester, art, source: _other, size: 200);
    final frames = await _framesUntil(
      tester,
      () => _drawn(tester)?.width == 300,
    );
    expect(frames, everyElement(isNotNull));

    // One there is nothing of yet: nothing of the one before is left.
    await _show(
      tester,
      art,
      source: const ArtSource.album('unknown'),
      size: 200,
    );
    await tester.pump();
    expect(_placeholder, findsOneWidget);
    expect(_drawn(tester), isNull);
  });

  testWidgets('the first time, the placeholder is there until the picture '
      'is ready', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cover = await _png(tester, 250, const Color(0xff336699));
    final art = _HeldArt()..arrive(_album, 250, cover);

    await _show(tester, art, source: _album, size: 200);
    expect(_placeholder, findsOneWidget);
    await _framesUntil(tester, () => _drawn(tester) != null);
    expect(_placeholder, findsNothing);
  });
}
