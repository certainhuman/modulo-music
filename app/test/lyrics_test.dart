// Lyrics in the full player: timed lines that follow the song and play
// from where they are tapped, words alone, none, and an instrumental; kept
// with a downloaded album, and shown offline. The lyrics here are invented.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

const _timed = {
  'lines': [
    {'time_ms': 1000, 'text': 'An invented first line'},
    {'time_ms': 5000, 'text': 'An invented second line'},
    {'time_ms': 9000, 'text': ''},
    {'time_ms': 12000, 'text': 'An invented last line'},
  ],
  'plain':
      'An invented first line\nAn invented second line\n\n'
      'An invented last line',
  'instrumental': false,
  'source': 'lrclib',
};

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

/// Plays "Paranoid Android" and opens the lyrics in the full player: beside
/// its cover in a wide window, and a press away on a phone.
Future<TestApp> _showLyrics(
  WidgetTester tester, {
  Map<String, dynamic>? lyrics,
  Size size = desktop,
}) async {
  final server = FakeServer();
  if (lyrics != null) server.lyricsOf[paranoidAndroidTrackId] = lyrics;
  final app = await pumpApp(tester, size, server: server);
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  if (size == desktop) {
    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byTooltip('Open the player'),
      ),
    );
  } else {
    await tester.tap(find.byType(NowPlayingBar));
  }
  await tester.pumpAndSettle();
  if (size == desktop) return app;
  await tester.tap(
    orPlayerIcon(
      'Lyrics',
      find.descendant(
        of: find.byType(FullPlayer),
        matching: find.text('Lyrics'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return app;
}

/// Whether [text] is shown as the line being sung.
bool _sung(WidgetTester tester, String text) =>
    tester
        .widget<AnimatedDefaultTextStyle>(
          find
              .ancestor(
                of: find.text(text),
                matching: find.byType(AnimatedDefaultTextStyle),
              )
              .first,
        )
        .style
        .fontWeight ==
    FontWeight.w800;

void main() {
  testWidgets('timed lyrics follow the song, and play from a line tapped', (
    tester,
  ) async {
    final app = await _showLyrics(tester, lyrics: _timed);
    expect(app.server.lyricsRequests, [paranoidAndroidTrackId]);
    expect(find.text('An invented first line'), findsOneWidget);
    // A pause between lines.
    expect(find.text('♪'), findsOneWidget);
    expect(find.text('Lyrics from LRCLIB'), findsOneWidget);
    expect(_sung(tester, 'An invented first line'), isFalse);

    app.engine.reportPosition(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(_sung(tester, 'An invented second line'), isTrue);
    expect(_sung(tester, 'An invented first line'), isFalse);

    await tester.tap(find.text('An invented last line'));
    await tester.pumpAndSettle();
    expect(app.engine.calls, contains('seek 12000'));
    expect(_sung(tester, 'An invented last line'), isTrue);
  });

  testWidgets('words alone are shown as they are', (tester) async {
    await _showLyrics(
      tester,
      lyrics: {
        'lines': null,
        'plain': 'Invented words\nWithout times',
        'instrumental': false,
        'source': 'tags',
      },
    );

    expect(find.text('Invented words\nWithout times'), findsOneWidget);
    expect(find.text('Lyrics from the song\'s file'), findsOneWidget);
  });

  testWidgets('a song without lyrics, or without words, says so', (
    tester,
  ) async {
    await _showLyrics(tester, size: phone);
    expect(find.text('No lyrics for this song'), findsOneWidget);
  });

  testWidgets('an instrumental says so', (tester) async {
    await _showLyrics(
      tester,
      size: phone,
      lyrics: {
        'lines': null,
        'plain': null,
        'instrumental': true,
        'source': 'lrclib',
      },
    );
    expect(find.text('Instrumental'), findsOneWidget);
  });

  testWidgets('in a wide window, a song without them has the cover in their '
      'place, and their button says why', (tester) async {
    await _showLyrics(tester);
    expect(find.byType(LyricsView), findsNothing);
    final button = find.descendant(
      of: find.byType(FullPlayer),
      matching: find.byTooltip('No lyrics for this song'),
    );
    expect(button, findsOneWidget);
    // Nothing to turn on.
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(of: button, matching: find.byType(IconButton)),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('in a wide window, an instrumental says so on their button', (
    tester,
  ) async {
    await _showLyrics(
      tester,
      lyrics: {
        'lines': null,
        'plain': null,
        'instrumental': true,
        'source': 'lrclib',
      },
    );
    expect(find.byType(LyricsView), findsNothing);
    expect(find.byTooltip('Instrumental'), findsOneWidget);
  });

  testWidgets('lyrics seen once show offline', (tester) async {
    final app = await _showLyrics(tester, lyrics: _timed);
    expect(app.offline.documents['lyrics-$paranoidAndroidTrackId'], isNotNull);

    _container(tester).read(onlineProvider.notifier).set(online: false);
    _container(tester).invalidate(lyricsProvider);
    await tester.pumpAndSettle();

    expect(find.text('An invented first line'), findsOneWidget);
  });

  for (final size in [desktop, phone]) {
    testWidgets('offline, lyrics never seen need the server, '
        '${size == desktop ? 'in a wide window' : 'on a phone'}', (
      tester,
    ) async {
      final server = FakeServer()..unreachable = false;
      await pumpApp(tester, size, server: server);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      server.unreachable = true;
      _container(tester).read(onlineProvider.notifier).set(online: false);
      await tester.pumpAndSettle();
      if (size == desktop) {
        await tester.tap(find.byTooltip('Open the player'));
        await tester.pumpAndSettle();
        // Their button says so, with the cover in their place.
        expect(find.byType(LyricsView), findsNothing);
        expect(find.byTooltip('Lyrics need the server'), findsOneWidget);
        return;
      }
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      await tester.tap(
        orPlayerIcon(
          'Lyrics',
          find.descendant(
            of: find.byType(FullPlayer),
            matching: find.text('Lyrics'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Lyrics need the server'), findsOneWidget);
    });
  }

  testWidgets('a downloaded album keeps its lyrics', (tester) async {
    final server = FakeServer()..lyricsOf[paranoidAndroidTrackId] = _timed;
    final app = await pumpApp(tester, desktop, server: server);
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Download album'));
    await tester.pumpAndSettle();

    expect(server.lyricsRequests, hasLength(12));
    expect(app.offline.documents['lyrics-$paranoidAndroidTrackId'], isNotNull);
    // That a track has none is kept too.
    expect(app.offline.documents['lyrics-$airbagTrackId'], {'none': true});
  });

  testWidgets('on a phone, the lyrics are a tab of the full player', (
    tester,
  ) async {
    await _showLyrics(tester, lyrics: _timed, size: phone);

    expect(tester.takeException(), isNull);
    expect(find.text('An invented first line'), findsOneWidget);
  });
}
