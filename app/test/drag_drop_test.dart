// Picking up songs, albums and what plays, to drop them where they are to
// go. In a window, while something is dragged, the player bar holds the
// devices it can go to, Radio and Playlist, which opens every playlist;
// what is pinned in the sidebar takes it; and Up next opens at the page's
// edge. On a phone, holding a song opens its menu, which has the devices at
// its top.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show ListTile, Slider, TextField;
import 'package:modulo/app.dart';
import 'package:modulo/devices/device_moves.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart' show CurrentPage;
import 'package:modulo/shell/full_player.dart' show AutoplayToggle, QueueView;
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/now_playing_panel.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

Finder _inBar(Finder finder) =>
    find.descendant(of: find.byType(NowPlayingBar), matching: finder);

/// Long enough for what is said of a drop to go again.
const _noticeGone = Duration(seconds: 7);

Future<void> _openOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
}

Future<void> _playOkComputer(WidgetTester tester) async {
  await _openOkComputer(tester);
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 300));
}

/// Picks up [what] with a mouse, as far as the bar changing.
Future<TestGesture> _pickUp(WidgetTester tester, Finder what) async {
  final gesture = await tester.startGesture(
    tester.getCenter(what),
    kind: PointerDeviceKind.mouse,
  );
  for (var step = 0; step < 5; step++) {
    await gesture.moveBy(const Offset(0, -8));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await tester.pump(const Duration(milliseconds: 300));
  return gesture;
}

/// Over the disc of the device, or of Radio or Playlist, named [label] in
/// the bar, which is over its name.
Future<void> _over(
  TestGesture gesture,
  WidgetTester tester,
  String label,
) async {
  await gesture.moveTo(
    tester.getCenter(_inBar(find.text(label)).first) - const Offset(0, 30),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

/// Types [text] as keys, while something is dragged.
Future<void> _type(WidgetTester tester, String text) async {
  for (final character in text.split('')) {
    final key = LogicalKeyboardKey(character.toLowerCase().codeUnitAt(0));
    await tester.sendKeyDownEvent(key, character: character);
    await tester.sendKeyUpEvent(key);
  }
  await tester.pump();
}

/// Reaches Up next at the page's edge, which opens beside the page, and
/// goes over the song [next] there: to go in before it.
Future<void> _intoUpNext(
  TestGesture gesture,
  WidgetTester tester,
  String next,
) async {
  await gesture.moveTo(tester.getCenter(find.text('UP NEXT')));
  await tester.pumpAndSettle();
  await gesture.moveTo(
    tester.getCenter(
      find
          .descendant(of: find.byType(QueueView), matching: find.text(next))
          .first,
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

String _titleOf(Map<String, dynamic> command) {
  final queue = command['queue'] as List<dynamic>;
  final index = (command['index'] as num?)?.toInt() ?? 0;
  return (queue[index] as Map<String, dynamic>)['track']['title'] as String;
}

/// The MusicBrainz recording of the "Karma Police" by Pierce the Veil in
/// `search_tracks.json`, which the catalog has not got.
const _karmaPoliceCover = '06b3d902-e913-4ba5-bc65-d1f77c43ed3e';

/// Searches for [words] among [kind], as typed into Search.
Future<void> _search(
  WidgetTester tester,
  String words, {
  String kind = 'Albums',
}) async {
  await tester.tap(inNavigation('Search'));
  await tester.pumpAndSettle();
  await tapChip(tester, kind);
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), words);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

/// The row of a search's results showing [text].
Finder _result(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(ListTile));

void main() {
  group('in a window', () {
    testWidgets('a song picked up puts the devices in the bar, and a device '
        'it is dropped on plays it, in place of its own, with Undo', (
      tester,
    ) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState(positionMs: 30000));
      await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);
      expect(_inBar(find.text('studio-pc')), findsNothing);

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      expect(_inBar(find.text('studio-pc')), findsOneWidget);
      expect(_inBar(find.text('This device')), findsOneWidget);
      expect(_inBar(find.text('Radio')), findsOneWidget);
      expect(_inBar(find.text('Playlist')), findsOneWidget);
      expect(
        _inBar(find.text('Drop on a device, a playlist or Up next')),
        findsOneWidget,
      );

      await _over(gesture, tester, 'studio-pc');
      expect(
        _inBar(find.textContaining('"Paranoid Android" on studio-pc')),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      final play = hub.commands.last;
      expect(play['action'], 'play');
      expect(_titleOf(play), 'Paranoid Android');
      // The player stays on this device.
      expect(_container(tester).read(playbackProvider).remote, isNull);
      expect(find.text('Started on studio-pc'), findsOneWidget);
      // The bar is the player's again, once it has landed.
      await tester.pump(Landed.lasts);
      await tester.pumpAndSettle();
      expect(_inBar(find.text('Radio')), findsNothing);

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      final back = hub.commands.last;
      expect(back['action'], 'play');
      expect(_titleOf(back), 'Lucky');
      expect(back['position_ms'], greaterThanOrEqualTo(30000));
      expect(find.text('Started on studio-pc'), findsNothing);
    });

    testWidgets('Up next at the page\'s edge opens beside the page as it is '
        'reached, takes it between two songs, and closes once it has '
        'landed', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final app = await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);
      List<RightPanel> panel() =>
          _container(tester).read(shownRightPanelsProvider);
      PlaybackState state() => _container(tester).read(playbackProvider);
      final before = state().queue.length;
      final at = state().index;
      expect(panel(), isEmpty);

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      await _intoUpNext(gesture, tester, 'Subterranean Homesick Alien');
      expect(panel(), [RightPanel.queue]);
      // Only for the drag: not kept open for next time.
      expect(_container(tester).read(rightPanelsProvider), isEmpty);
      expect(app.preferences.getStringList('right_panels'), isNull);
      expect(
        _inBar(find.text('Put "Paranoid Android" after "Paranoid Android"')),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state().queue, hasLength(before + 1));
      expect(state().queue[at + 1].track.title, 'Paranoid Android');
      expect(state().queue[at + 2].track.title, 'Subterranean Homesick Alien');
      // Shut again once it has landed, as it was.
      expect(panel(), [RightPanel.queue]);
      await tester.pump(Landed.lasts);
      await tester.pumpAndSettle();
      expect(panel(), isEmpty);
      await tester.pump(_noticeGone);
    });

    testWidgets('the open Up next panel takes it between its songs, which '
        'part for it', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      // Tall enough for the end of the list to show.
      await pumpApp(tester, const Size(1600, 1400), server: server);
      await _playOkComputer(tester);
      _container(tester)
          .read(rightPanelsProvider.notifier)
          .show(RightPanel.queue);
      await tester.pumpAndSettle();
      PlaybackState state() => _container(tester).read(playbackProvider);
      final before = state().queue.length;
      final at = state().index;
      final panel = find.byType(QueueView);
      final next = find.descendant(
        of: panel,
        matching: find.text('Exit Music (for a Film)'),
      );
      final was = tester.getTopLeft(next).dy;
      // The line after the last song, which moves down with the songs.
      final line = find.byType(AutoplayToggle);
      final lineWas = tester.getTopLeft(line).dy;

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      // No tab: the panel takes it.
      expect(find.text('UP NEXT'), findsNothing);
      await gesture.moveTo(tester.getCenter(next));
      await tester.pumpAndSettle();
      expect(
        _inBar(
          find.text(
            'Put "Paranoid Android" after "Subterranean Homesick '
            'Alien"',
          ),
        ),
        findsOneWidget,
      );
      expect(tester.getTopLeft(next).dy, greaterThan(was));
      expect(
        tester.getTopLeft(line).dy - lineWas,
        tester.getTopLeft(next).dy - was,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state().queue, hasLength(before + 1));
      expect(state().queue[at + 2].track.title, 'Paranoid Android');
      expect(state().queue[at + 3].track.title, 'Exit Music (for a Film)');
      await tester.pump(_noticeGone);
    });

    testWidgets('resting on This device opens Up next under the lyrics, '
        'which stay, and it goes when nothing is dropped in it; resting on '
        'another opens nothing', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      server.devices.setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);
      final panels = _container(tester).read(rightPanelsProvider.notifier);
      Set<RightPanel> open() => _container(tester).read(rightPanelsProvider);
      final queue = find.byType(QueueView);
      panels.show(RightPanel.lyrics);
      await tester.pumpAndSettle();
      final page = tester.getRect(find.byType(CurrentPage));

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      await _over(gesture, tester, 'studio-pc');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(queue, findsNothing);
      await _over(gesture, tester, 'This device');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(queue, findsOneWidget);
      // Under the lyrics, which stay, with the larger part of the height;
      // the page as it was.
      expect(open(), {RightPanel.lyrics});
      final lyrics = tester.getRect(find.byType(LyricsView));
      expect(lyrics, isNotNull);
      expect(tester.getRect(queue).top, greaterThan(lyrics.bottom));
      expect(tester.getRect(queue).height, greaterThan(lyrics.height));
      expect(tester.getRect(find.byType(CurrentPage)), page);

      // Let go over nothing, on the page left of it: it goes at once.
      await gesture.moveTo(
        Offset(
          tester.getRect(queue).left - 100,
          tester.getCenter(find.byType(NowPlayingBar)).dy - 300,
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(queue, findsNothing);
      expect(open(), {RightPanel.lyrics});
    });

    testWidgets('with Devices open, Up next at the page\'s edge opens over '
        'it in the column, takes it between two songs, and goes once it has '
        'landed, Devices staying', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);
      _container(tester)
          .read(rightPanelsProvider.notifier)
          .show(RightPanel.devices);
      await tester.pumpAndSettle();
      Set<RightPanel> open() => _container(tester).read(rightPanelsProvider);
      PlaybackState state() => _container(tester).read(playbackProvider);
      final before = state().queue.length;
      final at = state().index;
      final devices = find.byType(DevicesList);
      final devicesAt = tester.getRect(devices);
      final page = tester.getRect(find.byType(CurrentPage));

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      await _intoUpNext(gesture, tester, 'Subterranean Homesick Alien');
      expect(open(), {RightPanel.devices});
      // Up next over Devices, in the same column; the page as it was.
      final queueAt = tester.getRect(find.byType(QueueView));
      expect(queueAt.bottom, lessThanOrEqualTo(tester.getRect(devices).top));
      expect(tester.getRect(devices).left, devicesAt.left);
      expect(tester.getRect(devices).bottom, devicesAt.bottom);
      expect(tester.getRect(find.byType(CurrentPage)), page);
      expect(
        _inBar(find.text('Put "Paranoid Android" after "Paranoid Android"')),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state().queue, hasLength(before + 1));
      expect(state().queue[at + 1].track.title, 'Paranoid Android');
      expect(state().queue[at + 2].track.title, 'Subterranean Homesick Alien');
      await tester.pump(Landed.lasts);
      await tester.pumpAndSettle();
      expect(find.byType(QueueView), findsNothing);
      expect(open(), {RightPanel.devices});
      expect(tester.getRect(devices), devicesAt);
      await tester.pump(_noticeGone);
    });

    testWidgets('with Shift held, a device adds it to its queue, as is said '
        'as Shift goes down', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      await _over(gesture, tester, 'studio-pc');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(
        _inBar(
          find.text('Add "Paranoid Android" to the end of studio-pc\'s queue'),
        ),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      final enqueue = hub.commands.last;
      expect(enqueue['action'], 'enqueue');
      expect(enqueue['next'], isFalse);
      expect(
        find.text('Added "Paranoid Android" to studio-pc'),
        findsOneWidget,
      );
      await tester.pump(_noticeGone);
    });

    testWidgets('Esc puts what is dragged back, and nothing takes it', (
      tester,
    ) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);
      final sent = hub.commands.length;

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      await _over(gesture, tester, 'studio-pc');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(_container(tester).read(draggingProvider), isNull);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(hub.commands, hasLength(sent));
      expect(_inBar(find.text('studio-pc')), findsNothing);
    });

    testWidgets('the cover of what plays, dropped on a device, moves there', (
      tester,
    ) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);

      final gesture = await _pickUp(
        tester,
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byType(PlayableDrag),
        ),
      );
      // Not where it is already, and only devices.
      expect(_inBar(find.text('This device')), findsNothing);
      expect(_inBar(find.text('Radio')), findsNothing);
      await _over(gesture, tester, 'studio-pc');
      expect(
        _inBar(find.text('Move "Paranoid Android" to studio-pc')),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(hub.commands.last['action'], 'play');
      expect(_container(tester).read(devicesProvider).moving?.to, 'pc');
    });

    testWidgets('a playlist picked up from the library plays on the device '
        'it is dropped on, from its first song', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      server.addPlaylist('Late night', [paranoidAndroidTrackId]);
      final hub = server.devices..setDevice('pc');
      await pumpApp(
        tester,
        desktop,
        server: server,
        libraryView: LibraryView.playlists,
      );
      await tester.pumpAndSettle();

      final gesture = await _pickUp(tester, find.text('Late night').first);
      await _over(gesture, tester, 'studio-pc');
      await gesture.up();
      await tester.pumpAndSettle();
      expect(hub.commands.last['action'], 'play');
      expect(_titleOf(hub.commands.last), 'Paranoid Android');
      await tester.pump(_noticeGone);
    });

    testWidgets('with the music elsewhere in a wide window, the name of the '
        'device and the slider of the volume both have room', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      server.devices.setDevice('pc', state: fakePlayerState());
      // Wide for the test's font, whose every letter is a square.
      await pumpApp(tester, const Size(1800, 900), server: server);
      await tester.pumpAndSettle();
      final device = _container(tester).read(devicesProvider).devices['pc']!;
      await _container(tester).read(deviceMovesProvider).control(device);
      await tester.pumpAndSettle();
      final bar = find.byType(NowPlayingBar);
      expect(
        find.descendant(of: bar, matching: find.text('studio-pc')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.descendant(of: bar, matching: find.byType(VolumeControl)),
          matching: find.byType(Slider),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a song dropped on a playlist pinned in the sidebar is added '
        'to it', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final playlist = server.addPlaylist('Late night');
      server.pinsOf('admin').add({'kind': 'playlist', 'id': playlist.id});
      await pumpApp(tester, desktop, server: server, sidebarFolded: false);
      await _openOkComputer(tester);

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      await gesture.moveTo(tester.getCenter(find.text('Late night').first));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        _inBar(find.text('Add "Paranoid Android" to "Late night"')),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(playlist.trackIds, contains(paranoidAndroidTrackId));
      expect(
        find.text('Added "Paranoid Android" to "Late night"'),
        findsOneWidget,
      );
      await tester.pump(_noticeGone);
    });

    testWidgets('a song dropped on Favorite songs in the sidebar is liked', (
      tester,
    ) async {
      final server = FakeServer()..streamingAvailable = true;
      await pumpApp(tester, desktop, server: server, sidebarFolded: false);
      await _openOkComputer(tester);

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      await gesture.moveTo(tester.getCenter(find.text('Favorite songs').first));
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(server.favorites, contains(paranoidAndroidTrackId));
      expect(find.text('Liked "Paranoid Android"'), findsOneWidget);
      await tester.pump(_noticeGone);
    });

    testWidgets('Playlist in the bar opens every playlist as it is reached, '
        'pinned or not, each taking what is dropped on it', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final late = server.addPlaylist('Late night');
      final sleep = server.addPlaylist('Sleep');
      await pumpApp(tester, desktop, server: server);
      await _openOkComputer(tester);

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      expect(find.text('Sleep'), findsNothing);
      await _over(gesture, tester, 'Playlist');
      await tester.pumpAndSettle();
      expect(find.text('Add "Paranoid Android" to'), findsOneWidget);
      expect(find.text('New playlist'), findsOneWidget);
      expect(find.text('Late night'), findsOneWidget);

      // Up from Playlist onto one of them.
      await gesture.moveTo(tester.getCenter(find.text('Sleep')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        _inBar(find.text('Add "Paranoid Android" to "Sleep"')),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sleep.trackIds, contains(paranoidAndroidTrackId));
      expect(late.trackIds, isEmpty);
      expect(find.text('Added "Paranoid Android" to "Sleep"'), findsOneWidget);
      // Closed, once it has landed.
      await tester.pump(Landed.lasts);
      await tester.pumpAndSettle();
      expect(find.text('New playlist'), findsNothing);
      await tester.pump(_noticeGone);
    });

    testWidgets('keys typed while dragging find a playlist, and Enter adds it '
        'there; Esc forgets what was typed first', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      server.addPlaylist('Late night');
      final sleep = server.addPlaylist('Sleep');
      await pumpApp(tester, desktop, server: server);
      await _openOkComputer(tester);

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      await _type(tester, 'xyz');
      await tester.pumpAndSettle();
      expect(find.text('New playlist "xyz"'), findsOneWidget);
      expect(find.text('Late night'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_container(tester).read(draggingProvider), isNotNull);
      expect(find.text('Late night'), findsOneWidget);

      await _type(tester, 'sle');
      await tester.pumpAndSettle();
      expect(find.text('Late night'), findsNothing);
      expect(
        _inBar(find.text('Add "Paranoid Android" to "Sleep"')),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_container(tester).read(draggingProvider), isNull);
      expect(sleep.trackIds, contains(paranoidAndroidTrackId));
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(_noticeGone);
    });

    testWidgets('a song found in a search plays on the device it is dropped '
        'on, made ready and added as tapping it would', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await _search(tester, 'karma police', kind: 'Songs');

      final gesture = await _pickUp(
        tester,
        find.descendant(
          of: _result('Pierce the Veil · on The Jaws of Life · 4:28'),
          matching: find.text('Karma Police'),
        ),
      );
      expect(_inBar(find.text('Radio')), findsOneWidget);
      // Not before it is dropped.
      expect(server.listens, isEmpty);
      await _over(gesture, tester, 'studio-pc');
      await gesture.up();
      await tester.pumpAndSettle();
      final play = hub.commands.last;
      expect(play['action'], 'play');
      expect(_titleOf(play), 'Karma Police');
      expect(server.readyChecks, [_karmaPoliceCover]);
      expect(server.listens, [_karmaPoliceCover]);
      // The song alone, as the catalog now has it.
      final queue = play['queue'] as List<dynamic>;
      expect(queue, hasLength(1));
      expect(
        (queue.single as Map<String, dynamic>)['track']['id'],
        'listened-$_karmaPoliceCover',
      );
      await tester.pump(_noticeGone);
    });

    testWidgets('a song found in a search goes into Up next at once, to be '
        'made ready as it comes up', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);
      await _search(tester, 'karma police', kind: 'Songs');
      PlaybackState state() => _container(tester).read(playbackProvider);
      final at = state().index;

      final gesture = await _pickUp(
        tester,
        find.descendant(
          of: _result('Pierce the Veil · on The Jaws of Life · 4:28'),
          matching: find.text('Karma Police'),
        ),
      );
      await _intoUpNext(gesture, tester, 'Subterranean Homesick Alien');
      await gesture.up();
      await tester.pump();
      // In at once: the server has not been asked to make it ready.
      final added = state().queue[at + 1];
      expect(added.track.title, 'Karma Police');
      expect(added.recording, _karmaPoliceCover);
      expect(server.readyChecks, isEmpty);
      expect(server.listens, isEmpty);
      await tester.pumpAndSettle();
      await tester.pump(_noticeGone);
    });

    testWidgets('an album found in a search, not in the library, plays on '
        'the device it is dropped on, as its page would play it', (
      tester,
    ) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await _search(tester, 'radiohead');

      final gesture = await _pickUp(tester, find.text('Pablo Honey').first);
      expect(_inBar(find.text('Playlist')), findsOneWidget);
      // Fetched as it is picked up, so that where it goes need not wait.
      expect(server.previews, [pabloHoneyMusicbrainzId]);
      await _over(gesture, tester, 'studio-pc');
      await gesture.up();
      await tester.pumpAndSettle();
      final play = hub.commands.last;
      expect(play['action'], 'play');
      expect(_titleOf(play), 'You');
      // Each of its songs streams by its recording; nothing was added.
      final queue = (play['queue'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(queue, hasLength(12));
      expect(queue.every((item) => item['recording'] != null), isTrue);
      expect(server.previews, [pabloHoneyMusicbrainzId]);
      expect(server.imports, isEmpty);
      await tester.pump(_noticeGone);
    });
  });

  group('on a phone', () {
    testWidgets('holding a song opens its menu, with the devices it can play '
        'on at its top', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, phone, server: server);
      await _openOkComputer(tester);

      await tester.longPress(find.text('Paranoid Android').first);
      await tester.pumpAndSettle();
      expect(find.text('PLAY ON'), findsOneWidget);
      // Not this phone, where the menu's own rows play it.
      expect(find.text('This phone'), findsNothing);
      expect(find.text('Play next'), findsOneWidget);
      // Held, nothing is picked up.
      expect(_container(tester).read(draggingProvider), isNull);

      await tester.tap(find.text('studio-pc'));
      await tester.pumpAndSettle();
      expect(find.text('Play next'), findsNothing);
      expect(hub.commands.last['action'], 'play');
      expect(_titleOf(hub.commands.last), 'Paranoid Android');
      await tester.pump(_noticeGone);
    });

    testWidgets('while another device is controlled, Play on has this '
        'phone and not that one', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      server.devices
        ..setDevice('pc', state: fakePlayerState())
        ..setDevice('tab', name: 'Tablet', state: fakePlayerState());
      await pumpApp(tester, phone, server: server);
      final pc = _container(tester).read(devicesProvider).devices['pc']!;
      await _container(tester).read(deviceMovesProvider).control(pc);
      await tester.pumpAndSettle();
      await _openOkComputer(tester);

      await tester.longPress(find.text('Paranoid Android').first);
      await tester.pumpAndSettle();
      expect(find.text('PLAY ON'), findsOneWidget);
      expect(find.text('This phone'), findsOneWidget);
      expect(find.text('Tablet'), findsOneWidget);
      expect(find.text('studio-pc'), findsNothing);
    });

    testWidgets('a finger moved on a song scrolls the page, picking up '
        'nothing', (tester) async {
      await pumpApp(tester, phone);
      await _openOkComputer(tester);
      final song = find.text('Paranoid Android').first;
      final before = tester.getTopLeft(song).dy;
      final gesture = await tester.startGesture(tester.getCenter(song));
      for (var step = 0; step < 8; step++) {
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(_container(tester).read(draggingProvider), isNull);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('PLAY ON'), findsNothing);
      expect(tester.getTopLeft(song).dy, lessThan(before));
    });

    testWidgets('an album held in the library has the devices too', (
      tester,
    ) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, phone, server: server);

      await tester.longPress(find.text('OK Computer').first);
      await tester.pumpAndSettle();
      expect(find.text('PLAY ON'), findsOneWidget);
      await tester.tap(find.text('studio-pc'));
      await tester.pumpAndSettle();
      expect(hub.commands.last['action'], 'play');
      expect(_titleOf(hub.commands.last), 'Paranoid Android');

      // Nothing plays here: what was done is said where the mini player
      // would be, once the other device is heard playing it.
      hub.setDevice('pc', state: hub.commands.last..remove('type'));
      await tester.pumpAndSettle();
      expect(find.text('Started on studio-pc'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);
      await tester.pump(_noticeGone);
    });
  });
}
