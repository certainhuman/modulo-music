// Picking up songs, albums and what plays, to drop them where they are to
// go: on a device, to play there, or on what is to be done with them. In a
// window a shelf of such places rises while something is dragged; on a
// phone, holding a song opens its menu, which has the devices at its top
// and becomes the shelf once the song is moved.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    show ListTile, Row, Slider, TextField;
import 'package:modulo/app.dart';
import 'package:modulo/devices/drag_shelf.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/now_playing_bar.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

Finder _inShelf(Finder finder) =>
    find.descendant(of: find.byType(DragShelf), matching: finder);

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

/// Picks up [what] with a mouse, as far as the shelf rising.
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

/// Over the round of the device or the square of the action named [label]
/// on the shelf, which are over their names.
Future<void> _over(
  TestGesture gesture,
  WidgetTester tester,
  String label,
) async {
  await gesture.moveTo(
    tester.getCenter(_inShelf(find.text(label)).first) - const Offset(0, 34),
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
    testWidgets('a song picked up raises the shelf, and a device it is '
        'dropped on plays it, in place of its own, with Undo', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState(positionMs: 30000));
      await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);
      expect(_inShelf(find.text('studio-pc')), findsNothing);

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      expect(_inShelf(find.text('studio-pc')), findsOneWidget);
      expect(_inShelf(find.text('This device')), findsOneWidget);
      expect(_inShelf(find.text('Play next')), findsOneWidget);
      expect(_inShelf(find.text('Start radio')), findsOneWidget);

      await _over(gesture, tester, 'studio-pc');
      expect(
        _inShelf(find.text('studio-pc · replaces its song')),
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

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      final back = hub.commands.last;
      expect(back['action'], 'play');
      expect(_titleOf(back), 'Lucky');
      expect(back['position_ms'], greaterThanOrEqualTo(30000));
      expect(find.text('Started on studio-pc'), findsNothing);
    });

    testWidgets('dropped on Play next, it goes in after what plays', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _playOkComputer(tester);
      final before = app.engine.queue.length;

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      await _over(gesture, tester, 'Play next');
      await gesture.up();
      await tester.pumpAndSettle();
      expect(app.engine.queue, hasLength(before + 1));
    });

    testWidgets('resting on a device opens its queue, to put it between two '
        'of its songs', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);

      final gesture = await _pickUp(
        tester,
        find.text('Paranoid Android').first,
      );
      await _over(gesture, tester, 'studio-pc');
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      expect(_inShelf(find.text('STUDIO-PC · UP NEXT')), findsOneWidget);
      expect(_inShelf(find.text('The Tourist')), findsOneWidget);

      // Just under the song playing there: between it and the next.
      await gesture.moveTo(
        tester.getBottomLeft(_inShelf(find.text('Lucky'))) +
            const Offset(40, 8),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(_inShelf(find.text('Put them after Lucky')), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      final enqueue = hub.commands.last;
      expect(enqueue['action'], 'enqueue');
      expect(enqueue['at'], 1);
      await tester.pump(_noticeGone);

      // On a song's lower half, after it; on its upper half, before it.
      for (final (dy, at, after) in const [
        (0.8, 2, 'The Tourist'),
        (0.2, 1, 'Lucky'),
      ]) {
        final again = await _pickUp(
          tester,
          find.text('Paranoid Android').first,
        );
        await _over(again, tester, 'studio-pc');
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pump();
        final song = _inShelf(find.text('The Tourist'));
        final box = tester.getRect(
          find.ancestor(of: song, matching: find.byType(Row)).first,
        );
        await again.moveTo(Offset(box.left + 40, box.top + box.height * dy));
        await tester.pump(const Duration(milliseconds: 50));
        expect(_inShelf(find.text('Put them after $after')), findsOneWidget);
        await again.up();
        await tester.pumpAndSettle();
        expect(hub.commands.last['at'], at);
        await tester.pump(_noticeGone);
      }
    });

    testWidgets('with Shift held, a device adds it to its queue', (
      tester,
    ) async {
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
      // Not where it is already.
      expect(_inShelf(find.text('This device')), findsNothing);
      expect(_inShelf(find.text('Play next')), findsNothing);
      await _over(gesture, tester, 'studio-pc');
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
      expect(_inShelf(find.text('Download')), findsOneWidget);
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
      await _container(tester).read(playbackSyncProvider).control(device);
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

    testWidgets('a song dropped on a playlist in the sidebar is added to it', (
      tester,
    ) async {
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
      await gesture.up();
      await tester.pumpAndSettle();
      expect(playlist.trackIds, contains(paranoidAndroidTrackId));
      expect(
        find.text('Added "Paranoid Android" to "Late night".'),
        findsOneWidget,
      );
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
      expect(_inShelf(find.text('Play next')), findsOneWidget);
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

    testWidgets('an album found in a search, not in the library, plays on '
        'the device it is dropped on, as its page would play it', (
      tester,
    ) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await _search(tester, 'radiohead');

      final gesture = await _pickUp(tester, find.text('Pablo Honey').first);
      expect(_inShelf(find.text('Add to queue')), findsOneWidget);
      // Not before it is dropped.
      expect(server.previews, isEmpty);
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
        'on at its top; let go without moving, it is the menu', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, phone, server: server);
      await _openOkComputer(tester);

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Paranoid Android').first),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      expect(find.text('PLAY ON'), findsOneWidget);
      expect(find.text('This phone'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('Play next'), findsOneWidget);

      await tester.tap(find.text('studio-pc'));
      await tester.pumpAndSettle();
      expect(find.text('Play next'), findsNothing);
      expect(hub.commands.last['action'], 'play');
      expect(_titleOf(hub.commands.last), 'Paranoid Android');
      await tester.pump(_noticeGone);
    });

    testWidgets('moved while held, it drops on a row of the menu', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await _openOkComputer(tester);

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Paranoid Android').first),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(find.text('Add to queue')));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      // Into an empty queue, it plays.
      expect(find.text('Add to queue'), findsNothing);
      expect(
        _container(tester).read(playbackProvider).current?.track.title,
        'Paranoid Android',
      );
    });

    testWidgets('an album held in the library has the devices too, and '
        'moved, drops on one', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, phone, server: server);

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('OK Computer').first),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      expect(find.text('PLAY ON'), findsOneWidget);
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(find.text('studio-pc')));
      await tester.pump();
      await gesture.up();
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

    testWidgets('moved while held, it drops on a device', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, phone, server: server);
      await _openOkComputer(tester);

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Paranoid Android').first),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(find.text('studio-pc')));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(hub.commands.last['action'], 'play');
      await tester.pump(_noticeGone);
    });
  });
}
