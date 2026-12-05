// What the seek bar shows of a moment of the song: over the pointer, the
// time and the line of lyrics being sung then; and on a phone, while a
// finger drags it, the lyrics in the cover's place, following the finger,
// unless that is turned off in Settings.
// The lyrics here are invented.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/seek_bar.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

const _length = Duration(seconds: 20);

const _timed = {
  'lines': [
    {'time_ms': 1000, 'text': 'An invented first line'},
    {
      'time_ms': 5000,
      'text': 'An invented second line',
      'words': [
        {'time_ms': 5000, 'text': 'An '},
        {'time_ms': 5600, 'text': 'invented '},
        {'time_ms': 6000, 'text': 'second '},
        {'time_ms': 6400, 'text': 'line'},
      ],
    },
    {'time_ms': 9000, 'text': ''},
    {'time_ms': 12000, 'text': 'An invented last line'},
  ],
  'plain':
      'An invented first line\nAn invented second line\n\n'
      'An invented last line',
  'instrumental': false,
  'source': 'lrclib',
};

/// Plays "Paranoid Android", 20 seconds long and a second in.
Future<TestApp> _play(
  WidgetTester tester, {
  Size size = desktop,
  Map<String, dynamic>? lyrics = _timed,
}) async {
  final server = FakeServer();
  if (lyrics != null) server.lyricsOf[paranoidAndroidTrackId] = lyrics;
  final app = await pumpApp(tester, size, server: server);
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  app.engine.reportDuration(_length);
  app.engine.reportPosition(const Duration(seconds: 1));
  await tester.pumpAndSettle();
  return app;
}

/// The seek bar's slider under [under].
Finder _slider(Finder under) => find.descendant(
  of: find.descendant(of: under, matching: find.byType(SeekBar)),
  matching: find.byType(Slider),
);

Finder get _barSlider => _slider(find.byType(NowPlayingBar).first);

/// Where on [slider]'s track [at] is: its track runs as far in from each
/// end as the theme's thumb overlay is round.
Offset _at(WidgetTester tester, Finder slider, Duration at) {
  final box = tester.getRect(slider);
  const inset = 14.0;
  return Offset(
    box.left +
        inset +
        (box.width - 2 * inset) * at.inMilliseconds / _length.inMilliseconds,
    box.center.dy,
  );
}

/// Lets a mouse rest where it is long enough for the preview to show.
Future<void> _rest(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pumpAndSettle();
}

Future<TestGesture> _mouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(640, 100));
  addTearDown(mouse.removePointer);
  return mouse;
}

