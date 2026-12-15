// The full player in a wide window: the cover with the track's names and
// the lyrics, large, filling the window, with a column for what is up
// next, the devices or the listen party while one is asked for, set large
// on the backdrop itself. One line of
// controls comes with the pointer and goes when it rests; its buttons, and
// L, Q and D, turn the lyrics and the panel on and off. Where the window
// can, F11 has it over the whole screen.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/desktop_player.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/queue_view.dart';
import 'package:modulo/shell/visualizer.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/player_stage.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/set_large.dart';
import 'package:modulo/widgets/track_row.dart';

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
  List<Override> overrides = const [],
}) async {
  final server = FakeServer()..streamingAvailable = true;
  if (lyrics != null) server.lyricsOf[paranoidAndroidTrackId] = lyrics;
  final app = await pumpApp(
    tester,
    size,
    server: server,
    motion: motion,
    window: window,
    overrides: overrides,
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

void main() {
  testWidgets('fills the window: the cover with its names and the lyrics, '
      'with no bar of its own, and Esc closes it', (tester) async {
    await _play(tester);
    final bar = tester.getRect(find.byType(NowPlayingBar));
    await _open(tester);

    expect(_inPlayer(find.byType(NowPlayingBar)), findsNothing);
    expect(_inPlayer(find.byType(QueueView)), findsNothing);
    final cover = _cover(tester);
    final names = tester.getRect(_inPlayer(find.text('Paranoid Android')));
    final lyrics = tester.getRect(_inPlayer(find.byType(LyricsView)));
    expect(names.top, greaterThan(cover.bottom));
    expect(names.left, cover.left);
    expect(lyrics.left, greaterThan(cover.right));
    expect(cover.width, greaterThan(desktop.width / 3));
    expect(_inPlayer(find.text('An invented first line')), findsOneWidget);
    // The names once, with the album among them.
    expect(_inPlayer(find.text('Paranoid Android')), findsOneWidget);
    expect(
      _inPlayer(find.textContaining('OK Computer', findRichText: true)),
      findsWidgets,
    );

    // One line of controls, with what is done with the track in it.
    for (final control in [
      'Shuffle',
      'Previous',
      'Pause',
      'Next',
      'Repeat: off',
      'Add to favorites',
      'Add to playlist',
      'More',
      'Lyrics',
      'Up next',
      'Listen party',
      'Devices',
      'Mute',
      'Collapse the player',
    ]) {
      final found = _inPlayer(find.byTooltip(control));
      expect(found, findsOneWidget, reason: control);
      expect(tester.getCenter(found).dy, greaterThan(bar.top), reason: control);
    }
    // Its buttons say what shows.
    bool lit(String button) => tester
        .widget<IconButton>(
          find.ancestor(
            of: _inPlayer(find.byTooltip(button)),
            matching: find.byType(IconButton),
          ),
        )
        .isSelected!;
    expect(lit('Lyrics'), isTrue);
    expect(lit('Up next'), isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(FullPlayer), findsNothing);
  });

  testWidgets('the arrow at its top left and the last of its controls close '
      'it', (tester) async {
    await _play(tester);
    for (final closes in ['Close the player', 'Collapse the player']) {
      await _open(tester);
      await tester.tap(_inPlayer(find.byTooltip(closes)));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing, reason: closes);
    }
  });

  testWidgets('its buttons turn the lyrics and what is up next on and off, '
      'and the lyrics are as they were left', (tester) async {
    final app = await _play(tester);
    await _open(tester);
    final beside = _cover(tester);

    // What is up next is beside the lyrics for as long as it is asked for,
    // and the cover and the lyrics make room.
    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();
    final queue = tester.getRect(_inPlayer(find.byType(QueueView)));
    final lyrics = tester.getRect(_inPlayer(find.byType(LyricsView)));
    expect(queue.left, greaterThan(lyrics.right));
    expect(_cover(tester).width, lessThan(beside.width));
    expect(_inPlayer(find.text('Subterranean Homesick Alien')), findsOneWidget);
    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(QueueView)), findsNothing);
    expect(_cover(tester), beside);

    await tester.tap(_inPlayer(find.byTooltip('Lyrics')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(LyricsView)), findsNothing);
    // The cover alone, in the middle, as large as there is room for.
    final alone = _cover(tester);
    expect(alone.center.dx, closeTo(desktop.width / 2, 0.5));
    expect(alone.width, greaterThan(beside.width));
    expect(app.preferences.getBool('player_lyrics'), isFalse);

    // As they were left, when it opens again.
    await tester.tap(find.byTooltip('Close the player'));
    await tester.pumpAndSettle();
    await _open(tester);
    expect(_inPlayer(find.byType(LyricsView)), findsNothing);
    await tester.tap(_inPlayer(find.byTooltip('Lyrics')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
    expect(_cover(tester), beside);
    expect(app.preferences.getBool('player_lyrics'), isTrue);
  });

  testWidgets('the devices and the listen party have the column when asked '
      'for, one at a time', (tester) async {
    await _play(tester);
    await _open(tester);

    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();
    // What is up next has its heading in its list, under the songs that
    // played; the others are under theirs, in the same column.
    final queue = tester.getRect(_inPlayer(find.byType(QueueView)));

    await tester.tap(_inPlayer(find.byTooltip('Devices')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(QueueView)), findsNothing);
    final panel = tester.getRect(_inPlayer(find.byType(DevicesList)));
    expect(panel.left, queue.left);
    expect(panel.right, queue.right);
    expect(panel.bottom, queue.bottom);
    expect(panel.top, greaterThan(queue.top));
    expect(_inPlayer(find.text('Devices')), findsOneWidget);
    // The lyrics stay beside the cover.
    expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);

    await tester.tap(_inPlayer(find.byTooltip('Listen party')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(DevicesList)), findsNothing);
    expect(tester.getRect(_inPlayer(find.byType(PartyList))), panel);

    // Asked for again, it goes, and nothing is left in its place.
    await tester.tap(_inPlayer(find.byTooltip('Listen party')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(PartyList)), findsNothing);
    expect(_inPlayer(find.byType(QueueView)), findsNothing);
    expect(_inPlayer(find.byType(DevicesList)), findsNothing);
  });

  testWidgets('what is up next is a column on the backdrop itself, with '
      'nothing drawn around it, under a heading that says how much of it '
      'there is', (tester) async {
    await _play(tester);
    await _open(tester);
    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();

    // No card: nothing between it and the backdrop has a color or an
    // outline of its own.
    final around = tester.widgetList<Material>(
      find.ancestor(
        of: find.byType(QueueView),
        matching: find.descendant(
          of: find.byType(DesktopPlayer),
          matching: find.byType(Material),
        ),
      ),
    );
    expect(around, isNotEmpty);
    for (final material in around) {
      expect(material.type, MaterialType.transparency);
    }

    // Named once, by its heading, with how many songs wait beside it.
    final next = _container(tester).read(playbackProvider).upNext.length;
    expect(next, greaterThan(1));
    expect(_inPlayer(find.text('Up next')), findsOneWidget);
    expect(_inPlayer(find.textContaining('$next songs')), findsOneWidget);
    expect(_inPlayer(find.text('Now playing')), findsNothing);

    // Cleared from there, after which it says nothing of how many.
    await tester.tap(_inPlayer(find.text('Clear')));
    await tester.pumpAndSettle();
    expect(_container(tester).read(playbackProvider).upNext, isEmpty);
    expect(
      _inPlayer(find.textContaining(RegExp(r'^\d+ songs?'))),
      findsNothing,
    );
    expect(_inPlayer(find.text('Clear')), findsNothing);
  });

  testWidgets('the column is set large, its covers with its names, and '
      'larger and wider in a larger window', (tester) async {
    await _play(tester);
    await _open(tester);
    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();

    double by() => tester.widget<SetLarge>(_inPlayer(find.byType(SetLarge))).by;
    final row = find.descendant(
      of: find.byType(QueueView),
      matching: find.text('Subterranean Homesick Alien'),
    );
    double coverOfRow() => tester
        .widget<ArtImage>(
          find
              .descendant(
                of: find
                    .ancestor(of: row, matching: find.byType(ListTile))
                    .first,
                matching: find.byType(ArtImage),
              )
              .first,
        )
        .size;
    double headingSize() =>
        tester.widget<Text>(_inPlayer(find.text('Up next'))).style!.fontSize!;
    double width() => tester.getSize(_inPlayer(find.byType(QueueView))).width;

    final small = by();
    expect(small, greaterThan(1));
    // A row's cover is as much larger as its names are.
    expect(coverOfRow(), TrackCover.size * small);
    expect(
      MediaQuery.textScalerOf(tester.element(row)).scale(10),
      closeTo(10 * small, 0.01),
    );
    final heading = headingSize();
    final narrow = width();

    // The window of a 4K screen at 125%.
    resize(tester, const Size(3072, 1728));
    await tester.pumpAndSettle();
    expect(by(), greaterThan(small));
    expect(coverOfRow(), TrackCover.size * by());
    expect(headingSize(), greaterThan(heading));
    expect(width(), greaterThan(narrow));
    // Still beside the lyrics, which keep the most of the window.
    final lyrics = tester.getRect(_inPlayer(find.byType(LyricsView)));
    expect(
      tester.getRect(_inPlayer(find.byType(QueueView))).left,
      greaterThan(lyrics.right),
    );
    expect(lyrics.width, greaterThan(width()));
  });

  testWidgets('a row of what is up next is its cover and names until it is '
      'pointed at, and then has what takes it out and moves it', (
    tester,
  ) async {
    await _play(tester);
    await _open(tester);
    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await tester.pumpAndSettle();

    final row = _inPlayer(find.text('Subterranean Homesick Alien'));
    final remove = find
        .descendant(
          of: find.byType(QueueView),
          matching: find.byTooltip('Remove from the queue'),
        )
        .first;
    double shown() => tester
        .widget<AnimatedOpacity>(
          find
              .ancestor(of: remove, matching: find.byType(AnimatedOpacity))
              .first,
        )
        .opacity;
    expect(shown(), 0);
    await mouse.moveTo(tester.getCenter(row));
    await tester.pumpAndSettle();
    expect(shown(), 1);
    await mouse.moveTo(const Offset(300, 300));
    await tester.pumpAndSettle();
    expect(shown(), 0);

    // Pointed at again and pressed, it takes the song out.
    await mouse.moveTo(tester.getCenter(row));
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(row, findsNothing);
  });

  testWidgets('the devices and the party are set in the column as what is '
      'up next is, each named once, by its heading', (tester) async {
    await _play(tester);
    await _open(tester);
    Finder inParty(Finder finder) =>
        find.descendant(of: find.byType(PartyList), matching: finder);

    await tester.tap(_inPlayer(find.byTooltip('Devices')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.text('Devices')), findsOneWidget);
    expect(
      SetLarge.of(tester.element(_inPlayer(find.byType(DevicesList)))),
      greaterThan(1),
    );

    // The heading names the party; the list under it does not again.
    await tester.tap(_inPlayer(find.byTooltip('Listen party')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.text('Listen together')), findsOneWidget);
    expect(inParty(find.text('Listen together')), findsNothing);
    await tester.tap(inParty(find.bySemanticsLabel('Start a listen party')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.text('Listen party')), findsOneWidget);
    expect(inParty(find.text('Listen party')), findsNothing);
    // Its code is the largest thing in it, to be read out across a room.
    final code = inParty(find.text('ABC 234'));
    final heading = tester.widget<Text>(_inPlayer(find.text('Listen party')));
    expect(
      MediaQuery.textScalerOf(tester.element(code))
          .scale(tester.widget<EditableText>(code).style.fontSize!),
      greaterThan(heading.style!.fontSize!),
    );
  });

  testWidgets('opened on the devices, as by the bar in a window with no '
      'panel for them, it has them in its own', (tester) async {
    await _play(tester, size: const Size(1000, 700));
    await tester.tap(_inBar(find.byTooltip('Devices')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(DevicesList)), findsOneWidget);
    expect(
      tester.getRect(_inPlayer(find.byType(DevicesList))).left,
      greaterThan(_cover(tester).right),
    );
    // Opened by itself the next time, it has no panel.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await _open(tester);
    expect(_inPlayer(find.byType(DevicesList)), findsNothing);
    expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
  });

  testWidgets('a song with no lyrics has its cover and names in the middle, '
      'and its button says why', (tester) async {
    await _play(tester, lyrics: null);
    await _open(tester);

    expect(_inPlayer(find.byType(LyricsView)), findsNothing);
    final cover = _cover(tester);
    expect(cover.center.dx, closeTo(desktop.width / 2, 0.5));
    expect(
      tester.getCenter(_inPlayer(find.text('Paranoid Android'))).dx,
      closeTo(desktop.width / 2, 0.5),
    );
    expect(
      _inPlayer(find.byTooltip('No lyrics for this song')),
      findsOneWidget,
    );
    expect(_inPlayer(find.byTooltip('Lyrics')), findsNothing);

    // Beside the panel, in the middle of what that leaves.
    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();
    final queue = tester.getRect(_inPlayer(find.byType(QueueView)));
    expect(_cover(tester).right, lessThan(queue.left));
    expect(_cover(tester).center.dx, lessThan(cover.center.dx));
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
    expect(_inPlayer(find.byType(QueueView)), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(QueueView)), findsNothing);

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
    ]) {
      await tester.sendKeyEvent(key);
    }
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(PartyList)), findsOneWidget);
    expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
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

  testWidgets('in a window too narrow for both, the panel has the lyrics\' '
      'room, and the controls are fewer', (tester) async {
    await _play(tester, size: const Size(1000, 700));
    await _open(tester);
    expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
    expect(
      tester.getRect(_inPlayer(find.byType(LyricsView))).left,
      greaterThan(_cover(tester).right),
    );
    // Shuffle and repeat are the bar's there, and the party's button comes
    // with a party.
    for (final wider in ['Shuffle', 'Repeat: off', 'Listen party']) {
      expect(_inPlayer(find.byTooltip(wider)), findsNothing, reason: wider);
    }
    expect(_inPlayer(find.byTooltip('More')), findsOneWidget);
    expect(_inPlayer(find.byTooltip('Collapse the player')), findsOneWidget);

    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(QueueView)), findsOneWidget);
    expect(_inPlayer(find.byType(LyricsView)), findsNothing);
    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();
    expect(_inPlayer(find.byType(QueueView)), findsNothing);
    expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
  });

  testWidgets('its controls are there as it opens, go when the pointer '
      "rests, the pointer and the window's buttons with them, and come back "
      'with it', (tester) async {
    await _play(tester, window: const WindowState());
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(600, 300));
    addTearDown(mouse.removePointer);
    await _open(tester);

    final collapse = _inPlayer(find.byTooltip('Collapse the player'));
    final back = _inPlayer(find.byTooltip('Close the player'));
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
    double shown(Finder what) => tester
        .widgetList<Opacity>(
          find.ancestor(of: what, matching: find.byType(Opacity)),
        )
        .fold(1, (all, one) => all * one.opacity);
    expect(collapse.hitTestable(), findsOneWidget);
    expect(shown(back), 1);
    expect(pointer(), MouseCursor.defer);
    expect(windowButtons(), 1);
    expect(_container(tester).read(windowButtonsAwayProvider), isFalse);

    await tester.pump(DesktopPlayer.restAfter);
    await tester.pumpAndSettle();
    expect(collapse.hitTestable(), findsNothing);
    expect(shown(back), 0);
    expect(pointer(), SystemMouseCursors.none);
    expect(windowButtons(), 0);
    // At rest: how far the song is, and what plays next.
    expect(
      _inPlayer(
        find.textContaining('Subterranean Homesick Alien', findRichText: true),
      ),
      findsOneWidget,
    );
    // Still there for the keyboard, and to be told of.
    expect(collapse, findsOneWidget);

    await mouse.moveTo(const Offset(640, 320));
    await tester.pumpAndSettle();
    expect(collapse.hitTestable(), findsOneWidget);
    expect(shown(back), 1);
    expect(pointer(), MouseCursor.defer);
    expect(windowButtons(), 1);

    // On them, they stay however long.
    await mouse.moveTo(tester.getCenter(_inPlayer(find.byTooltip('Pause'))));
    await tester.pump(DesktopPlayer.restAfter * 3);
    await tester.pumpAndSettle();
    expect(collapse.hitTestable(), findsOneWidget);
    // And go once it has left them and rested.
    await mouse.moveTo(const Offset(640, 320));
    await tester.pump(DesktopPlayer.restAfter);
    await tester.pumpAndSettle();
    expect(collapse.hitTestable(), findsNothing);
    expect(windowButtons(), 0);

    // Out of the player, the window's buttons are back.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(FullPlayer), findsNothing);
    expect(windowButtons(), 1);
    expect(_container(tester).read(windowButtonsAwayProvider), isFalse);
  });

  testWidgets('its controls stay while a menu of theirs is open', (
    tester,
  ) async {
    await _play(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(600, 300));
    addTearDown(mouse.removePointer);
    await _open(tester);
    final collapse = _inPlayer(find.byTooltip('Collapse the player'));

    for (final menu in ['More', 'Add to playlist']) {
      await mouse.moveTo(tester.getCenter(_inPlayer(find.byTooltip(menu))));
      await tester.pumpAndSettle();
      await tester.tap(_inPlayer(find.byTooltip(menu)));
      await tester.pumpAndSettle();
      // The pointer goes to the menu, off the controls, and rests there.
      await mouse.moveTo(const Offset(640, 300));
      await tester.pump(DesktopPlayer.restAfter * 2);
      await tester.pumpAndSettle();
      expect(collapse.hitTestable(), findsOneWidget, reason: menu);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget, reason: menu);
    }
    // Closed, they go as ever.
    await tester.pump(DesktopPlayer.restAfter);
    await tester.pumpAndSettle();
    expect(collapse.hitTestable(), findsNothing);
  });

  testWidgets('the keyboard brings its controls back, and keeps them while '
      'it is in them', (tester) async {
    await _play(tester);
    await _open(tester);
    await tester.pump(DesktopPlayer.restAfter);
    await tester.pumpAndSettle();
    final collapse = _inPlayer(find.byTooltip('Collapse the player'));
    expect(collapse.hitTestable(), findsNothing);

    // Any key, for where its focus goes to be seen; and they go again
    // with the focus elsewhere.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(collapse.hitTestable(), findsOneWidget);
    await tester.pump(DesktopPlayer.restAfter);
    await tester.pumpAndSettle();
    expect(collapse.hitTestable(), findsNothing);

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
    expect(collapse.hitTestable(), findsOneWidget);
    await tester.pump(DesktopPlayer.restAfter * 2);
    await tester.pumpAndSettle();
    expect(collapse.hitTestable(), findsOneWidget);
  });

  testWidgets('moving: its cover comes out of the bar\'s and the rest comes '
      'after it, and it goes the same way', (tester) async {
    await _play(tester, motion: true);
    final small = tester.getRect(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byType(ArtImage),
      ),
    );

    await tester.tap(_inBar(find.byTooltip('Open the player')));
    await _run(tester, const Duration(milliseconds: 120));
    double controls() => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: _inPlayer(find.byTooltip('Pause')),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;
    final early = controls();
    expect(early, lessThan(1));
    await _run(tester);
    expect(controls(), 1);
    final cover = _cover(tester);
    expect(cover.width, greaterThan(small.width * 4));

    // And then it rests.
    await _run(tester, DesktopPlayer.restAfter);
    expect(
      _inPlayer(find.byTooltip('Collapse the player')).hitTestable(),
      findsNothing,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _run(tester, const Duration(milliseconds: 120));
    expect(find.byType(FullPlayer), findsOneWidget);
    await _run(tester);
    expect(find.byType(FullPlayer), findsNothing);
  });

  testWidgets('at rest it says what plays next beside its cover', (
    tester,
  ) async {
    await _play(tester);
    await _open(tester);
    await tester.pump(DesktopPlayer.restAfter);
    await tester.pumpAndSettle();

    final next = _container(tester).read(playbackProvider).upNext.first;
    expect(next.track.title, 'Subterranean Homesick Alien');
    final word = _inPlayer(find.text('Next'));
    final name = _inPlayer(find.text('Subterranean Homesick Alien'));
    expect(word, findsOneWidget);
    expect(name, findsOneWidget);
    // Its cover before them, the small one of the two in the player.
    final cover = _inPlayer(
      find.byWidgetPredicate(
        (widget) =>
            widget is ArtImage &&
            widget.source == next.art &&
            widget.size < 100,
      ),
    );
    expect(cover, findsOneWidget);
    final picture = tester.getRect(cover);
    expect(picture.width, lessThan(_cover(tester).width / 4));
    expect(picture.right, lessThan(tester.getRect(name).left));
    expect(picture.top, lessThanOrEqualTo(tester.getRect(word).top));
    expect(picture.bottom, greaterThanOrEqualTo(tester.getRect(name).bottom));
    expect(picture.bottom, lessThan(desktop.height));
  });

  testWidgets("what is lit in it is lit in the cover's color, whichever "
      'button it is', (tester) async {
    final colors = ArtColors.from(0xFF7B4FD0);
    final server = FakeServer()
      ..streamingAvailable = true
      ..favorites.add(paranoidAndroidTrackId)
      ..lyricsOf[paranoidAndroidTrackId] = _timed;
    await pumpApp(
      tester,
      desktop,
      server: server,
      overrides: [
        artColorsProvider.overrideWith((ref, source) async => colors),
      ],
    );
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paranoid Android'));
    await tester.pumpAndSettle();
    await _open(tester);
    // Not the app's own accent, which is what is lit outside the player.
    final app = Theme.of(tester.element(find.byType(FullPlayer)));
    expect(colors.accent, isNot(app.colorScheme.primary));

    await tester.tap(_inPlayer(find.byTooltip('Shuffle')));
    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();
    Color? lit(String tooltip) {
      final button = tester.widget<IconButton>(
        find.ancestor(
          of: _inPlayer(find.byTooltip(tooltip)),
          matching: find.byType(IconButton),
        ),
      );
      expect(button.isSelected, isTrue, reason: tooltip);
      return (button.selectedIcon! as Icon).color;
    }

    for (final tooltip in [
      'Remove from favorites',
      'Turn off shuffle',
      'Lyrics',
      'Up next',
    ]) {
      expect(lit(tooltip), colors.accent, reason: tooltip);
    }
    // The devices' and the party's buttons are lit by their own color.
    await tester.tap(_inPlayer(find.byTooltip('Devices')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: _inPlayer(find.byTooltip('Devices')),
              matching: find.byType(IconButton),
            ),
          )
          .color,
      colors.accent,
    );
    await tester.tap(_inPlayer(find.byTooltip('Listen party')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: _inPlayer(find.byTooltip('Listen party')),
              matching: find.byType(IconButton),
            ),
          )
          .color,
      colors.accent,
    );
  });

  testWidgets("its controls are in three: the track's at the start, under "
      "its names, and apart from them playing and the player's own", (
    tester,
  ) async {
    await _play(tester);
    await _open(tester);
    Rect at(String tooltip) =>
        tester.getRect(_inPlayer(find.byTooltip(tooltip)));

    final cover = _cover(tester);
    final track = [at('Add to favorites'), at('Add to playlist'), at('More')];
    final playing = [
      at('Shuffle'),
      at('Previous'),
      at('Pause'),
      at('Next'),
      at('Repeat: off'),
    ];
    final own = [
      at('Lyrics'),
      at('Up next'),
      at('Listen party'),
      at('Devices'),
      at('Mute'),
      at('Collapse the player'),
    ];
    final seek = tester.getRect(_inPlayer(find.byType(SeekBar)));
    // In that order along the line, each group close together.
    final all = [...track, ...playing, seek, ...own];
    for (var index = 1; index < all.length; index++) {
      expect(all[index].left, greaterThanOrEqualTo(all[index - 1].right - 0.5));
    }
    // The track's start where its cover and names do.
    expect(track.first.left, lessThan(cover.left + 8));
    expect(track.last.right, lessThan(cover.right));
    // And the rest keeps away from it, further than its own are apart.
    final apart = playing.first.left - track.last.right;
    expect(apart, greaterThanOrEqualTo(40));
    expect(apart, greaterThan(3 * (track[1].left - track[0].right).abs()));
  });

  testWidgets('a line of the lyrics has a hand over it, for pressing it to '
      'play from there', (tester) async {
    await _play(tester);
    await _open(tester);
    final line = find.ancestor(
      of: _inPlayer(find.text('An invented last line')),
      matching: find.byType(InkWell),
    );
    expect(tester.widget<InkWell>(line).mouseCursor, SystemMouseCursors.click);
  });

  group('the bars that move with the music', () {
    Future<TestApp> playing(
      WidgetTester tester, {
      Map<String, dynamic>? lyrics = _timed,
      bool bars = true,
    }) async {
      final server = FakeServer()
        ..streamingAvailable = true
        ..levelsOf[paranoidAndroidTrackId] = levelsBytes(frames: 384000 ~/ 50);
      if (lyrics != null) server.lyricsOf[paranoidAndroidTrackId] = lyrics;
      final app = await pumpApp(
        tester,
        desktop,
        server: server,
        motion: true,
        prepare: (app) async {
          if (!bars) await app.preferences.setBool('visualizer', false);
        },
      );
      await tester.tap(find.text('OK Computer'));
      await _run(tester);
      await tester.tap(find.text('Paranoid Android'));
      await _run(tester);
      app.engine.reportDuration(const Duration(minutes: 6, seconds: 24));
      app.engine.reportPosition(const Duration(seconds: 6));
      await _run(tester);
      await tester.tap(_inBar(find.byTooltip('Open the player')));
      await _run(tester);
      return app;
    }

    /// The band along the foot that is the visualizer's own.
    Rect band(WidgetTester tester) =>
        tester.getRect(_inPlayer(find.byType(Visualizer)));

    testWidgets('have a band along the foot, which the cover, the names and '
        'the lyrics keep above', (tester) async {
      await playing(tester);
      final bars = band(tester);
      expect(bars.bottom, desktop.height);
      expect(bars.height, greaterThan(120));

      final names = tester.getRect(_inPlayer(find.byType(LinkedText)));
      final lyrics = tester.getRect(_inPlayer(find.byType(LyricsView)));
      expect(_cover(tester).bottom, lessThan(bars.top));
      expect(names.bottom, lessThanOrEqualTo(bars.top));
      expect(lyrics.bottom, lessThanOrEqualTo(bars.top));
      // The controls are in it, over them.
      final pause = tester.getRect(_inPlayer(find.byTooltip('Pause')));
      expect(pause.top, greaterThan(bars.top));
    });

    testWidgets('with only the cover, it and its names end above them', (
      tester,
    ) async {
      await playing(tester, lyrics: null);
      final bars = band(tester);
      final cover = _cover(tester);
      final names = tester.getRect(_inPlayer(find.byType(LinkedText)));
      expect(cover.center.dx, closeTo(desktop.width / 2, 0.5));
      expect(cover.bottom, lessThan(bars.top));
      expect(names.bottom, lessThanOrEqualTo(bars.top));
    });

    testWidgets('turned off, there is no band, and the cover has its room', (
      tester,
    ) async {
      await playing(tester, lyrics: null);
      final beside = _cover(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _run(tester);

      _container(tester).read(visualizerProvider.notifier).set(false);
      await _run(tester, const Duration(milliseconds: 100));
      await tester.tap(_inBar(find.byTooltip('Open the player')));
      await _run(tester);
      expect(_inPlayer(find.byType(Visualizer)), findsNothing);
      expect(_cover(tester).height, greaterThan(beside.height));
    });
  });

  group('over the whole screen', () {
    testWidgets('on Linux too, where the system keeps the title bar: F11 '
        'there, Esc back, and no buttons of the app\'s', (tester) async {
      final runner = FakeWindowRunner(tester);
      await _play(tester, overrides: asOnLinux);
      await _open(tester);
      expect(find.byType(CaptionButtons), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.calls, ['setFullscreen']);
      expect(runner.fullscreen, isTrue);
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(find.byType(CaptionButtons), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isFalse);
      expect(find.byType(FullPlayer), findsOneWidget);

      // Brought back by the desktop itself, as by a shortcut of its own,
      // the app follows: Esc then closes the player, and nothing more is
      // asked of the window.
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isTrue);
      await runner.says(fullscreen: false);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
      expect(runner.calls, List.filled(3, 'setFullscreen'));
    });

    testWidgets('F11 has it there, and brings the window back with the '
        'player still in it', (tester) async {
      final runner = FakeWindowRunner(tester);
      await _play(tester, window: windowThatCanCoverTheScreen);
      await _open(tester);
      expect(find.byType(CaptionButtons), findsOneWidget);
      final cover = _cover(tester);

      // Held, it is pressed once.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.f11);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.f11);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.f11);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.calls, ['setFullscreen']);
      expect(runner.fullscreen, isTrue);
      expect(find.byType(FullPlayer), findsOneWidget);
      // The window's buttons are gone with its frame.
      expect(find.byType(CaptionButtons), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.calls, ['setFullscreen', 'setFullscreen']);
      expect(runner.fullscreen, isFalse);
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(_cover(tester), cover);
      expect(find.byType(CaptionButtons), findsOneWidget);
    });

    testWidgets('Esc brings the window back, and then closes the player', (
      tester,
    ) async {
      final runner = FakeWindowRunner(tester);
      await _play(tester, window: windowThatCanCoverTheScreen);
      await _open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(runner.fullscreen, isFalse);
      expect(find.byType(FullPlayer), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
      expect(runner.calls, ['setFullscreen', 'setFullscreen']);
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
        final cover = _cover(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.f11);
        await tester.pumpAndSettle();
        expect(runner.calls, isEmpty);
        expect(_cover(tester), cover);
        // Nor is it asked for anything on the way out.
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
      await pointAt(_inPlayer(find.byTooltip('Collapse the player')));
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      await pointAt(find.byTooltip('Close'));
      await pointAt(_inPlayer(find.byTooltip('Pause')));
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      await pointAt(find.byTooltip('Maximize'));
      semantics.dispose();
    });
  });

  testWidgets('pointing at things in it keeps the semantics tree whole', (
    tester,
  ) async {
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
      'Pause',
      'Add to favorites',
      'More',
      'Lyrics',
      'Up next',
      'Listen party',
      'Devices',
      'Mute',
      'Collapse the player',
      'Close the player',
    ]) {
      await pointAt(_inPlayer(find.byTooltip(control)));
    }
    await pointAt(_inPlayer(find.byType(Slider)).first);
    await pointAt(_inPlayer(find.byType(Slider)).last);
    await pointAt(_inPlayer(find.text('An invented second line')));
    await pointAt(_inPlayer(find.text('Paranoid Android')));

    // At rest, and back; then with the panel, and the track's menu open.
    await mouse.moveTo(const Offset(640, 300));
    await tester.pump(DesktopPlayer.restAfter);
    await tester.pumpAndSettle();
    await mouse.moveTo(const Offset(640, 320));
    await tester.pumpAndSettle();
    await tester.tap(_inPlayer(find.byTooltip('Up next')));
    await tester.pumpAndSettle();
    await pointAt(_inPlayer(find.text('Subterranean Homesick Alien')));
    // What comes to a row with the pointer.
    await pointAt(
      find
          .descendant(
            of: find.byType(QueueView),
            matching: find.byTooltip('Remove from the queue'),
          )
          .first,
    );
    await tester.tap(_inPlayer(find.byTooltip('Devices')));
    await tester.pumpAndSettle();
    await pointAt(_inPlayer(find.byType(DevicesList)));
    await tester.tap(_inPlayer(find.byTooltip('Listen party')));
    await tester.pumpAndSettle();
    await pointAt(_inPlayer(find.bySemanticsLabel('Start a listen party')));
    await tester.tap(_inPlayer(find.bySemanticsLabel('Start a listen party')));
    await tester.pumpAndSettle();
    await pointAt(_inPlayer(find.text('ABC 234')));
    await tester.tap(_inPlayer(find.byTooltip('More')));
    await tester.pumpAndSettle();
    await pointAt(find.text('Go to album'));
    semantics.dispose();
  });
}
