// The full player's cover, and in a window the cover blurred behind it, as
// its pictures come in: the small copy a list left first, then the large
// one, fetched once the player is open. From the player's first frame to
// the large one's, each frame draws the cover; none draws the placeholder.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/widgets/art_image.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// A cover [across] pixels wide, as a PNG.
Future<Uint8List> _cover(WidgetTester tester, int across) async =>
    (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
        ..drawColor(const Color(0xff4a2f7a), BlendMode.src)
        ..drawCircle(
          Offset(across / 2, across / 2),
          across / 4,
          Paint()..color = const Color(0xffffd98a),
        );
      final image = await recorder.endRecording().toImage(across, across);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return png!.buffer.asUint8List();
    }))!;

/// The player's large pictures of what plays: its cover, and in a window
/// the one blurred behind it.
Finder _large() => find.descendant(
  of: find.byType(FullPlayer),
  matching: find.byWidgetPredicate(
    (widget) => widget is ArtImage && widget.size >= 200,
  ),
);

/// What a picture draws in this frame: how wide the picture it draws is,
/// or `null` for the placeholder, or for nothing.
int? _drawnBy(Finder picture) {
  if (find
      .descendant(of: picture, matching: find.byType(Icon))
      .evaluate()
      .isNotEmpty) {
    return null;
  }
  final drawn = find
      .descendant(of: picture, matching: find.byType(RawImage))
      .evaluate()
      .map((element) => (element.widget as RawImage).image)
      .nonNulls;
  return drawn.isEmpty ? null : drawn.last.width;
}

/// What each of the player's large pictures draws in this frame.
List<int?> _frame() => [
  for (var i = 0; i < _large().evaluate().length; i++) _drawnBy(_large().at(i)),
];

/// Lets pictures be decoded, a frame at a time, until [done] or for
/// [frames], and gives what was drawn in each frame.
Future<List<List<int?>>> _frames(
  WidgetTester tester, {
  bool Function()? done,
  int frames = 200,
}) async {
  final seen = <List<int?>>[];
  for (var frame = 0; frame < frames; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 4)),
    );
    await tester.pump(const Duration(milliseconds: 4));
    seen.add(_frame());
    if (done != null && done()) return seen;
  }
  if (done != null) fail('It never came, in ${seen.length} frames: $seen');
  return seen;
}

/// How wide the server's copies of the cover are: the one a list asks
/// for, and the one the full player does.
const _small = 250, _full = 640;

/// Plays "Paranoid Android" from its album, the server holding back every
/// copy of its cover but the small one.
Future<TestApp> _play(WidgetTester tester, Size size) async {
  // Nothing decoded by a test before is ready for this one.
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
  final server = FakeServer()
    ..streamingAvailable = true
    ..pictures['album:$okComputerAlbumId@250'] = await _cover(tester, _small)
    ..pictures['album:$okComputerAlbumId'] = await _cover(tester, _full)
    ..holdLargePictures = Completer();
  final app = await pumpApp(tester, size, server: server);
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  // The bar's cover, or the mini player's, is drawn before anything opens.
  await _frames(tester, frames: 12);
  return app;
}

/// That each of the player's pictures, frame after [frames], draws the
/// cover, and never a copy of it less sharp than in the frame before: not
/// the placeholder for a moment, nor the small copy standing in again.
void _expectSeamless(List<List<int?>> frames, {required int pictures}) {
  for (var picture = 0; picture < pictures; picture++) {
    var sharpest = 0;
    for (final (index, frame) in frames.indexed) {
      expect(frame, hasLength(pictures), reason: 'frame $index of $frames');
      final width = frame[picture];
      expect(
        width,
        isNotNull,
        reason: 'picture $picture draws no cover in frame $index of $frames',
      );
      expect(
        width,
        greaterThanOrEqualTo(sharpest),
        reason: 'picture $picture is less sharp in frame $index of $frames',
      );
      sharpest = width!;
    }
  }
}

void main() {
  for (final (name, size, pictures) in [
    // The cover, and the cover blurred behind everything.
    ('in a window', desktop, 2),
    ('on a phone', phone, 1),
  ]) {
    testWidgets('$name, the cover is drawn from the first frame the '
        'player has, and the large one takes its place with no frame of '
        'the placeholder, or of a smaller copy, between them', (tester) async {
      final app = await _play(tester, size);
      await tester.tap(
        size == phone
            ? find.byType(NowPlayingBar)
            : find.descendant(
                of: find.byType(NowPlayingBar),
                matching: find.byTooltip('Open the player'),
              ),
      );
      while (_large().evaluate().isEmpty) {
        await tester.pump();
      }
      // The player's first frame, with what was on screen already standing
      // in, and those in which the small copy is made ready at its size.
      final frames = [_frame(), ...await _frames(tester, frames: 24)];
      await tester.pumpAndSettle();
      final soft = _frame();
      expect(soft, everyElement(_small));

      // The large one comes, to everything that waited for it at once.
      expect(
        app.server.pictureRequests.where((asked) => !asked.endsWith('@250')),
        isNotEmpty,
      );
      app.server.holdLargePictures!.complete();
      frames.addAll(
        await _frames(
          tester,
          done: () => _frame().every((width) => width == _full),
        ),
      );
      _expectSeamless(frames, pictures: pictures);
    });
  }
}
