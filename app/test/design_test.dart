// The look shared by every screen: the theme, covers' colours, track rows,
// covers that play, and the pages of albums and playlists.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// A PNG [width] across, three quarters [main] and the rest [other].
Future<Uint8List> _picture(Color main, Color other, {int width = 40}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final size = width.toDouble();
  canvas
    ..drawRect(Rect.fromLTWH(0, 0, size, size), Paint()..color = main)
    ..drawRect(
      Rect.fromLTWH(0, size * 0.75, size, size * 0.25),
      Paint()..color = other,
    );
  final image = await recorder.endRecording().toImage(width, width);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return png!.buffer.asUint8List();
}

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(TrackRow));

/// How visible the heart in the row showing [title] is.
double _heartOpacity(WidgetTester tester, String title) => tester
    .widget<AnimatedOpacity>(
      find
          .ancestor(
            of: find.descendant(
              of: _row(title),
              matching: find.byTooltip('Add to favourites'),
            ),
            matching: find.byType(AnimatedOpacity),
          )
          .first,
    )
    .opacity;

Future<TestGesture> _mouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  return mouse;
}

Future<void> _open(WidgetTester tester, String album) async {
  await tester.tap(find.text(album));
  await tester.pumpAndSettle();
}

/// The grey a lone row is shown on by [_pumpLoneRow].
const _tile = Color(0xFF404040);

