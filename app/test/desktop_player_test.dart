// The full player in a wide window. It is a stage over the player bar,
// which stays where it is, every control in its place: the cover with the
// track's names, the lyrics, and a panel with what is up next, side by
// side, turned on and off by the bar's own buttons and by L, Q and D. One
// step on, by the bar's first button or F, is the theater: only the cover
// and the lyrics, larger, with one line of controls that comes with the
// pointer and goes when it rests. Where the window can, F11 has the theater
// over the whole screen.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/desktop_player.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/player_stage.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/widgets/art_image.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/window_runner.dart';

const _timed = {
  'lines': [
    {'time_ms': 1000, 'text': 'An invented first line'},
    {'time_ms': 5000, 'text': 'An invented second line'},
    {'time_ms': 12000, 'text': 'An invented last line'},
  ],
  'plain':
      'An invented first line\nAn invented second line\n'
      'An invented last line',
  'instrumental': false,
  'source': 'lrclib',
};

Finder _inPlayer(Finder finder) =>
    find.descendant(of: find.byType(FullPlayer), matching: finder);

/// In the player bar under the player, which is the only one until the
/// player opens over it.
Finder _inBar(Finder finder) =>
    find.descendant(of: find.byType(NowPlayingBar).first, matching: finder);

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

/// Plays "Paranoid Android" from its album, with the rest of it up next,
/// and with lyrics unless [lyrics] is `null`.
Future<TestApp> _play(
  WidgetTester tester, {
  Size size = desktop,
  Map<String, dynamic>? lyrics = _timed,
  bool motion = false,
  WindowState? window,
}) async {
  final server = FakeServer()..streamingAvailable = true;
  if (lyrics != null) server.lyricsOf[paranoidAndroidTrackId] = lyrics;
  final app = await pumpApp(
    tester,
    size,
    server: server,
    motion: motion,
    window: window,
  );
  await tester.tap(find.text('OK Computer'));
  await (motion ? _run(tester) : tester.pumpAndSettle());
  await tester.tap(find.text('Paranoid Android'));
  await (motion ? _run(tester) : tester.pumpAndSettle());
  app.engine.reportDuration(const Duration(minutes: 6, seconds: 24));
  app.engine.reportPosition(const Duration(seconds: 22));
  await (motion ? _run(tester) : tester.pumpAndSettle());
  return app;
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(_inBar(find.byTooltip('Open the player')));
  await tester.pumpAndSettle();
}

/// Lets [time] pass a frame at a time, as music plays and things move.
Future<void> _run(
  WidgetTester tester, [
  Duration time = const Duration(seconds: 1),
]) async {
  const frame = Duration(milliseconds: 16);
  for (var passed = Duration.zero; passed < time; passed += frame) {
    await tester.pump(frame);
  }
}

/// Where the player's cover is drawn: the largest picture in it, apart
/// from the one blurred behind it.
Rect _cover(WidgetTester tester) {
  final covers = _inPlayer(find.byType(ArtImage)).evaluate().where(
    (cover) => find
        .ancestor(
          of: find.byWidget(cover.widget),
          matching: find.byType(ImageFiltered),
        )
        .evaluate()
        .isEmpty,
  );
  final big = covers.reduce(
    (one, other) =>
        (one.widget as ArtImage).size >= (other.widget as ArtImage).size
        ? one
        : other,
  );
  return tester.getRect(find.byWidget(big.widget));
}

/// How large the line of the lyrics saying [text] is set.
double _lineHeight(WidgetTester tester, String text) =>
    tester.getSize(_inPlayer(find.text(text))).height;

/// The bar's controls that the player's own bar has too, by what each says
/// when pointed at.
const _shared = [
  'Shuffle',
  'Previous',
  'Pause',
  'Next',
  'Repeat: off',
  'Devices',
  'Mute',
];

