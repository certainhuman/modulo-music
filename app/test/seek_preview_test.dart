// What the seek bar shows of a moment of the song: over the pointer, the
// time and the line of lyrics sung then, the word sung then in the accent;
// and on a phone, while a finger drags it, the line in the title's place.
// The lyrics here are invented.

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/theme/tokens.dart';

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

Future<TestGesture> _mouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(640, 100));
  addTearDown(mouse.removePointer);
  return mouse;
}

/// The colors of the words of the line [text], as drawn word by word.
List<Color?> _colors(WidgetTester tester, String text) {
  final span = tester.widget<Text>(find.text(text)).textSpan! as TextSpan;
  return [for (final word in span.children!) word.style?.color];
}

void main() {
  testWidgets('a mouse over the bar shows the time there and the line sung '
      'then, the word sung then in the accent, and leaving hides it', (
    tester,
  ) async {
    await _play(tester);
    final mouse = await _mouse(tester);

    await mouse.moveTo(
      _at(tester, _barSlider, const Duration(milliseconds: 5700)),
    );
    await tester.pumpAndSettle();
    expect(find.text('0:05'), findsOneWidget);
    expect(find.text('An invented second line'), findsOneWidget);
    expect(_colors(tester, 'An invented second line'), [
      null,
      Palette.accent,
      null,
      null,
    ]);
    // Only to look at: the slider already says the time.
    expect(
      tester.getSemantics(find.text('0:05')),
      isNot(matchesSemantics(label: '0:05')),
    );

    await mouse.moveTo(_at(tester, _barSlider, const Duration(seconds: 13)));
    await tester.pumpAndSettle();
    expect(find.text('0:13'), findsOneWidget);
    expect(find.text('An invented last line'), findsOneWidget);
    expect(find.text('An invented second line'), findsNothing);

    await mouse.moveTo(const Offset(640, 100));
    await tester.pumpAndSettle();
    expect(find.text('0:13'), findsNothing);
    expect(find.text('An invented last line'), findsNothing);
  });

  testWidgets('a click seeks to the moment shown over the pointer', (
    tester,
  ) async {
    final app = await _play(tester);
    final mouse = await _mouse(tester);
    final there = _at(tester, _barSlider, const Duration(milliseconds: 7300));
    await mouse.moveTo(there);
    await tester.pumpAndSettle();
    expect(find.text('0:07'), findsOneWidget);

    await mouse.down(there);
    await mouse.up();
    await tester.pumpAndSettle();
    final seek = app.engine.calls.lastWhere((call) => call.startsWith('seek'));
    final ms = int.parse(seek.split(' ').last);
    expect((ms - 7300).abs(), lessThan(40), reason: seek);
  });

  testWidgets('between lines it says so, and before the first, and without '
      'timed lyrics, it shows the time alone', (tester) async {
    await _play(tester);
    final mouse = await _mouse(tester);

    await mouse.moveTo(_at(tester, _barSlider, const Duration(seconds: 10)));
    await tester.pumpAndSettle();
    expect(find.text('0:10'), findsOneWidget);
    expect(find.text('♪'), findsOneWidget);

    await mouse.moveTo(
      _at(tester, _barSlider, const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    expect(find.text('0:00'), findsOneWidget);
    expect(find.text('An invented first line'), findsNothing);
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
    await tester.pumpAndSettle();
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
    await tester.pumpAndSettle();

    final line = find.text('An invented second line');
    // In the lyrics beside the cover, and over the pointer.
    expect(line, findsNWidgets(2));
    final scales = [
      for (final element in line.evaluate())
        MediaQuery.textScalerOf(element).scale(10),
    ];
    expect(scales, contains(13));
  });

  testWidgets('on a phone, dragging puts the line sung where the finger is '
      'in the title\'s place, and letting go brings the title back', (
    tester,
  ) async {
    final app = await _play(tester, size: phone);
    await tester.tap(find.byType(NowPlayingBar));
    await tester.pumpAndSettle();
    final player = find.byType(FullPlayer);
    final slider = _slider(player);
    expect(
      find.descendant(of: player, matching: find.text('Paranoid Android')),
      findsOneWidget,
    );

    final finger = await tester.startGesture(
      _at(tester, slider, const Duration(seconds: 1)),
    );
    for (final step in [2000, 3500, 5700]) {
      await finger.moveTo(_at(tester, slider, Duration(milliseconds: step)));
      await tester.pump();
    }
    expect(
      find.descendant(
        of: player,
        matching: find.text('An invented second line'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: player, matching: find.text('Paranoid Android')),
      findsNothing,
    );
    // Not over the finger.
    expect(find.text('0:05'), findsOneWidget);

    await finger.up();
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: player, matching: find.text('Paranoid Android')),
      findsOneWidget,
    );
    expect(find.text('An invented second line'), findsNothing);
    expect(app.engine.calls.last, startsWith('seek 5'));
  });
}
