// Covers: from the server, kept on the device, shown wherever an album is.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/widgets/art_image.dart';

import 'package:modulo/shell/sidebar.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// "OK Computer", by its release group.
const _okComputerMusicbrainzId = 'b1392450-e666-3926-a536-22c65f834433';

/// Whether [element] is in the sidebar's list of the library, which shows
/// the covers of everything in it.
bool _inSidebar(Element element) =>
    element.findAncestorWidgetOfExactType<Sidebar>() != null;

/// The pictures on screen showing [bytes], apart from the sidebar's.
Finder _showing(Uint8List bytes) => find.byElementPredicate((element) {
  final widget = element.widget;
  if (widget is! Image || _inSidebar(element)) return false;
  final image = widget.image;
  return image is ShrunkImage && listEquals(image.bytes, bytes);
});

/// What the pictures on screen are of, apart from the sidebar's, leaving
/// out empty places.
List<ArtSource> _sources(WidgetTester tester) => [
  for (final element in find.byType(ArtImage).evaluate())
    if (!_inSidebar(element)) ?(element.widget as ArtImage).source,
];

FakeServer _withCovers() => FakeServer()
  ..pictures['album:$okComputerAlbumId'] = coverPng
  ..pictures['release-group:$_okComputerMusicbrainzId'] = coverPng;

void main() {
  testWidgets('the library shows album covers, kept on the device', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop, server: _withCovers());

    expect(_sources(tester), [
      const ArtSource.album(fixturesAlbumId),
      const ArtSource.album(okComputerAlbumId),
    ]);
    expect(_showing(coverPng), findsOneWidget);
    // Small, as a row needs.
    expect(app.server.pictureRequests, [
      'album:$fixturesAlbumId@250',
      'album:$okComputerAlbumId@250',
    ]);
    expect(app.offline.art['album-$okComputerAlbumId-250'], coverPng);
  });

  testWidgets('an album without a cover is not asked about again', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop, server: _withCovers());
    await tester.tap(find.text('Fixtures'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(
      app.server.pictureRequests.where(
        (asked) => asked == 'album:$fixturesAlbumId@250',
      ),
      hasLength(1),
    );
  });

  testWidgets('offline, covers come from the device', (tester) async {
    final first = await pumpApp(tester, desktop, server: _withCovers());
    // Saved on the device, so it is listed offline.
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Download album'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    final offline = FakeServer()..unreachable = true;
    await pumpApp(
      tester,
      desktop,
      server: offline,
      prepare: (app) async {
        app.offline.documents.addAll(first.offline.documents);
        app.offline.art.addAll(first.offline.art);
        for (final entry in first.offline.audio.entries) {
          await app.offline.saveAudio(
            entry.key,
            Stream.value(entry.value),
            extension: 'flac',
          );
        }
      },
    );

    expect(_sources(tester), [const ArtSource.album(okComputerAlbumId)]);
    expect(_showing(coverPng), findsOneWidget);
    expect(offline.pictureRequests, isEmpty);
  });

  testWidgets('an album shows its cover large', (tester) async {
    await pumpApp(tester, desktop, server: _withCovers());

    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();

    final cover = tester.widget<ArtImage>(
      find.byWidgetPredicate(
        (widget) => widget is ArtImage && widget.size >= 112,
      ),
    );
    expect(cover.source, const ArtSource.album(okComputerAlbumId));
    expect(_showing(coverPng), findsOneWidget);
  });

  testWidgets('search results show their albums covers', (tester) async {
    final app = await pumpApp(tester, desktop, server: _withCovers());
    await tester.tap(inNavigation('Search'));
    await tester.pumpAndSettle();
    await tester.tap(chip('Albums'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'radiohead');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(
      _sources(tester),
      contains(const ArtSource.releaseGroup(_okComputerMusicbrainzId)),
    );
    expect(
      _sources(tester),
      contains(const ArtSource.releaseGroup(pabloHoneyMusicbrainzId)),
    );
    expect(_showing(coverPng), findsOneWidget);
    expect(
      app.server.pictureRequests,
      contains('release-group:$pabloHoneyMusicbrainzId@250'),
    );
  });

  testWidgets('the player shows the cover of what is playing', (tester) async {
    await pumpApp(tester, desktop, server: _withCovers());
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Paranoid Android'));
    await tester.pumpAndSettle();

    final inBar = _sources(tester)
        .where((source) => source == const ArtSource.album(okComputerAlbumId));
    // The album's own, and the player's.
    expect(inBar, hasLength(2));
  });

  testWidgets('saving an album keeps its cover for good', (tester) async {
    final app = await pumpApp(tester, desktop, server: _withCovers());
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Download album'));
    await tester.pumpAndSettle();

    expect(app.offline.keptArt, contains('album-$okComputerAlbumId-500'));
  });

  testWidgets('a cover shown small keeps its fine lines', (tester) async {
    // Wide, as a video's thumbnail is: white, with a black line one pixel
    // wide every seven, which shrunk to a tenth is an even gray. Sampled
    // rather than averaged, it is stripes of black and white.
    const width = 640, height = 360, every = 7;
    final shrunk = (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)
        ..drawColor(const Color(0xffffffff), BlendMode.src);
      for (var x = 0; x < width; x += every) {
        canvas.drawRect(
          Rect.fromLTWH(x.toDouble(), 0, 1, height.toDouble()),
          Paint()..color = const Color(0xff000000),
        );
      }
      final drawn = await recorder.endRecording().toImage(width, height);
      final png = await drawn.toByteData(format: ui.ImageByteFormat.png);
      final loaded = Completer<ui.Image>();
      ShrunkImage(png!.buffer.asUint8List(), 36)
          .resolve(ImageConfiguration.empty)
          .addListener(
            ImageStreamListener(
              (info, _) => loaded.complete(info.image),
              onError: loaded.completeError,
            ),
          );
      final image = await loaded.future;
      // Drawn as a browser draws it, with no mipmaps to fall back on.
      final shown = ui.PictureRecorder();
      ui.Canvas(shown).drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        const Rect.fromLTWH(0, 0, 64, 36),
        Paint()..filterQuality = FilterQuality.low,
      );
      final onScreen = await shown.endRecording().toImage(64, 36);
      return (image, (await onScreen.toByteData())!);
    }))!;
    final (image, pixels) = shrunk;

    // Covering the square it is shown in, and no more than twice that.
    expect(image.width, inInclusiveRange(64, 128));
    expect(image.height, inInclusiveRange(36, 72));
    final reds = [
      for (var i = 0; i < pixels.lengthInBytes; i += 4) pixels.getUint8(i),
    ];
    final gray = 255 * (every - 1) / every;
    expect(reds, everyElement(closeTo(gray, 32)));
  });
}