void main() {
  group('the stage', () {
    testWidgets('opens over the player bar, whose controls stay where they '
        'are', (tester) async {
      await _play(tester);
      final before = {
        for (final control in _shared)
          control: tester.getRect(_inBar(find.byTooltip(control))),
      };
      final seek = tester.getRect(_inBar(find.byType(SeekBar)));
      final volume = tester.getRect(_inBar(find.byType(Slider)).last);
      // The buttons for the panels, and the one that opens the player.
      final panels = [
        for (final panel in ['Now playing view', 'Lyrics', 'Up next'])
          tester.getRect(_inBar(find.byTooltip(panel))),
      ];
      final opens = tester.getRect(
        _inBar(find.byTooltip('Full-screen player')),
      );

      await _open(tester);
      for (final control in _shared) {
        expect(
          tester.getRect(_inPlayer(find.byTooltip(control))),
          before[control],
          reason: control,
        );
      }
      expect(tester.getRect(_inPlayer(find.byType(SeekBar))), seek);
      expect(tester.getRect(_inPlayer(find.byType(Slider)).last), volume);
      // In the panels' buttons' places, the ones for the player's own; and
      // where it was opened from, what closes it.
      for (final (index, own) in ['Theater', 'Lyrics', 'Up next'].indexed) {
        expect(
          tester.getRect(_inPlayer(find.byTooltip(own))),
          panels[index],
          reason: own,
        );
      }
      expect(
        tester.getRect(_inPlayer(find.byTooltip('Collapse the player'))),
        opens,
      );

      await tester.tap(_inPlayer(find.byTooltip('Collapse the player')));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('has the cover with its names, the lyrics and what is up '
        'next side by side', (tester) async {
      await _play(tester);
      await _open(tester);

      final cover = _cover(tester);
      final names = tester.getRect(_inPlayer(find.text('Paranoid Android')));
      final lyrics = tester.getRect(_inPlayer(find.byType(LyricsView)));
      final queue = tester.getRect(_inPlayer(find.byType(QueueView)));
      final bar = tester.getRect(_inPlayer(find.byType(NowPlayingBar)));
      expect(names.top, greaterThan(cover.bottom));
      expect(names.left, cover.left);
      expect(lyrics.left, greaterThan(cover.right));
      expect(queue.left, greaterThan(lyrics.right));
      for (final part in [cover, names, lyrics, queue]) {
        expect(part.bottom, lessThanOrEqualTo(bar.top));
      }
      // No tabs: all of it at once.
      expect(_inPlayer(find.byType(TabBar)), findsNothing);
      expect(_inPlayer(find.text('An invented first line')), findsOneWidget);
      expect(
        _inPlayer(find.text('Subterranean Homesick Alien')),
        findsOneWidget,
      );
      // The names once, under the cover: where the bar had them, it says
      // where the music is from.
      expect(_inPlayer(find.text('Paranoid Android')), findsOneWidget);
      final from = tester.getRect(_inPlayer(find.text('PLAYING FROM ALBUM')));
      expect(bar.contains(from.center), isTrue);
      expect(_inPlayer(find.text('OK Computer')), findsWidgets);
      // Its buttons say what shows.
      for (final lit in ['Lyrics', 'Up next']) {
        expect(
          tester
              .widget<IconButton>(
                find.ancestor(
                  of: _inPlayer(find.byTooltip(lit)),
                  matching: find.byType(IconButton),
                ),
              )
              .isSelected,
          isTrue,
          reason: lit,
        );
      }
    });

    testWidgets("the bar's buttons turn the lyrics and what is up next off "
        'and on, which is remembered', (tester) async {
      final app = await _play(tester);
      await _open(tester);
      final both = _cover(tester);

      await tester.tap(_inPlayer(find.byTooltip('Up next')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsNothing);
      expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
      // The cover and the lyrics have its room.
      expect(_cover(tester).center.dx, greaterThan(both.center.dx));

      await tester.tap(_inPlayer(find.byTooltip('Lyrics')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(LyricsView)), findsNothing);
      // The cover alone, in the middle, as large as there is room for.
      final alone = _cover(tester);
      expect(alone.center.dx, closeTo(desktop.width / 2, 0.5));
      expect(alone.width, greaterThan(both.width));
      expect(app.preferences.getBool('player_lyrics'), isFalse);
      expect(app.preferences.getBool('player_queue'), isFalse);

      // As it was left, when it opens again.
      await tester.tap(find.byTooltip('Close the player'));
      await tester.pumpAndSettle();
      await _open(tester);
      expect(_inPlayer(find.byType(LyricsView)), findsNothing);
      expect(_inPlayer(find.byType(QueueView)), findsNothing);

      await tester.tap(_inPlayer(find.byTooltip('Lyrics')));
      await tester.tap(_inPlayer(find.byTooltip('Up next')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
      expect(_inPlayer(find.byType(QueueView)), findsOneWidget);
      expect(_cover(tester), both);
    });

    testWidgets('the devices and the listen party take the panel, and give '
        'it back', (tester) async {
      await _play(tester);
      await _open(tester);
      final panel = tester.getRect(_inPlayer(find.byType(QueueView)));

      await tester.tap(_inPlayer(find.byTooltip('Devices')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsNothing);
      expect(tester.getRect(_inPlayer(find.byType(DevicesList))), panel);
      expect(_inPlayer(find.text('Devices')), findsOneWidget);
      // The lyrics stay beside the cover.
      expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);

      await tester.tap(_inPlayer(find.byTooltip('Listen party')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(DevicesList)), findsNothing);
      expect(tester.getRect(_inPlayer(find.byType(PartyList))), panel);

      await tester.tap(_inPlayer(find.byTooltip('Listen party')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(PartyList)), findsNothing);
      expect(tester.getRect(_inPlayer(find.byType(QueueView))), panel);

      // With what is up next turned off, they have the panel to themselves
      // and leave nothing behind.
      await tester.tap(_inPlayer(find.byTooltip('Up next')));
      await tester.pumpAndSettle();
      await tester.tap(_inPlayer(find.byTooltip('Devices')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(DevicesList)), findsOneWidget);
      await tester.tap(_inPlayer(find.byTooltip('Devices')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(DevicesList)), findsNothing);
      expect(_inPlayer(find.byType(QueueView)), findsNothing);
    });

    testWidgets('a song with no lyrics has the cover in the middle of the '
        'room beside the panel', (tester) async {
      await _play(tester, lyrics: null);
      await _open(tester);

      expect(_inPlayer(find.byType(LyricsView)), findsNothing);
      final cover = _cover(tester);
      final queue = tester.getRect(_inPlayer(find.byType(QueueView)));
      expect(cover.center.dx, closeTo(queue.left / 2, 8));
      expect(cover.right, lessThan(queue.left));
    });

    testWidgets('L, Q and D turn the lyrics, what is up next and the devices '
        'off and on, but not while a field is typed in', (tester) async {
      await _play(tester);
      await _open(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(LyricsView)), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(DevicesList)), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(DevicesList)), findsNothing);

      // In the party's field, they are letters of its code.
      await tester.tap(_inPlayer(find.byTooltip('Listen party')));
      await tester.pumpAndSettle();
      await tester.tap(_inPlayer(find.byType(TextField)));
      await tester.pumpAndSettle();
      for (final key in [
        LogicalKeyboardKey.keyL,
        LogicalKeyboardKey.keyQ,
        LogicalKeyboardKey.keyD,
        LogicalKeyboardKey.keyF,
      ]) {
        await tester.sendKeyEvent(key);
      }
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(PartyList)), findsOneWidget);
      expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
      expect(_inPlayer(find.byType(NowPlayingBar)), findsOneWidget);
    });

    testWidgets('the arrows go along the song and change how loud it is', (
      tester,
    ) async {
      final app = await _play(tester);
      await _open(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(app.engine.calls, contains('seek 27000'));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(app.engine.calls.last, startsWith('seek '));

      expect(app.engine.volume, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(app.engine.volume, closeTo(0.9, 0.001));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(app.engine.volume, closeTo(0.95, 0.001));

      // With Ctrl they are the app's: the next track.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.text('Subterranean Homesick Alien')), findsWidgets);
      expect(_inPlayer(find.text('Paranoid Android')), findsNothing);
    });

    testWidgets('in a window too narrow for all three, the panel has the '
        "lyrics' room", (tester) async {
      await _play(tester, size: const Size(1000, 700));
      await _open(tester);
      expect(_inPlayer(find.byType(QueueView)), findsOneWidget);
      expect(_inPlayer(find.byType(LyricsView)), findsNothing);

      await tester.tap(_inPlayer(find.byTooltip('Up next')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsNothing);
      expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
      expect(
        tester.getRect(_inPlayer(find.byType(LyricsView))).left,
        greaterThan(_cover(tester).right),
      );
    });

    testWidgets('moving: nothing in the bar moves as it opens, and where '
        'the cover and names were it comes to say where the music is from', (
      tester,
    ) async {
      await _play(tester, motion: true);
      final pause = tester.getRect(_inBar(find.byTooltip('Pause')));
      final seek = tester.getRect(_inBar(find.byType(SeekBar)));

      await tester.tap(_inBar(find.byTooltip('Open the player')));
      double from() => tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: _inPlayer(find.text('PLAYING FROM ALBUM')),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      // The frame it is asked for in, and then it is there.
      await tester.pump(const Duration(milliseconds: 16));
      var faint = false;
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getRect(_inPlayer(find.byTooltip('Pause'))), pause);
        expect(tester.getRect(_inPlayer(find.byType(SeekBar))), seek);
        // The controls are whole from the first frame: nothing over them
        // fades them in.
        expect(
          find.ancestor(
            of: _inPlayer(find.byTooltip('Pause')),
            matching: find.byWidgetPredicate(
              (widget) =>
                  (widget is Opacity && widget.opacity < 1) ||
                  (widget is FadeTransition && widget.opacity.value < 1),
            ),
          ),
          findsNothing,
        );
        if (from() < 1) faint = true;
      }
      expect(faint, isTrue);
      expect(from(), 1);
    });
  });

  group('the theater', () {
    testWidgets("the bar's first button goes on to it, and Esc back: the bar "
        'and the panel go, and the cover and the lyrics grow', (tester) async {
      await _play(tester);
      await _open(tester);
      final stage = _cover(tester);
      final line = _lineHeight(tester, 'An invented first line');

      await tester.tap(_inPlayer(find.byTooltip('Theater')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(NowPlayingBar)), findsNothing);
      expect(_inPlayer(find.byType(QueueView)), findsNothing);
      expect(_cover(tester).width, greaterThan(stage.width));
      expect(_lineHeight(tester, 'An invented first line'), greaterThan(line));
      // What is done with the track is in its line of controls there.
      expect(_inPlayer(find.byTooltip('More')), findsNothing);
      expect(_inPlayer(find.byTooltip('Pause')), findsOneWidget);
      expect(_inPlayer(find.byTooltip('Leave the theater')), findsOneWidget);

      // Esc is back on the stage, as it was; and then out of the player.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(_inPlayer(find.byType(NowPlayingBar)), findsOneWidget);
      expect(_inPlayer(find.byType(QueueView)), findsOneWidget);
      expect(_cover(tester), stage);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('F goes on to it and back, and its own button back', (
      tester,
    ) async {
      await _play(tester);
      await _open(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(NowPlayingBar)), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(NowPlayingBar)), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      await tester.tap(_inPlayer(find.byTooltip('Leave the theater')));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(NowPlayingBar)), findsOneWidget);
      expect(_inPlayer(find.byTooltip('Theater')), findsOneWidget);
    });

    testWidgets('its controls come with the pointer and go when it rests, '
        'the pointer and the window\'s buttons with them', (tester) async {
      await _play(tester, window: const WindowState());
      await _open(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(600, 300));
      addTearDown(mouse.removePointer);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();

      final leave = _inPlayer(find.byTooltip('Leave the theater'));
      MouseCursor pointer() => tester
          .widget<MouseRegion>(
            _inPlayer(
              find.byWidgetPredicate(
                (widget) => widget is MouseRegion && widget.onHover != null,
              ),
            ).first,
          )
          .cursor;
      double windowButtons() => tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: find.byTooltip('Minimize'),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity;
      // There as it comes, with nothing yet at rest.
      expect(leave.hitTestable(), findsOneWidget);
      expect(pointer(), MouseCursor.defer);
      expect(windowButtons(), 1);
      expect(_container(tester).read(windowButtonsAwayProvider), isFalse);

      await tester.pump(DesktopPlayer.restAfter);
      await tester.pumpAndSettle();
      expect(leave.hitTestable(), findsNothing);
      expect(pointer(), SystemMouseCursors.none);
      expect(windowButtons(), 0);
      // At rest: how far the song is, and what plays next.
      expect(
        _inPlayer(
          find.textContaining(
            'Subterranean Homesick Alien',
            findRichText: true,
          ),
        ),
        findsOneWidget,
      );
      // Still there for the keyboard, and to be told of.
      expect(leave, findsOneWidget);

      await mouse.moveTo(const Offset(640, 320));
      await tester.pumpAndSettle();
      expect(leave.hitTestable(), findsOneWidget);
      expect(pointer(), MouseCursor.defer);
      expect(windowButtons(), 1);

      // On them, they stay however long.
      await mouse.moveTo(tester.getCenter(_inPlayer(find.byTooltip('Pause'))));
      await tester.pump(DesktopPlayer.restAfter * 3);
      await tester.pumpAndSettle();
      expect(leave.hitTestable(), findsOneWidget);
      // And go once it has left them and rested.
      await mouse.moveTo(const Offset(640, 320));
      await tester.pump(DesktopPlayer.restAfter);
      await tester.pumpAndSettle();
      expect(leave.hitTestable(), findsNothing);

      // Back on the stage, the window's buttons are back with it.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(windowButtons(), 1);
      expect(pointer(), MouseCursor.defer);
    });

    testWidgets('the keyboard brings its controls back, and keeps them while '
        'it is in them', (tester) async {
      await _play(tester);
      await _open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      await tester.pump(DesktopPlayer.restAfter);
      await tester.pumpAndSettle();
      final leave = _inPlayer(find.byTooltip('Leave the theater'));
      expect(leave.hitTestable(), findsNothing);

      // Any key, for where its focus goes to be seen; and they go again
      // with the focus elsewhere.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(leave.hitTestable(), findsOneWidget);
      await tester.pump(DesktopPlayer.restAfter);
      await tester.pumpAndSettle();
      expect(leave.hitTestable(), findsNothing);

      // Tab on, as far as the controls: there they stay.
      bool inControls() =>
          primaryFocus?.context
              ?.findAncestorWidgetOfExactType<TransportControls>() !=
          null;
      for (var presses = 0; presses < 60 && !inControls(); presses++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      expect(inControls(), isTrue);
      expect(leave.hitTestable(), findsOneWidget);
      await tester.pump(DesktopPlayer.restAfter * 2);
      await tester.pumpAndSettle();
      expect(leave.hitTestable(), findsOneWidget);
    });

    testWidgets('Q has what is up next beside the lyrics there for as long '
        'as it is asked for, and the stage is as it was left', (tester) async {
      await _play(tester);
      await _open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.pumpAndSettle();
      final queue = tester.getRect(_inPlayer(find.byType(QueueView)));
      final lyrics = tester.getRect(_inPlayer(find.byType(LyricsView)));
      expect(queue.left, greaterThan(lyrics.right));
      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsOneWidget);
    });

    testWidgets('a song with no lyrics has its cover and names in the middle', (
      tester,
    ) async {
      await _play(tester, lyrics: null);
      await _open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();

      final cover = _cover(tester);
      expect(cover.center.dx, closeTo(desktop.width / 2, 0.5));
      expect(
        tester.getCenter(_inPlayer(find.text('Paranoid Android'))).dx,
        closeTo(desktop.width / 2, 0.5),
      );
    });

    testWidgets('moving: the cover and the lyrics grow into it in one '
        'movement, and back', (tester) async {
      await _play(tester, motion: true);
      await tester.tap(_inBar(find.byTooltip('Open the player')));
      await _run(tester);
      final stage = _cover(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await _run(tester, const Duration(milliseconds: 160));
      final onTheWay = _cover(tester);
      // The bar is on its way out, and no longer to be pressed.
      expect(_inPlayer(find.byType(NowPlayingBar)), findsOneWidget);
      expect(
        _inPlayer(find.byTooltip('Collapse the player')).hitTestable(),
        findsNothing,
      );
      await _run(tester, const Duration(milliseconds: 500));
      final theater = _cover(tester);
      expect(theater.width, greaterThan(stage.width));
      expect(onTheWay.width, inExclusiveRange(stage.width, theater.width));
      expect(_inPlayer(find.byType(NowPlayingBar)), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _run(tester, const Duration(milliseconds: 160));
      expect(
        _cover(tester).width,
        inExclusiveRange(stage.width, theater.width),
      );
      await _run(tester, const Duration(milliseconds: 500));
      expect(_cover(tester), stage);
    });
  });

  group('over the whole screen', () {
    bool inTheater() =>
        _inPlayer(find.byType(NowPlayingBar)).evaluate().isEmpty;

    testWidgets('F11 has the theater there from the stage, and brings the '
        'window back with the theater still in it', (tester) async {
      final runner = FakeWindowRunner(tester);
      await _play(tester, window: windowThatCanCoverTheScreen);
      await _open(tester);
      expect(find.byType(CaptionButtons), findsOneWidget);

      // Held, it is pressed once.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.f11);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.f11);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.f11);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.calls, ['setFullscreen']);
      expect(runner.fullscreen, isTrue);
      expect(inTheater(), isTrue);
      expect(_inPlayer(find.byTooltip('Leave the theater')), findsOneWidget);
      // The window's buttons are gone with its frame.
      expect(find.byType(CaptionButtons), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.calls, ['setFullscreen', 'setFullscreen']);
      expect(runner.fullscreen, isFalse);
      expect(inTheater(), isTrue);
      expect(find.byType(CaptionButtons), findsOneWidget);

      // From the theater, it stays there.
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isTrue);
      expect(inTheater(), isTrue);
    });

    testWidgets('Esc brings the window back, then leaves the theater, then '
        'the player', (tester) async {
      final runner = FakeWindowRunner(tester);
      await _play(tester, window: windowThatCanCoverTheScreen);
      await _open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isFalse);
      expect(inTheater(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(inTheater(), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
      expect(runner.calls, ['setFullscreen', 'setFullscreen']);
    });

    testWidgets('leaving the theater, by F or its own button, brings the '
        'window back too', (tester) async {
      final runner = FakeWindowRunner(tester);
      await _play(tester, window: windowThatCanCoverTheScreen);
      await _open(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isFalse);
      expect(inTheater(), isFalse);
      expect(find.byType(CaptionButtons), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isTrue);
      await tester.tap(_inPlayer(find.byTooltip('Leave the theater')));
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isFalse);
      expect(inTheater(), isFalse);
      // Left without it, the window is not asked for anything.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      expect(runner.calls, List.filled(4, 'setFullscreen'));
    });

    testWidgets('closing the player brings the window back, before the '
        'player has gone', (tester) async {
      final runner = FakeWindowRunner(tester);
      await _play(tester, window: windowThatCanCoverTheScreen, motion: true);
      await tester.tap(_inBar(find.byTooltip('Open the player')));
      await _run(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await _run(tester);
      expect(runner.fullscreen, isTrue);

      await tester.tap(_inPlayer(find.byTooltip('Close the player')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(runner.fullscreen, isFalse);
      await _run(tester);
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.byType(CaptionButtons), findsOneWidget);
      expect(runner.calls, ['setFullscreen', 'setFullscreen']);
    });

    testWidgets('with nothing left to play, the window is back as well', (
      tester,
    ) async {
      final runner = FakeWindowRunner(tester);
      await _play(tester, window: windowThatCanCoverTheScreen);
      await _open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isTrue);

      await _container(tester).read(playbackProvider.notifier).stop();
      await tester.pumpAndSettle();
      expect(find.byType(DesktopPlayer), findsNothing);
      expect(runner.fullscreen, isFalse);
      expect(find.byType(CaptionButtons), findsOneWidget);
    });

    testWidgets('F11 does nothing where the window cannot: elsewhere than '
        'on Windows, or with a runner built before it could', (tester) async {
      for (final window in [null, const WindowState()]) {
        final runner = FakeWindowRunner(tester);
        await _play(tester, window: window);
        await _open(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.f11);
        await tester.pumpAndSettle();
        expect(runner.calls, isEmpty);
        expect(inTheater(), isFalse);
        // Nor is it asked for anything on the way out.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(FullPlayer), findsNothing);
        expect(runner.calls, isEmpty);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('there and back keeps the semantics tree whole', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      FakeWindowRunner(tester);
      await _play(tester, window: windowThatCanCoverTheScreen);
      await _open(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      Future<void> pointAt(Finder what) async {
        await mouse.moveTo(tester.getCenter(what));
        // Long enough for what is said of it to come up.
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      }

      await pointAt(find.byTooltip('Minimize'));
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      await pointAt(_inPlayer(find.byTooltip('Leave the theater')));
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      await pointAt(find.byTooltip('Close'));
      await pointAt(_inPlayer(find.byTooltip('Pause')));
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      await pointAt(find.byTooltip('Maximize'));
      semantics.dispose();
    });
  });

  testWidgets('pointing at things on the stage and in the theater keeps the '
      'semantics tree whole', (tester) async {
    final semantics = tester.ensureSemantics();
    await _play(tester, window: const WindowState());
    await _open(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    Future<void> pointAt(Finder what) async {
      await mouse.moveTo(tester.getCenter(what));
      // Long enough for what is said of it to come up.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }

    for (final control in [
      'Theater',
      'Lyrics',
      'Up next',
      'Devices',
      'Mute',
      'Collapse the player',
      'Close the player',
      'More',
    ]) {
      await pointAt(_inPlayer(find.byTooltip(control)));
    }
    await pointAt(_inPlayer(find.byType(Slider)).first);
    await pointAt(_inPlayer(find.byType(Slider)).last);
    await pointAt(_inPlayer(find.text('An invented second line')));
    await pointAt(_inPlayer(find.text('Subterranean Homesick Alien')));
    await pointAt(_inPlayer(find.text('Paranoid Android')));

    await tester.tap(_inPlayer(find.byTooltip('Theater')));
    await tester.pumpAndSettle();
    await tester.pump(DesktopPlayer.restAfter);
    await tester.pumpAndSettle();
    await mouse.moveTo(const Offset(640, 300));
    await tester.pumpAndSettle();
    for (final control in ['Pause', 'Lyrics', 'Up next', 'Leave the theater']) {
      await pointAt(_inPlayer(find.byTooltip(control)));
    }
    await pointAt(_inPlayer(find.byType(Slider)).first);
    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();
    await pointAt(_inPlayer(find.text('Subterranean Homesick Alien')));
    semantics.dispose();
  });
}