/// Drags [slider] with a finger through [steps], in milliseconds of the
/// song, and holds it at the last.
Future<TestGesture> _drag(
  WidgetTester tester,
  Finder slider,
  List<int> steps,
) async {
  final finger = await tester.startGesture(
    _at(tester, slider, const Duration(seconds: 1)),
  );
  for (final step in steps) {
    await finger.moveTo(_at(tester, slider, Duration(milliseconds: step)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
  return finger;
}

/// The line the lyrics show as being sung, if any.
String? _sung(WidgetTester tester) {
  for (final style in tester.widgetList<AnimatedDefaultTextStyle>(
    find.descendant(
      of: find.byType(LyricsView),
      matching: find.byType(AnimatedDefaultTextStyle),
    ),
  )) {
    if (style.style.fontWeight == FontWeight.w800) {
      final text = find.descendant(
        of: find.byWidget(style),
        matching: find.byType(Text),
      );
      return tester.widget<Text>(text.first).data ??
          tester.widget<Text>(text.first).textSpan?.toPlainText();
    }
  }
  return null;
}

void main() {
  testWidgets('a mouse over the bar shows the time there and the line sung '
      'then, and leaving hides it', (tester) async {
    await _play(tester);
    final mouse = await _mouse(tester);

    await mouse.moveTo(
      _at(tester, _barSlider, const Duration(milliseconds: 5700)),
    );
    await _rest(tester);
    expect(find.text('0:05'), findsOneWidget);
    expect(find.text('An invented second line'), findsOneWidget);
    // The line as it is, no word picked out.
    expect(
      tester.widget<Text>(find.text('An invented second line')).data,
      'An invented second line',
    );
    // Only to look at: the slider already says the time.
    expect(
      tester.getSemantics(find.text('0:05')),
      isNot(matchesSemantics(label: '0:05')),
    );

    await mouse.moveTo(_at(tester, _barSlider, const Duration(seconds: 13)));
    await _rest(tester);
    expect(find.text('0:13'), findsOneWidget);
    expect(find.text('An invented last line'), findsOneWidget);
    expect(find.text('An invented second line'), findsNothing);

    await mouse.moveTo(const Offset(640, 100));
    await _rest(tester);
    expect(find.text('0:13'), findsNothing);
    expect(find.text('An invented last line'), findsNothing);
  });

  testWidgets('it waits for the mouse to rest before showing, then follows '
      'it until it leaves', (tester) async {
    await _play(tester);
    final mouse = await _mouse(tester);
    // Passing over the bar shows nothing.
    for (final ms in [2000, 6000, 10000, 14000]) {
      await mouse.moveTo(_at(tester, _barSlider, Duration(milliseconds: ms)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('0:14'), findsNothing);
    expect(find.text('An invented last line'), findsNothing);

    // Resting, it shows.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('0:14'), findsOneWidget);
    expect(find.text('An invented last line'), findsOneWidget);

    // Moving on, it follows at once.
    await mouse.moveTo(
      _at(tester, _barSlider, const Duration(milliseconds: 5700)),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('An invented second line'), findsOneWidget);

    // Off the bar and back, it waits again.
    await mouse.moveTo(const Offset(640, 100));
    await tester.pumpAndSettle();
    await mouse.moveTo(
      _at(tester, _barSlider, const Duration(milliseconds: 5700)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('An invented second line'), findsNothing);
    await _rest(tester);
    expect(find.text('An invented second line'), findsOneWidget);
  });

  testWidgets('a click seeks to the moment shown over the pointer', (
    tester,
  ) async {
    final app = await _play(tester);
    final mouse = await _mouse(tester);
    final there = _at(tester, _barSlider, const Duration(milliseconds: 7300));
    await mouse.moveTo(there);
    await _rest(tester);
    expect(find.text('0:07'), findsOneWidget);

    await mouse.down(there);
    await mouse.up();
    await tester.pumpAndSettle();
    final seek = app.engine.calls.lastWhere((call) => call.startsWith('seek'));
    final ms = int.parse(seek.split(' ').last);
    expect((ms - 7300).abs(), lessThan(40), reason: seek);
  });

  testWidgets('where no line is being sung, the time alone: before the '
      'first, between lines, at a pause and after the last', (tester) async {
    await _play(tester);
    final mouse = await _mouse(tester);
    Future<void> at(int ms, String time) async {
      await mouse.moveTo(_at(tester, _barSlider, Duration(milliseconds: ms)));
      await _rest(tester);
      expect(find.text(time), findsOneWidget, reason: '$ms ms');
      expect(find.textContaining('An invented'), findsNothing, reason: '$ms');
      expect(find.text('♪'), findsNothing, reason: '$ms ms');
    }

    await at(300, '0:00');
    // The first line has been sung by now, its four words long since.
    await at(4500, '0:04');
    await at(10000, '0:10');
    await at(17000, '0:17');

    // While the last is being sung, it is shown.
    await mouse.moveTo(_at(tester, _barSlider, const Duration(seconds: 13)));
    await _rest(tester);
    expect(find.text('An invented last line'), findsOneWidget);
  });

  testWidgets('without timed lyrics, the time alone', (tester) async {
    await _play(
      tester,
      lyrics: {
        'lines': null,
        'plain': 'Invented words\nWithout times',
        'instrumental': false,
        'source': 'tags',
      },
    );
    final mouse = await _mouse(tester);
    await mouse.moveTo(_at(tester, _barSlider, const Duration(seconds: 6)));
    await _rest(tester);
    expect(find.text('0:06'), findsOneWidget);
    expect(find.textContaining('Invented'), findsNothing);
  });

  testWidgets('dragged with a mouse, it shows where the bar is dragged to', (
    tester,
  ) async {
    final app = await _play(tester);
    final mouse = await _mouse(tester);
    final from = _at(tester, _barSlider, const Duration(seconds: 2));
    await mouse.moveTo(from);
    await mouse.down(from);
    await tester.pump();
    for (final step in [6, 10, 13]) {
      await mouse.moveTo(_at(tester, _barSlider, Duration(seconds: step)));
      await tester.pump();
    }
    // As the elapsed time beside the bar says too.
    expect(find.text('0:13'), findsNWidgets(2));
    expect(find.text('An invented last line'), findsOneWidget);

    await mouse.up();
    await tester.pumpAndSettle();
    expect(app.engine.calls.last, startsWith('seek 13'));
  });

  testWidgets('in the theater it is set large, as the theater is', (
    tester,
  ) async {
    await _play(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar).first,
        matching: find.byTooltip('Open the player'),
      ),
    );
    await tester.pumpAndSettle();
    final mouse = await _mouse(tester);
    await mouse.moveTo(
      _at(
        tester,
        _slider(find.byType(FullPlayer)),
        const Duration(milliseconds: 5700),
      ),
    );
    await _rest(tester);

    final line = find.text('An invented second line');
    // In the lyrics beside the cover, and over the pointer.
    expect(line, findsNWidgets(2));
    final scales = [
      for (final element in line.evaluate())
        MediaQuery.textScalerOf(element).scale(10),
    ];
    expect(scales, contains(13));
  });

  testWidgets("on a phone, dragging brings the lyrics into the cover's "
      'place, following the finger, and letting go brings the cover back', (
    tester,
  ) async {
    final app = await _play(tester, size: phone);
    await tester.tap(find.byType(NowPlayingBar));
    await tester.pumpAndSettle();
    final player = find.byType(FullPlayer);
    final lyrics = find.descendant(
      of: player,
      matching: find.byType(LyricsView),
    );
    final slider = _slider(player);
    expect(lyrics, findsNothing);

    final finger = await _drag(tester, slider, [2000, 3500, 5700]);
    expect(lyrics, findsOneWidget);
    expect(_sung(tester), 'An invented second line');
    // The title stays the title, and the time is not under the finger.
    expect(
      find.descendant(of: player, matching: find.text('Paranoid Android')),
      findsOneWidget,
    );
    expect(find.text('0:05'), findsOneWidget);

    // Between lines, none is sung.
    await finger.moveTo(
      _at(tester, slider, const Duration(milliseconds: 8000)),
    );
    await tester.pumpAndSettle();
    expect(_sung(tester), isNull);

    await finger.up();
    await tester.pumpAndSettle();
    expect(lyrics, findsNothing);
    expect(app.engine.calls.last, startsWith('seek 8'));
  });

  testWidgets('on a phone, the lyrics stay away while dragging when the '
      'setting is off, and for a song without timed lyrics', (tester) async {
    await _play(
      tester,
      size: phone,
      lyrics: {
        'lines': null,
        'plain': 'Invented words\nWithout times',
        'instrumental': false,
        'source': 'tags',
      },
    );
    await tester.tap(find.byType(NowPlayingBar));
    await tester.pumpAndSettle();
    final player = find.byType(FullPlayer);
    final lyrics = find.descendant(
      of: player,
      matching: find.byType(LyricsView),
    );
    final finger = await _drag(tester, _slider(player), [2000, 5700]);
    expect(lyrics, findsNothing);
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('on a phone, Settings has it, on unless turned off', (
    tester,
  ) async {
    final app = await pumpApp(tester, phone, start: Destination.home);
    await openSettings(tester);
    final tile = find.widgetWithText(SwitchListTile, 'Lyrics while seeking');
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    expect(app.preferences.getBool('seek_lyrics'), isFalse);
  });

  testWidgets('on a phone, turned off, the cover stays while dragging', (
    tester,
  ) async {
    await _play(tester, size: phone);
    await ProviderScope.containerOf(tester.element(find.byType(ModuloApp)))
        .read(seekLyricsProvider.notifier)
        .set(false);
    await tester.tap(find.byType(NowPlayingBar));
    await tester.pumpAndSettle();
    final player = find.byType(FullPlayer);
    final finger = await _drag(tester, _slider(player), [2000, 5700]);
    expect(
      find.descendant(of: player, matching: find.byType(LyricsView)),
      findsNothing,
    );
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('in a wide window there is no such setting', (tester) async {
    await pumpApp(tester, desktop);
    await openSettings(tester);
    expect(find.text('Lyrics while seeking'), findsNothing);
  });
}
