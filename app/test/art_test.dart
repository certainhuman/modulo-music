// Covers: from the server, kept on the device, shown wherever an album is.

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
  var image = widget.image;
  // Decoded at the size it is shown.
  if (image is ResizeImage) image = image.imageProvider;
  return image is MemoryImage && listEquals(image.bytes, bytes);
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
}