/// A row for the track playing, or being readied if [busy], on its own:
/// its cover is plain white, and it is on [_tile], so wherever the mark on
/// the cover misses it shows, as white or as a darkened tile.
Future<void> _pumpLoneRow(WidgetTester tester, {bool busy = false}) async {
  final theme = moduloTheme();
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        // The placeholder a cover is until its picture comes, all white.
        theme: theme.copyWith(
          colorScheme: theme.colorScheme.copyWith(
            surfaceContainerHighest: const Color(0xFFFFFFFF),
            onSurfaceVariant: const Color(0xFFFFFFFF),
          ),
        ),
        home: Center(
          child: RepaintBoundary(
            child: Material(
              color: _tile,
              child: SizedBox(
                width: 600,
                child: TrackRow(
                  title: 'Airbag',
                  leading: const TrackCover(null),
                  current: true,
                  playing: true,
                  busy: busy,
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  // Not settled: the bars and the spinner go on moving.
  await tester.pump();
}

/// Where, near its corners, the mark on the lone row's cover does not sit
/// on the cover: a pixel left white, or the tile darkened round it.
Future<List<String>> _markMisses(WidgetTester tester) async {
  const scale = 4.0;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byType(RepaintBoundary).first,
  );
  final origin = boundary.localToGlobal(Offset.zero);
  final cover = tester.getRect(find.byType(ArtImage)).shift(-origin);
  final pixels = (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: scale);
    try {
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return (rgba!, image.width);
    } finally {
      image.dispose();
    }
  }))!;
  int greyAt(Offset at) {
    final (rgba, width) = pixels;
    final i = ((at.dy * scale).floor() * width + (at.dx * scale).floor()) * 4;
    final (r, g, b) = (
      rgba.getUint8(i),
      rgba.getUint8(i + 1),
      rgba.getUint8(i + 2),
    );
    return (r + g + b) ~/ 3;
  }

  final tile = greyAt(cover.centerLeft - const Offset(4, 0));
  expect(tile, closeTo((_tile.r * 255).round(), 2), reason: 'the tile');
  final misses = <String>[];
  // The bars and the spinner are in the middle; the corners are clear.
  const corner = 8.0;
  const step = 1 / scale;
  for (final (name, point, inward) in [
    ('top left', cover.topLeft, const Offset(1, 1)),
    ('top right', cover.topRight, const Offset(-1, 1)),
    ('bottom left', cover.bottomLeft, const Offset(1, -1)),
    ('bottom right', cover.bottomRight, const Offset(-1, -1)),
  ]) {
    Offset inside(double x, double y) =>
        point + Offset(x * inward.dx, y * inward.dy);
    for (var y = step / 2; y < corner; y += step) {
      for (var x = step / 2; x < corner; x += step) {
        final grey = greyAt(inside(x, y));
        // White dimmed by the mark is 102; the tile, 64; their blend at
        // the cover's edge, between. Undimmed white is 255.
        if (grey > 160) misses.add('$name: white at ($x, $y), $grey');
      }
    }
    // The very corner is outside the cover's rounding: the tile, as is.
    final outside = greyAt(inside(step / 2, step / 2));
    if ((outside - tile).abs() > 2) {
      misses.add('$name: the tile is $outside past the corner, not $tile');
    }
  }
  return misses;
}

void main() {
  testWidgets('the app is dark, whatever the system prefers, and in Figtree', (
    tester,
  ) async {
    await pumpApp(tester, desktop);

    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.dark);
    final theme = Theme.of(tester.element(find.byType(CoverTile).first));
    expect(theme.brightness, Brightness.dark);
    expect(theme.textTheme.bodyMedium?.fontFamily, 'Figtree');
    expect(theme.textTheme.displayLarge?.fontFamily, 'Figtree');
  });

  group('cover colours', () {
    test('are those of most of the picture, dark and light', () async {
      const red = Color(0xFFC62828);
      final png = await _picture(red, const Color(0xFF1565C0));

      final main = Color(await mainColorOf(png));
      final colors = ArtColors.from(main.toARGB32());

      // Mostly red, so red it is.
      expect(main.r, greaterThan(main.b));
      expect(colors.tint.r, greaterThan(colors.tint.b));
      // Dark enough behind light text, light enough under dark text.
      expect(colors.tint.computeLuminance(), lessThan(0.08));
      expect(colors.accent.computeLuminance(), greaterThan(0.35));
    });

    test('are worked out once, and kept on the device', () async {
      final store = MemoryOfflineStore();
      store.art['album-$okComputerAlbumId-250'] = await _picture(
        const Color(0xFF2E7D32),
        const Color(0xFF000000),
      );
      final container = ProviderContainer(
        overrides: [offlineStoreProvider.overrideWithValue(store)],
      );
      addTearDown(container.dispose);
      const cover = ArtSource.album(okComputerAlbumId);

      final colors = await container
          .read(artColorCacheProvider)
          .colorsOf(cover);
      expect(colors, isNotNull);
      expect(colors!.tint.g, greaterThan(colors.tint.r));
      // Saved once the work is done.
      await Future<void>.delayed(Duration.zero);
      expect(store.documents['art-colors']?.keys, [
        'album-$okComputerAlbumId-250',
      ]);

      // Next time, from the device: the picture is not needed again.
      store.art.clear();
      final again = ProviderContainer(
        overrides: [offlineStoreProvider.overrideWithValue(store)],
      );
      addTearDown(again.dispose);
      expect(await again.read(artColorCacheProvider).colorsOf(cover), colors);
    });

    test('and what is kept of pictures goes when signing out', () async {
      final server = FakeServer();
      final store = MemoryOfflineStore();
      final serverUrl = Uri.parse('http://server.test:4650');
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          serverUrlProvider.overrideWithBuild((ref, notifier) => serverUrl),
          httpClientProvider.overrideWithValue(server.client),
          offlineStoreProvider.overrideWithValue(store),
          tokenStoreProvider.overrideWithValue(
            MemoryTokenStore({serverUrl: FakeServer.adminToken}),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(sessionProvider, (_, _) {});
      await container.read(sessionProvider.future);
      for (final name in ['first', 'second']) {
        server.pictures['artist:$name'] = Uint8List.fromList([1]);
        server.pictureCredits['artist:$name'] = 'Photo by $name';
      }
      store.art['album-first-250'] = await _picture(
        const Color(0xFF2E7D32),
        const Color(0xFF000000),
      );
      final art = container.read(artCacheProvider);
      final colors = container.read(artColorCacheProvider);

      expect(await art.credit(const ArtSource.artist('first'), 250), isNotNull);
      await colors.colorsOf(const ArtSource.album('first'));
      await Future<void>.delayed(Duration.zero);
      expect(store.documents['art-credits']?.keys, ['artist-first-250']);
      expect(store.documents['art-colors']?.keys, ['album-first-250']);

      final session = container.read(sessionProvider.notifier);
      await session.signOut();
      expect(store.documents, isNot(contains('art-credits')));
      expect(store.documents, isNot(contains('art-colors')));
      await session.signIn(
        username: 'admin',
        password: FakeServer.adminPassword,
      );

      // What is kept from now on is what was had since, not before.
      store.art['album-second-250'] = await _picture(
        const Color(0xFFC62828),
        const Color(0xFF000000),
      );
      expect(
        await art.credit(const ArtSource.artist('second'), 250),
        isNotNull,
      );
      await colors.colorsOf(const ArtSource.album('second'));
      await Future<void>.delayed(Duration.zero);
      expect(store.documents['art-credits']?.keys, ['artist-second-250']);
      expect(store.documents['art-colors']?.keys, ['album-second-250']);
    });

    test('are none for something with no picture', () async {
      final container = ProviderContainer(
        overrides: [
          offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
        ],
      );
      addTearDown(container.dispose);
      // Not on the device, and with no server to ask.
      container.read(onlineProvider.notifier).set(online: false);

      expect(
        await container
            .read(artColorCacheProvider)
            .colorsOf(const ArtSource.album('no-such-album')),
        isNull,
      );
    });
  });

  group('track rows', () {
    testWidgets('keep a heart out of the way until pointed at', (tester) async {
      final server = FakeServer()..favourites.add(airbagTrackId);
      await pumpApp(tester, desktop, server: server);
      await _open(tester, 'OK Computer');

      // A favourite's heart always shows; another's waits.
      expect(
        find.descendant(
          of: _row('Airbag'),
          matching: find.byTooltip('Remove from favourites'),
        ),
        findsOneWidget,
      );
      expect(_heartOpacity(tester, 'Paranoid Android'), 0);

      final mouse = await _mouse(tester);
      await mouse.moveTo(tester.getCenter(_row('Paranoid Android')));
      await tester.pumpAndSettle();
      expect(_heartOpacity(tester, 'Paranoid Android'), 1);
    });

    testWidgets('show every heart on a phone, with nothing to point', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await _open(tester, 'OK Computer');
      await scrollTo(tester, find.text('Paranoid Android'));

      expect(_heartOpacity(tester, 'Paranoid Android'), 1);
    });

    testWidgets('open their menu on a right click and a long press, even '
        'without audio', (tester) async {
      await pumpApp(tester, desktop);
      await _open(tester, 'OK Computer');

      await tester.tap(_row('Airbag'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text('Play next'), findsOneWidget);
      expect(find.text('Go to artist'), findsOneWidget);
      // On the album's own page, going to it is no use.
      expect(find.text('Go to album'), findsNothing);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      await tester.longPress(_row('Airbag'));
      await tester.pumpAndSettle();
      expect(find.text('Add to queue'), findsOneWidget);
    });

    // Once rounded apart from the cover, and more, the mark let the cover's
    // corners show round its own; the spinner's was square, over the tile.
    for (final busy in [false, true]) {
      testWidgets('mark the cover of the track '
          '${busy ? 'being readied' : 'playing'} exactly over it', (
        tester,
      ) async {
        await _pumpLoneRow(tester, busy: busy);

        expect(find.byType(CoverMark), findsOneWidget);
        final cover = tester.getRect(find.byType(ArtImage));
        expect(cover.size, const Size.square(TrackCover.size));
        expect(tester.getRect(find.byType(CoverMark)), cover);
        expect(await _markMisses(tester), isEmpty);
      });
    }
  });

  testWidgets('a cover plays its album from the button that comes up on it', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    final cover = find.widgetWithText(CoverTile, 'OK Computer');
    final play = find.byTooltip('Play OK Computer');

    // Out of sight, and out of reach, until pointed at.
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.ancestor(of: play, matching: find.byType(AnimatedOpacity)),
          )
          .opacity,
      0,
    );
    final mouse = await _mouse(tester);
    await mouse.moveTo(tester.getCenter(cover));
    await tester.pumpAndSettle();
    await tester.tap(play);
    await tester.pumpAndSettle();

    expect(app.engine.queue, isNotEmpty);
    expect(find.text('Nothing playing'), findsNothing);
    // Played where it is, without opening it.
    expect(find.byTooltip('Back'), findsNothing);
  });

  testWidgets(
    "an album's name shows in the bar once its header has scrolled away",
    (tester) async {
      await pumpApp(tester, desktop);
      await _open(tester, 'OK Computer');
      final inBar = find.descendant(
        of: find.byType(PageTopBar),
        matching: find.text('OK Computer'),
      );

      expect(inHeader('OK Computer'), findsOneWidget);
      expect(inBar, findsNothing);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(inBar, findsOneWidget);
    },
  );

  testWidgets('favourite songs have a page of their own, in warm colours', (
    tester,
  ) async {
    final server = FakeServer()..favourites.add(karmaPoliceTrackId);
    await pumpApp(tester, desktop, server: server);
    await tester.tap(chip('Playlists'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Favourite songs'));
    await tester.pumpAndSettle();

    expect(find.byType(CollectionHeader), findsOneWidget);
    expect(inHeader('1 track'), findsOneWidget);
    expect(find.byTooltip('Play favourite songs'), findsOneWidget);
    expect(find.text('Karma Police'), findsOneWidget);
  });
}
