// Covers at the size asked for or, where that is not to be had, another
// size of the same picture kept on the device.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/widgets/art_image.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/held_pictures.dart';

/// The pictures on screen, apart from the sidebar's, showing [bytes]: the
/// very same list of them, not only one alike.
Finder _showingThese(Uint8List bytes) => find.byElementPredicate((element) {
  final widget = element.widget;
  if (widget is! Image ||
      element.findAncestorWidgetOfExactType<Sidebar>() != null) {
    return false;
  }
  final image = widget.image;
  return image is ShrunkImage && identical(image.bytes, bytes);
});

/// The pictures on screen, apart from the sidebar's, showing a picture
/// like [bytes].
Finder _showing(Uint8List bytes) => find.byElementPredicate((element) {
  final widget = element.widget;
  if (widget is! Image ||
      element.findAncestorWidgetOfExactType<Sidebar>() != null) {
    return false;
  }
  final image = widget.image;
  return image is ShrunkImage && listEquals(image.bytes, bytes);
});

ArtCache _art(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(AdaptiveShell)))
        .read(artCacheProvider);

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

const _release = 'b1392450-e666-3926-a536-22c65f834433';

void main() {
  testWidgets('offline, a saved album shows its cover at every size', (
    tester,
  ) async {
    final online = FakeServer()
      ..pictures['album:$okComputerAlbumId'] = coverPng;
    final first = await pumpApp(tester, desktop, server: online);
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Download album'));
    await tester.pumpAndSettle();
    // A saved album keeps its cover at the size most places show it, and
    // the full player's; smaller places make do with the 500.
    expect(first.offline.keptArt, {
      'album-$okComputerAlbumId-500',
      'album-$okComputerAlbumId-1200',
    });
    await _close(tester);

    final offline = FakeServer()..unreachable = true;
    await pumpApp(
      tester,
      desktop,
      server: offline,
      prepare: (app) async {
        app.offline.documents.addAll(first.offline.documents);
        for (final entry in first.offline.audio.entries) {
          await app.offline.saveAudio(
            entry.key,
            Stream.value(entry.value),
            extension: 'flac',
          );
        }
        // Only what is kept for good: the rest is trimmed in time.
        for (final key in first.offline.keptArt) {
          await app.offline.writeArt(key, first.offline.art[key]!, kept: true);
        }
      },
    );

    // In the library's list, which asks for it small.
    expect(_showing(coverPng), findsOneWidget);
    final art = _art(tester);
    for (final size in artSizes) {
      expect(
        await art.load(const ArtSource.album(okComputerAlbumId), size),
        coverPng,
        reason: 'at $size',
      );
    }
    expect(offline.pictureRequests, isEmpty);
    await _close(tester);
  });

  testWidgets('offline, the nearest larger size stands in, or else the '
      'largest smaller', (tester) async {
    final small = Uint8List.fromList([1]);
    final middle = Uint8List.fromList([2]);
    final large = Uint8List.fromList([3]);
    await pumpApp(
      tester,
      desktop,
      server: FakeServer()..unreachable = true,
      prepare: (app) async {
        app.offline.art['album-$okComputerAlbumId-250'] = small;
        app.offline.art['album-$okComputerAlbumId-1200'] = large;
        app.offline.art['release-group-$_release-250'] = small;
        app.offline.art['release-group-$_release-500'] = middle;
      },
    );
    final art = _art(tester);

    expect(await art.load(const ArtSource.album(okComputerAlbumId), 500), [3]);
    expect(await art.load(const ArtSource.releaseGroup(_release), 1200), [2]);
    // What is had at its own size is still had at that size.
    expect(await art.load(const ArtSource.album(okComputerAlbumId), 250), [1]);
    // None of the same picture is none.
    expect(await art.load(const ArtSource.album(fixturesAlbumId), 500), isNull);
    await _close(tester);
  });

  testWidgets('online, another size stands in when the server cannot give '
      'the one asked for', (tester) async {
    final server = HeldPicturesServer()
      ..pictures['album:$okComputerAlbumId'] = coverPng
      ..failWith = 500;
    final onDevice = Uint8List.fromList(coverPng);
    await pumpApp(
      tester,
      desktop,
      server: server,
      prepare: (app) => app.offline.writeArt(
        'album-$okComputerAlbumId-500',
        onDevice,
        kept: true,
      ),
    );

    expect(_showingThese(onDevice), findsOneWidget);
    expect(
      await _art(tester).load(const ArtSource.album(okComputerAlbumId), 1200),
      same(onDevice),
    );
    await _close(tester);
  });

  testWidgets('online, another size on the device shows at once while the '
      'one asked for comes', (tester) async {
    final server = HeldPicturesServer()
      ..pictures['album:$okComputerAlbumId'] = coverPng
      ..holding = true;
    final onDevice = Uint8List.fromList(coverPng);
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      prepare: (app) => app.offline.writeArt(
        'album-$okComputerAlbumId-500',
        onDevice,
        kept: true,
      ),
    );

    // Asked for small, which is not on the device.
    expect(server.held, greaterThan(0));
    expect(app.offline.art.containsKey('album-$okComputerAlbumId-250'), false);
    expect(_showingThese(onDevice), findsOneWidget);

    server.release();
    await tester.pumpAndSettle();
    expect(_showingThese(onDevice), findsNothing);
    expect(_showing(coverPng), findsOneWidget);
    expect(server.pictureRequests, contains('album:$okComputerAlbumId@250'));
    expect(app.offline.art['album-$okComputerAlbumId-250'], coverPng);
    await _close(tester);
  });
}
