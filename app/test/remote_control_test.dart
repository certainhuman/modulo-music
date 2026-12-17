// Controlling other devices and moving music between them, where it can go
// wrong: devices asleep, out of touch or held back by a browser, long
// queues, and answers that are late or never come. And that all of it is
// within a thumb's reach and is said to assistive technology.

import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart' show SemanticsAction, SemanticsNode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/device_moves.dart';
import 'package:modulo/devices/device_room.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/devices/playing_reporter.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
import 'package:modulo/shell/queue_view.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/devices/queue_window.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/widgets/motion.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// Long enough for changes to be told: they are gathered for a moment.
const told = Duration(milliseconds: 300);

ProviderContainer containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PlaybackState playbackOf(WidgetTester tester) =>
    containerOf(tester).read(playbackProvider);

PlaybackController controllerOf(WidgetTester tester) =>
    containerOf(tester).read(playbackProvider.notifier);

DevicesState devicesOf(WidgetTester tester) =>
    containerOf(tester).read(devicesProvider);

/// The state of a device playing "Paranoid Android", as when it has moved
/// there.
Map<String, dynamic> playingParanoid({
  bool playing = true,
  int durationMs = 240000,
  int positionMs = 0,
}) => {
  ...fakePlayerState(
    queue: [fakeQueueEntry(paranoidAndroidTrackId, 'Paranoid Android')],
    playing: playing,
    positionMs: positionMs,
  ),
  'duration_ms': durationMs,
};

/// Plays "Paranoid Android" on this device, by way of its page.
Future<void> playHere(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  // On the narrowest phone it is under the player's bar at first.
  await scrollTo(tester, find.text('Paranoid Android'));
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  await tester.pump(told);
}

/// Shows the devices where the player has them, unless they show
/// already: in the panel at a window's right, and on a phone in the full
/// player, which this opens.
Future<void> openDevices(WidgetTester tester) async {
  if (find.byType(DevicesList).evaluate().isNotEmpty) return;
  // A phone's mini player has their button only while another device is
  // controlled; otherwise it is in the full player.
  if (find.byType(DevicesButton).evaluate().isEmpty) {
    await tester.tap(find.byType(NowPlayingBar));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byType(DevicesButton).last);
  await tester.pumpAndSettle();
}

/// Closes the full player, as after choosing a device on a phone.
Future<void> closePlayer(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Close the player'));
  await tester.pumpAndSettle();
}

Finder inList(Finder matching) =>
    find.descendant(of: find.byType(DevicesList), matching: matching);

Finder inPlayer(Finder matching) =>
    find.descendant(of: find.byType(FullPlayer), matching: matching);

/// The device called [name] among the devices: all it says, as one thing.
Finder station(String name) => find
    .ancestor(
      of: inList(find.text(name)),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.button == true &&
            widget.excludeSemantics,
      ),
    )
    .first;

/// Whether the device called [name] is the one chosen: one away, or the one
/// controlled, showing its volume.
bool isChosen(WidgetTester tester, String name) =>
    tester.widget<Semantics>(station(name)).properties.selected ?? false;

/// Chooses the device called [name] among the devices, by tapping it,
/// unless it is chosen already: one away, or the one controlled. Any other,
/// tapped, would be controlled.
Future<void> choose(WidgetTester tester, String name) async {
  await openDevices(tester);
  if (isChosen(tester, name)) return;
  await tester.tap(
    find.descendant(of: station(name), matching: find.byType(InkWell)).first,
  );
  await tester.pumpAndSettle();
}

/// Taps the device called [name]: it takes control of one it can.
Future<void> tapDevice(WidgetTester tester, String name) async {
  await openDevices(tester);
  final round = find
      .descendant(of: station(name), matching: find.byType(InkWell))
      .first;
  await tester.ensureVisible(round);
  await tester.pumpAndSettle();
  await tester.tap(round);
  await tester.pumpAndSettle();
}

/// Taps [target] among the devices, scrolled into view first: the buttons
/// of the device chosen are under the devices, which can be further down
/// than the panel they are in shows.
Future<void> tapInList(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

/// Opens the menu of the device called [name]: right-clicked, or held on a
/// phone.
Future<void> openMenu(WidgetTester tester, String name) async {
  await openDevices(tester);
  final round = find
      .descendant(of: station(name), matching: find.byType(InkWell))
      .first;
  await tester.ensureVisible(round);
  await tester.pumpAndSettle();
  if (isPhone(tester.element(round))) {
    await tester.longPress(round);
  } else {
    await tester.tap(round, buttons: kSecondaryButton);
  }
  await tester.pumpAndSettle();
}

/// The entry saying [label] in the menu open: all of it, or a pattern.
Finder menuEntry(Pattern label) =>
    (label is String ? find.text(label) : find.textContaining(label)).last;

/// Opens the menu of the device called [name] and presses [label] in it.
Future<void> press(WidgetTester tester, String name, Pattern label) async {
  await openMenu(tester, name);
  await tester.tap(menuEntry(label));
  await tester.pumpAndSettle();
}

/// Moves the music in the player to the device called [name], from its
/// menu: `Play "<title>" on it`, and `instead` where it has music of its
/// own.
Future<void> moveTo(WidgetTester tester, String name) =>
    press(tester, name, RegExp(r'^Play ".*" on it( instead)?$'));

/// Has the app control the device with [id] without its list.
Future<void> control(WidgetTester tester, [String id = 'pc']) async {
  final container = containerOf(tester);
  final device = container.read(devicesProvider).devices[id]!;
  await container.read(deviceMovesProvider).control(device);
  await tester.pumpAndSettle();
}

/// Picks up what the device called [from] has, by its cover, and drops it
/// on the device called [to].
Future<void> dragSong(WidgetTester tester, String from, String to) async {
  await openDevices(tester);
  final cover = find.descendant(
    of: station(from),
    matching: find.byType(Draggable<DeviceSong>),
  );
  final target = find
      .descendant(of: station(to), matching: find.byType(InkWell))
      .first;
  final gesture = await tester.startGesture(tester.getCenter(cover));
  await gesture.moveBy(const Offset(0, -24));
  await tester.pump();
  await gesture.moveTo(tester.getCenter(target));
  await tester.pump();
  await gesture.up();
  await tester.pumpAndSettle();
}

/// A queue of [count] tracks, with [padding] more bytes to each.
List<Map<String, dynamic>> longQueue(int count, {int padding = 0}) => [
  for (var at = 0; at < count; at++)
    fakeQueueEntry('long-$at', 'Track $at', album: 'A${'a' * padding}'),
];

void main() {
  group('commands from other devices', () {
    testWidgets('a seek goes where it was asked', (tester) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices..setDevice('phone', name: 'Galaxy S24');
      await playHere(tester);

      hub.command('phone', 'seek', {'position_ms': 140000});
      await tester.pump();
      expect(app.engine.calls.last, 'seek 140000');
      // A day at the most, which every platform can count to.
      hub.command('phone', 'seek', {'position_ms': 1 << 50});
      await tester.pump();
      expect(app.engine.calls, contains('seek 86400000'));
    });

    testWidgets('one that waited while the device slept is not done, nor '
        'what waited behind it', (tester) async {
      final server = FakeServer();
      final hub = server.devices
        ..clock = tester.binding.clock.now
        ..setDevice('phone', name: 'Galaxy S24');
      final app = await pumpApp(tester, desktop, server: server);

      final sent = tester.binding.clock
          .now()
          .subtract(const Duration(seconds: 40))
          .millisecondsSinceEpoch;
      hub
        ..command('phone', 'play', {
          ...fakePlayerState(),
          'sent_at': sent,
          'answers': true,
        })
        ..command('phone', 'resume', {'sent_at': sent});
      await tester.pumpAndSettle();

      expect(app.engine.queue, isEmpty);
      expect(playbackOf(tester).current, isNull);
      expect(hub.answers.single['problem'], contains('asleep'));
      // Connected again, with the clocks compared afresh.
      await tester.pump();
      await tester.pumpAndSettle();
      expect(hub.connects, 2);

      hub.command('phone', 'play', {
        ...fakePlayerState(),
        'sent_at': tester.binding.clock.now().millisecondsSinceEpoch,
      });
      await tester.pumpAndSettle();
      expect(playbackOf(tester).current!.track.title, 'Lucky');
    });

    testWidgets("a server that doesn't date commands has them done", (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      app.server.devices
        ..setDevice('phone')
        ..command('phone', 'play', {...fakePlayerState(), 'sent_at': 5});
      await tester.pumpAndSettle();
      expect(playbackOf(tester).current!.track.title, 'Lucky');
    });

    testWidgets('are done in the order they came', (tester) async {
      final app = await pumpApp(tester, desktop);
      app.server.devices
        ..setDevice('phone')
        ..command('phone', 'play', fakePlayerState())
        ..command('phone', 'pause');
      await tester.pumpAndSettle();
      expect(app.engine.calls.last, 'pause');
      expect(playbackOf(tester).playing, isFalse);
    });

    testWidgets('are answered where that is asked, and only there', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices..setDevice('phone');

      hub.command('phone', 'pause');
      await tester.pumpAndSettle();
      expect(hub.answers, isEmpty);

      hub.command('phone', 'resume', {'answers': true});
      await tester.pumpAndSettle();
      expect(hub.answers.first['to'], 'phone');
      expect(hub.answers.first['re'], 'from-phone');
      expect(hub.answers.first.containsKey('problem'), isFalse);
      expect(hub.answers.last['problem'], 'It has nothing to play.');
    });

    testWidgets('a page never clicked says so rather than claiming to play', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      app.engine.blocked = true;
      final hub = app.server.devices..setDevice('phone', name: 'Galaxy S24');

      hub.command('phone', 'play', {...fakePlayerState(), 'answers': true});
      await tester.pumpAndSettle();
      await tester.pump(told);

      expect(playbackOf(tester).playing, isFalse);
      expect(hub.answers.last['problem'], PlaybackBlocked.message);
      expect(hub.states.last['error'], PlaybackBlocked.message);
      expect(hub.states.last['playing'], isFalse);
      // The player says why, as it would of music started here.
      expect(find.textContaining(PlaybackBlocked.message), findsWidgets);
      expect(find.byType(SnackBar), findsNothing);

      // Skipping would play without a sound.
      hub.command('phone', 'next', {'answers': true});
      await tester.pumpAndSettle();
      expect(app.engine.calls, isNot(contains('next')));
      expect(hub.answers.last['problem'], PlaybackBlocked.message);

      // Pressed here, it may.
      app.engine.blocked = false;
      await controllerOf(tester).resume();
      await tester.pumpAndSettle();
      expect(playbackOf(tester).playing, isTrue);
      expect(playbackOf(tester).error, isNull);
    });

    testWidgets('a computer with no sound output says so rather than claim '
        'to play, or skip', (tester) async {
      final app = await pumpApp(tester, desktop);
      app.engine.noOutput = true;
      final hub = app.server.devices..setDevice('phone', name: 'Galaxy S24');

      hub.command('phone', 'play', {...fakePlayerState(), 'answers': true});
      await tester.pumpAndSettle();
      await tester.pump(told);

      expect(playbackOf(tester).playing, isFalse);
      expect(hub.answers.last['problem'], NoAudioOutput.message);
      expect(hub.states.last['error'], NoAudioOutput.message);
      expect(find.textContaining(NoAudioOutput.message), findsWidgets);

      hub.command('phone', 'next', {'answers': true});
      await tester.pumpAndSettle();
      expect(app.engine.calls, isNot(contains('next')));
      expect(playbackOf(tester).index, 0);
      expect(hub.answers.last['problem'], NoAudioOutput.message);

      hub.command('phone', 'resume', {'answers': true});
      await tester.pumpAndSettle();
      expect(hub.answers.last['problem'], NoAudioOutput.message);

      // Once there is one, Play plays.
      app.engine.noOutput = false;
      hub.command('phone', 'resume', {'answers': true});
      await tester.pumpAndSettle();
      expect(playbackOf(tester).playing, isTrue);
      expect(playbackOf(tester).error, isNull);
      expect(hub.answers.last.containsKey('problem'), isFalse);
    });

    testWidgets('what fails just after it began is answered too', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices..setDevice('phone');
      hub.command('phone', 'play', {...fakePlayerState(), 'answers': true});
      await tester.pump();
      app.engine.reportDuration(const Duration(minutes: 4));
      await tester.pumpAndSettle();
      expect(playbackOf(tester).playing, isTrue);

      // As Android's refusal comes: an older server passes no errors on.
      app.engine.reportError('It was not let play.');
      await tester.pumpAndSettle();
      expect(hub.answers.last['problem'], 'It was not let play.');
    });

    testWidgets('played on once it may, no older failure is answered', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      app.engine.blocked = true;
      final hub = app.server.devices..setDevice('phone');
      hub.command('phone', 'play', fakePlayerState());
      await tester.pumpAndSettle();
      expect(playbackOf(tester).error, PlaybackBlocked.message);

      app.engine.blocked = false;
      hub.command('phone', 'resume', {'answers': true});
      await tester.pumpAndSettle();
      expect(playbackOf(tester).playing, isTrue);
      expect(hub.answers.single.containsKey('problem'), isFalse);
    });

    testWidgets('say in the player who started what plays here', (
      tester,
    ) async {
      final app = await pumpApp(tester, phone);
      app.server.devices
        ..setDevice('pc', name: 'studio-pc')
        ..command('pc', 'play', fakePlayerState());
      await tester.pumpAndSettle();

      // Said by the player, under the track, in place of who made it, and
      // not in passing.
      expect(
        find.descendant(
          of: find.byType(PlaysWhere),
          matching: find.text('Started from studio-pc'),
        ),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('but not once the person here presses Play', (tester) async {
      final app = await pumpApp(tester, phone);
      app.server.devices
        ..setDevice('pc', name: 'studio-pc')
        ..command('pc', 'play', fakePlayerState());
      await tester.pumpAndSettle();
      expect(find.text('Started from studio-pc'), findsOneWidget);
      await controllerOf(tester).pause();
      await tester.pumpAndSettle();
      await controllerOf(tester).resume();
      await tester.pumpAndSettle();
      expect(playbackOf(tester).playing, isTrue);
      expect(find.text('Started from studio-pc'), findsNothing);
    });

    testWidgets('what another device does here is not said in passing', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices..setDevice('phone', name: 'Galaxy S24');
      await playHere(tester);
      hub
        ..command('phone', 'repeat', {'mode': 'all'})
        ..command('phone', 'pause');
      await tester.pumpAndSettle();
      expect(playbackOf(tester).repeat, Repeat.all);
      expect(playbackOf(tester).playing, isFalse);

      hub.command('phone', 'resume');
      await tester.pumpAndSettle();
      expect(playbackOf(tester).playing, isTrue);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('act here without changing what the player controls', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState())
        ..setDevice('phone', name: 'Galaxy S24');
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await control(tester);

      hub
        ..command('phone', 'volume', {'level': 0.3})
        ..command('phone', 'pause');
      await tester.pumpAndSettle();
      await tester.pump(told);
      expect(app.engine.volume, 0.3);
      expect(app.engine.calls.last, 'pause');
      expect(playbackOf(tester).remote?.id, 'pc');
      expect(hub.states.last['playing'], isFalse);
      expect(hub.states.last['volume'], 0.3);
      expect(hub.commands, isEmpty);

      // Music starting here brings the player back, without a word.
      hub.command('phone', 'play', fakePlayerState(index: 1));
      await tester.pumpAndSettle();
      expect(playbackOf(tester).remote, isNull);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('music started from elsewhere while controlling', () {
    testWidgets('queued into nothing, it brings the player back', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState())
        ..setDevice('phone', name: 'Galaxy S24');
      final app = await pumpApp(tester, desktop, server: server);
      await control(tester);

      hub.command('phone', 'enqueue', {
        'items': [fakeQueueEntry('queued', 'Airbag')],
      });
      await tester.pumpAndSettle();
      expect(app.engine.queue, hasLength(1));
      expect(playbackOf(tester).remote, isNull);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('asked to while controlling', () {
    testWidgets('radio that finds nothing leaves the player controlling', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState())
        ..setDevice('phone', name: 'Galaxy S24');
      await pumpApp(tester, desktop, server: server);
      await control(tester);
      server.radioItems = [];

      hub.command('phone', 'start_radio', {
        'station': {
          'seed': const TrackSeed('nothing-like-it').toJson(),
          'title': 'Nothing like it',
        },
        'answers': true,
      });
      await tester.pumpAndSettle();
      expect(playbackOf(tester).remote?.id, 'pc');
      expect(hub.answers.last['problem'], isNotNull);
    });

    testWidgets('music moved here paused brings the player back', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState())
        ..setDevice('phone', name: 'Galaxy S24');
      await pumpApp(tester, desktop, server: server);
      await control(tester);

      hub.command('phone', 'play', fakePlayerState(playing: false));
      await tester.pumpAndSettle();
      expect(playbackOf(tester).remote, isNull);
      expect(playbackOf(tester).playing, isFalse);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('a slow connection', () {
    testWidgets('has longer to answer a long queue moved', (tester) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('phone')
        ..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      hub.command(
        'phone',
        'play',
        fakePlayerState(queue: longQueue(1500, padding: 600)),
      );
      await tester.pumpAndSettle();
      await tester.pump(told);

      final container = containerOf(tester);
      await container
          .read(deviceMovesProvider)
          .moveTo(container.read(devicesProvider).devices['pc']!);
      // 900 KiB, up and down again, at a megabit or two.
      await tester.pump(const Duration(seconds: 15));
      expect(devicesOf(tester).moving, isNotNull);

      await tester.pump(const Duration(seconds: 20));
      await tester.pumpAndSettle();
      expect(devicesOf(tester).moving, isNull);
    });

    testWidgets('a long queue that took a while to come is still played', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices
        ..clock = tester.binding.clock.now
        ..setDevice('phone');
      await pumpApp(tester, desktop, server: server);

      hub.command('phone', 'play', {
        ...fakePlayerState(queue: longQueue(1000, padding: 600)),
        'sent_at': tester.binding.clock
            .now()
            .subtract(const Duration(seconds: 20))
            .millisecondsSinceEpoch,
      });
      await tester.pumpAndSettle();
      expect(playbackOf(tester).current?.track.id, 'long-0');
    });
  });

  group('long queues', () {
    testWidgets('are told as much of as the server takes, and places in '
        'that mean the right tracks', (tester) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices..setDevice('phone');
      hub.command(
        'phone',
        'play',
        fakePlayerState(queue: longQueue(3000), index: 2500),
      );
      await tester.pumpAndSettle();
      await tester.pump(told);

      final state = hub.states.last;
      final queue = state['queue'] as List<dynamic>;
      expect(queue, hasLength(QueueWindow.mostTracks));
      final index = state['index'] as int;
      expect(queue[index]['track']['title'], 'Track 2500');

      // By where it is in what was told.
      hub.command('phone', 'jump', {
        'index': index + 2,
        'queue_version': state['queue_version'],
      });
      await tester.pump();
      expect(app.engine.calls.last, 'jump 2502');
    });

    testWidgets('with tags that make them big still fit in a frame', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices..setDevice('phone');
      hub.command(
        'phone',
        'play',
        fakePlayerState(queue: longQueue(1500, padding: 600)),
      );
      await tester.pumpAndSettle();
      await tester.pump(told);

      for (final state in hub.states) {
        final frame = utf8.encode(
          jsonEncode({'type': 'state', 'state': state}),
        );
        expect(frame.length, lessThan(1 << 20));
      }
      expect(hub.states.last['queue'], isNotEmpty);
    });

    testWidgets('another part is told, as another queue, as it plays on', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices..setDevice('phone');
      hub.command('phone', 'play', fakePlayerState(queue: longQueue(3000)));
      await tester.pumpAndSettle();
      await tester.pump(told);
      final before = hub.states.last['queue_version'] as int;

      await controllerOf(tester).jumpTo(1990);
      await tester.pumpAndSettle();
      await tester.pump(told);
      final after = hub.states.last;
      expect(after['queue_version'], greaterThan(before));
      expect(
        (after['queue'] as List<dynamic>)[after['index'] as int]['track']['id'],
        'long-1990',
      );
    });

    testWidgets('queued on another device go in lots, the order kept', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await control(tester);

      await controllerOf(tester).enqueue([
        for (final entry in longQueue(1500, padding: 700))
          queueItemFromJson(entry)!,
      ], next: true);

      final lots = hub.commands;
      expect(lots.length, greaterThan(1));
      // Each to play next goes in ahead of the one before it.
      final ids = [
        for (final lot in lots.reversed)
          for (final entry in lot['items'] as List<dynamic>)
            entry['track']['id'],
      ];
      expect(ids, [for (var at = 0; at < 1500; at++) 'long-$at']);
      for (final lot in lots) {
        expect(utf8.encode(jsonEncode(lot)).length, lessThan(1 << 20));
      }
      hub.answer(lots.first);
      await tester.pumpAndSettle();
    });

    testWidgets('queued next into nothing, they start with the first', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await control(tester);

      await controllerOf(tester).enqueue([
        for (final entry in longQueue(1500, padding: 700))
          queueItemFromJson(entry)!,
      ], next: true);
      final lots = hub.commands;
      expect(lots.length, greaterThan(1));
      // The first starts it playing, and each after it goes at the end.
      expect(
        (lots.first['items'] as List<dynamic>).first['track']['id'],
        'long-0',
      );
      expect(lots.first['next'], isTrue);
      for (final lot in lots.skip(1)) {
        expect(lot['next'], isFalse);
      }
      hub.answer(lots.first);
      await tester.pumpAndSettle();
    });

    testWidgets('a place in a queue changed since is found by its track, or '
        'refused', (tester) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices..setDevice('phone');
      hub.command('phone', 'play', fakePlayerState(queue: longQueue(5)));
      await tester.pumpAndSettle();
      await tester.pump(told);
      final version = hub.states.last['queue_version'] as int;

      hub.command('phone', 'remove', {
        'index': 1,
        'queue_version': version,
        'track': 'long-1',
      });
      await tester.pump();
      expect(app.engine.calls.last, 'remove 1');

      // Sent straight after, knowing nothing of the new count.
      hub.command('phone', 'remove', {
        'index': 2,
        'queue_version': version,
        'track': 'long-3',
      });
      await tester.pump();
      expect(app.engine.calls.last, 'remove 2');

      hub.command('phone', 'remove', {
        'index': 1,
        'queue_version': version,
        'track': 'long-9',
        'answers': true,
      });
      await tester.pump();
      expect(app.engine.calls.last, 'remove 2');
      expect(hub.answers.last['problem'], contains('queue has changed'));
    });
  });

  group('moving a track in the queue', () {
    testWidgets('asked of this device, the track moves', (tester) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices..setDevice('phone');
      hub.command('phone', 'play', fakePlayerState(queue: longQueue(5)));
      await tester.pumpAndSettle();
      await tester.pump(told);
      final version = hub.states.last['queue_version'] as int;

      hub.command('phone', 'move', {
        'from_index': 3,
        'to_index': 1,
        'queue_version': version,
        'track': 'long-3',
        'answers': true,
      });
      await tester.pump();
      expect(app.engine.calls.last, 'move 3 1');
      expect(
        [for (final item in playbackOf(tester).queue) item.track.id],
        ['long-0', 'long-3', 'long-1', 'long-2', 'long-4'],
      );
      expect(hub.answers.where((answer) => answer['problem'] != null), isEmpty);
    });

    testWidgets('asked of another device, its places are told apart from '
        'the devices it is from and to', (tester) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices
        ..setDevice('pc', state: fakePlayerState(queue: longQueue(5)));
      await tester.pumpAndSettle();
      await control(tester);

      await controllerOf(tester).moveInQueue(3, 1);
      await tester.pump();
      final move = hub.commands.last;
      expect(move['action'], 'move');
      expect(move['to'], 'pc');
      expect(move['from_index'], 3);
      expect(move['to_index'], 1);
      expect(move['track'], 'long-3');
      expect(app.engine.calls, isNot(contains('move 3 1')));
    });
  });

  group('the channel', () {
    testWidgets('ended as soon as it opens, it is tried less and less often', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices;
      expect(hub.connects, 1);

      hub.channel!.drop();
      await tester.pump(const Duration(seconds: 3));
      expect(hub.connects, 2);
      hub.channel!.drop();
      await tester.pump(const Duration(seconds: 3));
      expect(hub.connects, 2);
      await tester.pump(const Duration(seconds: 3));
      expect(hub.connects, 3);

      // One that lasted starts the waits again.
      await tester.pump(const Duration(seconds: 11));
      hub.channel!.drop();
      await tester.pump(const Duration(seconds: 3));
      expect(hub.connects, 4);
    });

    testWidgets('open again, it is told the queue again, paused or not', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      final hub = app.server.devices;
      await playHere(tester);
      await controllerOf(tester).pause();
      await tester.pumpAndSettle();
      await tester.pump(told);
      final before = hub.states.length;

      hub.channel!.drop();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(hub.states.length, greaterThan(before));
      expect(hub.states.last['queue'], hasLength(1));
    });

    testWidgets('out of touch too long is said, and Play stays meant for '
        'that device', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await controllerOf(tester).pause();
      await tester.pumpAndSettle();
      await control(tester);
      app.engine.calls.clear();

      hub.setDevice('pc', online: false, state: fakePlayerState());
      await tester.pumpAndSettle();
      expect(devicesSaying('Reconnecting to studio-pc…'), findsWidgets);

      await controllerOf(tester).resume();
      await tester.pumpAndSettle();
      expect(app.engine.calls, isEmpty);
      expect(find.textContaining('Lost touch with'), findsOneWidget);

      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      // Its devices button breaks off, in the color of something wrong.
      expect(devicesSaying("Can't reach studio-pc"), findsWidgets);
      expect(
        find.descendant(
          of: find.byType(DevicesButton).first,
          matching: find.byIcon(Icons.link_off),
        ),
        findsOneWidget,
      );

      hub.setDevice('pc', state: fakePlayerState());
      await tester.pumpAndSettle();
      expect(devicesSaying('Playing on studio-pc'), findsWidgets);
    });

    group('played here from where it went out of touch', () {
      /// Controls studio-pc, which then goes out of touch while playing,
      /// and plays what it had here from where it was last heard.
      Future<TestApp> takeItHere(WidgetTester tester, FakeServer server) async {
        final hub = server.devices
          ..setDevice('pc', state: fakePlayerState(positionMs: 30000));
        final app = await pumpApp(tester, desktop, server: server);
        await control(tester);
        hub.setDevice(
          'pc',
          online: false,
          state: fakePlayerState(positionMs: 30000),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 31));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Play it here from'));
        await tester.pumpAndSettle();
        app.engine.reportPosition(
          app.engine.openedAt + const Duration(milliseconds: 500),
        );
        await tester.pumpAndSettle();
        expect(playbackOf(tester).remote, isNull);
        // Nothing can reach it yet.
        expect(hub.commands, isEmpty);
        return app;
      }

      testWidgets('back and still playing it there, it is paused', (
        tester,
      ) async {
        final server = FakeServer();
        await takeItHere(tester, server);
        final hub = server.devices;
        // What the server says of it as it connects is what it said before
        // it went, which does not count.
        hub.setDevice(
          'pc',
          state: fakePlayerState(positionMs: 30000),
          updatedAgo: const Duration(minutes: 2),
        );
        await tester.pumpAndSettle();
        expect(hub.commands, isEmpty);
        // What it says once back, a song further on in the same queue.
        hub.setDevice('pc', state: fakePlayerState(index: 1));
        await tester.pumpAndSettle();
        expect(hub.commands.single['action'], 'pause');
        expect(hub.commands.single['to'], 'pc');
        // Once: what it says after that is its own.
        hub.setDevice('pc', state: fakePlayerState(index: 1));
        await tester.pumpAndSettle();
        expect(hub.commands, hasLength(1));
      });

      testWidgets('back playing something else, it is left be', (tester) async {
        final server = FakeServer();
        await takeItHere(tester, server);
        final hub = server.devices;
        hub.setDevice(
          'pc',
          state: fakePlayerState(
            queue: [fakeQueueEntry('other-1', 'Something else')],
          ),
        );
        await tester.pumpAndSettle();
        expect(hub.commands, isEmpty);
      });
    });

    testWidgets('a device signed out is left, and said', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await control(tester);
      hub.remove('pc');
      await tester.pumpAndSettle();
      expect(playbackOf(tester).remote, isNull);
      expect(
        find.text('studio-pc was signed out. Back to this device.'),
        findsOneWidget,
      );
    });
  });

  group('what plays here', () {
    /// Plays three songs here, from the first.
    Future<TestApp> playThree(WidgetTester tester) async {
      final app = await pumpApp(tester, desktop);
      app.server.devices.setDevice('phone', name: 'Galaxy S24');
      await controllerOf(tester).playList(
        queueFromJson([
          fakeQueueEntry('song-1', 'One'),
          fakeQueueEntry('song-2', 'Two'),
          fakeQueueEntry('song-3', 'Three'),
        ]),
        startAt: 0,
      );
      await tester.pump(told);
      return app;
    }

    testWidgets('a song begun reaches the others at once, though the engine '
        'says it is a moment before its start', (tester) async {
      // Refused, the others heard of the song only when this device next
      // said where it was: half a minute later.
      final app = await playThree(tester);
      final hub = app.server.devices;
      app.engine.reportPosition(const Duration(seconds: 239));
      await tester.pump(told);

      app.engine.finishTrack();
      app.engine.reportPosition(const Duration(milliseconds: -19));
      var waited = Duration.zero;
      const step = Duration(milliseconds: 50);
      while (!hub.taken.any((state) => state['index'] == 1) &&
          waited < PlayingReporter.heartbeat * 2) {
        await tester.pump(step);
        waited += step;
      }
      expect(waited, lessThanOrEqualTo(PlayingReporter.settle));
      expect(hub.refused, isEmpty);
      expect(hub.taken.last['position_ms'], 0);
    });

    testWidgets('refused, it is told in full the next time', (tester) async {
      final app = await playThree(tester);
      final hub = app.server.devices;
      var refuse = true;
      hub.refuseState = (_) => refuse;

      await controllerOf(tester).playList(
        queueFromJson([
          fakeQueueEntry('song-4', 'Four'),
          fakeQueueEntry('song-5', 'Five'),
        ]),
        startAt: 0,
      );
      await tester.pump(told);
      expect(hub.refused.last['queue'], hasLength(2));

      // The server never had the new queue, so the next word brings it.
      refuse = false;
      await controllerOf(tester).pause();
      await tester.pump(told);
      expect(hub.taken.last['playing'], isFalse);
      expect(hub.taken.last['queue'], hasLength(2));
    });
  });

  group('moving music', () {
    testWidgets('does not count a target as playing until it is open', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');

      // Asked to play, which is all that says.
      hub.setDevice('pc', state: playingParanoid(durationMs: 0));
      await tester.pumpAndSettle();
      expect(app.engine.calls, isNot(contains('pause')));
      expect(devicesOf(tester).moving, isNotNull);

      // Under way, as a stream with no length says it.
      hub.setDevice(
        'pc',
        state: playingParanoid(durationMs: 0, positionMs: 400),
      );
      await tester.pumpAndSettle();
      // And has held there.
      expect(app.engine.calls, isNot(contains('pause')));
      await tester.pump(DeviceMoves.holdsFor);
      await tester.pumpAndSettle();
      expect(app.engine.calls, contains('pause'));
      expect(devicesOf(tester).moving, isNull);
      expect(playbackOf(tester).remote?.id, 'pc');
    });

    testWidgets('does not count playing that stops again straight away', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');

      // As Android does with an app it will not let play: an older one
      // says only this.
      hub.setDevice('pc', state: playingParanoid());
      await tester.pump(const Duration(milliseconds: 300));
      hub.setDevice('pc', state: playingParanoid(playing: false));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(app.engine.calls, isNot(contains('pause')));
      expect(devicesOf(tester).moving, isNull);
      expect(playbackOf(tester).remote, isNull);
      expect(find.textContaining('paused right away'), findsOneWidget);
    });

    testWidgets('to a device that never answers plays on here, and calls '
        'off what was sent', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');

      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(app.engine.calls, isNot(contains('pause')));
      expect(playbackOf(tester).remote, isNull);
      expect(playbackOf(tester).playing, isTrue);
      expect(hub.commands.map((c) => c['action']), ['play', 'pause']);
      expect(
        find.textContaining("Couldn't move to studio-pc."),
        findsOneWidget,
      );
      expect(find.textContaining('Still playing here.'), findsOneWidget);
    });

    testWidgets('called off, it is paused again if it starts late', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');
      final at = hub.commands.first['position_ms'] as int;
      await tester.pump(const Duration(seconds: 9));

      // An app from before commands went in turns takes in the pause while
      // it opens the music, and then plays: as it wakes, minutes later.
      await tester.pump(const Duration(minutes: 3));
      hub.setDevice(
        'pc',
        state: playingParanoid(durationMs: 0, playing: false),
      );
      await tester.pump(told);
      expect(hub.commands.map((c) => c['action']), ['play', 'pause']);
      hub.setDevice('pc', state: playingParanoid(positionMs: at));
      await tester.pump(told);
      expect(hub.commands.map((c) => c['action']), ['play', 'pause', 'pause']);
      expect(playbackOf(tester).playing, isTrue);

      // Played there after that, it is meant.
      hub.setDevice('pc', state: playingParanoid(playing: false));
      hub.setDevice('pc', state: playingParanoid(positionMs: at));
      await tester.pump(told);
      expect(hub.commands, hasLength(3));
    });

    testWidgets('called off once open there, it can be played there', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');
      final at = hub.commands.first['position_ms'] as int;

      // As Android leaves what it refuses, until Play is pressed on it.
      hub.setDevice(
        'pc',
        state: playingParanoid(playing: false, positionMs: at),
      );
      await tester.pump(const Duration(seconds: 36));
      final asked = hub.commands.length;
      hub.setDevice('pc', state: playingParanoid(positionMs: at));
      await tester.pump(told);
      expect(hub.commands, hasLength(asked));
    });

    testWidgets('called off, what else it plays is left alone', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');
      final at = hub.commands.first['position_ms'] as int;
      await tester.pump(const Duration(seconds: 9));

      hub.setDevice('pc', state: playingParanoid(positionMs: at + 60000));
      await tester.pump(told);
      // Playing on, it passes that place.
      hub.setDevice('pc', state: playingParanoid(positionMs: at + 1000));
      await tester.pump(told);
      expect(hub.commands, hasLength(2));
    });

    testWidgets('called off and moved again, it is meant', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      await moveTo(tester, 'studio-pc');
      final at = hub.commands.last['position_ms'] as int;

      hub.setDevice('pc', state: playingParanoid(positionMs: at));
      await tester.pump(DeviceMoves.holdsFor);
      await tester.pumpAndSettle();
      expect(hub.commands.map((c) => c['action']), ['play', 'pause', 'play']);
      expect(playbackOf(tester).remote?.id, 'pc');
    });

    testWidgets('to a device that answers it cannot plays on here, saying '
        'why', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');

      hub.answer(hub.commands.first, problem: PlaybackBlocked.message);
      await tester.pumpAndSettle();
      expect(app.engine.calls, isNot(contains('pause')));
      expect(find.textContaining(PlaybackBlocked.message), findsOneWidget);
      expect(playbackOf(tester).remote, isNull);
    });

    testWidgets('to a device that fails as it starts plays on here', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');

      hub.setDevice(
        'pc',
        state: {...playingParanoid(playing: false), 'error': 'No audio.'},
      );
      await tester.pumpAndSettle();
      expect(app.engine.calls, isNot(contains('pause')));
      expect(find.textContaining('No audio.'), findsOneWidget);
    });

    testWidgets('a slow start is waited for once it has answered', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');

      hub.answer(hub.commands.first);
      await tester.pump(const Duration(seconds: 20));
      expect(devicesOf(tester).moving, isNotNull);
      expect(app.engine.calls, isNot(contains('pause')));

      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      expect(devicesOf(tester).moving, isNull);
      expect(find.textContaining("It didn't start there."), findsOneWidget);
    });

    testWidgets('paused on its way, it is paused where it gets to', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');

      await controllerOf(tester).pause();
      await tester.pumpAndSettle();
      hub.setDevice('pc', state: playingParanoid());
      await tester.pumpAndSettle();
      await tester.pump(DeviceMoves.holdsFor);
      await tester.pumpAndSettle();
      expect(hub.commands.last['action'], 'pause');
      expect(hub.commands.last['to'], 'pc');
      expect(playbackOf(tester).playing, isFalse);
    });

    testWidgets('paused music moves paused', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await controllerOf(tester).pause();
      await tester.pumpAndSettle();

      await moveTo(tester, 'studio-pc');
      expect(hub.commands.single['playing'], isFalse);
      hub.setDevice('pc', state: playingParanoid(playing: false));
      await tester.pumpAndSettle();
      expect(devicesSaying('Paused on studio-pc'), findsWidgets);
    });

    testWidgets('from one device to another pauses the first once the '
        'second plays', (tester) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState(positionMs: 30000))
        ..setDevice('tablet', name: 'Kitchen tablet');
      await pumpApp(tester, desktop, server: server);
      await control(tester);
      await moveTo(tester, 'Kitchen tablet');

      expect(hub.commands.single['to'], 'tablet');
      expect(hub.commands.single['position_ms'], greaterThanOrEqualTo(30000));
      hub.setDevice(
        'tablet',
        name: 'Kitchen tablet',
        state: fakePlayerState(positionMs: 30000),
      );
      await tester.pumpAndSettle();
      await tester.pump(DeviceMoves.holdsFor);
      await tester.pumpAndSettle();
      expect(hub.commands.last['action'], 'pause');
      expect(hub.commands.last['to'], 'pc');
      expect(playbackOf(tester).remote?.id, 'tablet');
    });

    testWidgets('This device brings back what went from it, paused or not', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');
      hub.setDevice('pc', state: playingParanoid());
      await tester.pumpAndSettle();
      await tester.pump(DeviceMoves.holdsFor);
      await tester.pumpAndSettle();

      hub.setDevice(
        'pc',
        state: playingParanoid(playing: false, positionMs: 90000),
      );
      await tester.pumpAndSettle();
      // Paused there, it comes back paused, as its menu says, from where it
      // was paused.
      await press(tester, 'This device', 'Bring "Paranoid Android" here');

      expect(playbackOf(tester).remote, isNull);
      expect(playbackOf(tester).playing, isFalse);
      expect(app.engine.openedAt, const Duration(seconds: 90));
    });

    testWidgets('This device takes what plays on the one controlled', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState(positionMs: 61000));
      final app = await pumpApp(tester, desktop, server: server);
      await control(tester);
      await press(tester, 'This device', RegExp(r'^Play ".*" here$'));

      expect(playbackOf(tester).remote, isNull);
      expect(app.engine.queue, hasLength(2));
      expect(hub.commands, isEmpty);
      // From where it was there as it was asked for.
      final opened = app.engine.openedAt;
      expect(opened, greaterThan(const Duration(seconds: 61)));
      app.engine.reportPosition(opened + const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      app.engine.reportPosition(opened + const Duration(milliseconds: 1100));
      await tester.pumpAndSettle();
      expect(hub.commands.single['action'], 'pause');
    });

    testWidgets('with both playing, going back stops neither', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      // Playing something of its own, it is controlled, nothing moved.
      await press(tester, 'studio-pc', 'Control');
      expect(playbackOf(tester).remote?.id, 'pc');
      await press(tester, 'This device', 'Stop controlling studio-pc');

      expect(playbackOf(tester).remote, isNull);
      expect(app.engine.calls, isNot(contains('pause')));
      expect(hub.commands, isEmpty);
      expect(playbackOf(tester).current!.track.title, 'Paranoid Android');
      expect(playbackOf(tester).playing, isTrue);
    });

    testWidgets('here, what cannot play here never pauses it there', (
      tester,
    ) async {
      final entry = fakeQueueEntry('streamed', 'Only streamed');
      (entry['track'] as Map<String, dynamic>)['renditions'] = <Object>[];
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState(queue: [entry]));
      final app = await pumpApp(tester, desktop, server: server);
      await control(tester);
      await press(tester, 'This device', RegExp(r'^Play ".*" here$'));

      expect(app.engine.queue, isEmpty);
      expect(hub.commands, isEmpty);
      expect(playbackOf(tester).remote?.id, 'pc');
      expect(find.textContaining("can't be played here"), findsOneWidget);
    });

    testWidgets('here, what cannot play leaves what plays here alongside '
        'alone', (tester) async {
      final entry = fakeQueueEntry('streamed', 'Only streamed');
      (entry['track'] as Map<String, dynamic>)['renditions'] = <Object>[];
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState(queue: [entry]));
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await control(tester);
      await press(tester, 'This device', 'Play "Only streamed" here');

      expect(app.engine.calls, isNot(contains('pause')));
      expect(controllerOf(tester).localState.playing, isTrue);
      expect(playbackOf(tester).remote?.id, 'pc');
    });

    testWidgets('here, what fails as it starts goes back to controlling it', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      final app = await pumpApp(tester, desktop, server: server);
      await control(tester);
      await press(tester, 'This device', RegExp(r'^Play ".*" here$'));

      app.engine.reportError('The decoder gave up.');
      await tester.pumpAndSettle();
      expect(hub.commands, isEmpty);
      expect(app.engine.calls.last, 'pause');
      expect(playbackOf(tester).remote?.id, 'pc');
      expect(
        find.textContaining('Still playing on studio-pc.'),
        findsOneWidget,
      );
    });

    testWidgets('a paused queue of its own can be controlled without moving', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState(playing: false));
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await tapDevice(tester, 'studio-pc');

      expect(hub.commands, isEmpty);
      expect(app.engine.calls, isNot(contains('pause')));
      expect(playbackOf(tester).remote?.id, 'pc');
    });

    testWidgets('replacing what plays is asked for by name', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await press(tester, 'studio-pc', 'Play "Paranoid Android" on it instead');
      expect(hub.commands.single['action'], 'play');

      // Not answered, what it plays of its own is left to play.
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(hub.commands, hasLength(1));
    });

    testWidgets('the queue playing here can go where its song waits, as '
        'where it came from, and that one\'s can come here', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final hub = server.devices
        ..setDevice(
          'pc',
          state: fakePlayerState(
            queue: [fakeQueueEntry(paranoidAndroidTrackId, 'Paranoid Android')],
            positionMs: 5000,
            playing: false,
          ),
        );
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await openMenu(tester, 'studio-pc');
      // Each way, as a move takes the whole queue: not "instead" of a song
      // that is the same.
      expect(find.text('Play "Paranoid Android" here'), findsOneWidget);
      expect(find.text('Play "Paranoid Android" on it instead'), findsNothing);
      await tester.tap(menuEntry('Play "Paranoid Android" on it'));
      await tester.pumpAndSettle();
      final play = hub.commands.single;
      expect(play['action'], 'play');
      expect(play['playing'], isTrue);
      // The album, not the one song.
      expect(play['queue'], hasLength(greaterThan(1)));
    });

    testWidgets('chosen again on its way, the first is called off', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc')
        ..setDevice('tablet', name: 'Kitchen tablet');
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');
      await moveTo(tester, 'Kitchen tablet');

      expect(
        [for (final c in hub.commands) (c['to'], c['action'])],
        [('pc', 'play'), ('pc', 'pause'), ('tablet', 'play')],
      );
      hub.setDevice('tablet', name: 'Kitchen tablet', state: playingParanoid());
      await tester.pumpAndSettle();
      await tester.pump(DeviceMoves.holdsFor);
      await tester.pumpAndSettle();
      expect(playbackOf(tester).remote?.id, 'tablet');
    });

    testWidgets('controlling stops by the end of the name in the bar', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await control(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byTooltip('Stop controlling studio-pc'),
        ),
      );
      await tester.pumpAndSettle();
      expect(playbackOf(tester).remote, isNull);
      expect(hub.commands, isEmpty);
    });

    testWidgets('can be canceled on its way', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      final app = await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');
      // By the end of the device's name in the bar.
      await tester.tap(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byTooltip('Cancel moving'),
        ),
      );
      await tester.pumpAndSettle();

      expect(hub.commands.last['action'], 'pause');
      expect(devicesOf(tester).moving, isNull);
      expect(app.engine.calls, isNot(contains('pause')));
      expect(playbackOf(tester).remote, isNull);
    });

    testWidgets('onto an empty device controlled, what waits here can go', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await controllerOf(tester).pause();
      await tester.pumpAndSettle();
      await control(tester);
      expect(find.text('Controlling studio-pc'), findsOneWidget);

      await openDevices(tester);
      expect(
        inList(find.text('Music you play will play on studio-pc.')),
        findsOneWidget,
      );
      // Asked for by name, from its buttons.
      await press(tester, 'studio-pc', 'Play "Paranoid Android" on it');
      expect(hub.commands.single['action'], 'play');
      expect(hub.commands.single['playing'], isFalse);
    });

    testWidgets('a song can be dragged from one device onto another', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);
      await openDevices(tester);
      await dragSong(tester, 'This device', 'studio-pc');
      expect(hub.commands.single['action'], 'play');
      expect(hub.commands.single['playing'], isTrue);
    });
  });

  group('answering at once', () {
    testWidgets('next shows straight away, and an older word does not flick '
        'it back', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await control(tester);

      await controllerOf(tester).next();
      await tester.pump();
      expect(playbackOf(tester).current!.track.title, 'The Tourist');

      // Sent before it heard.
      hub.setDevice('pc', state: fakePlayerState(positionMs: 20000));
      await tester.pump();
      await tester.pump();
      expect(playbackOf(tester).current!.track.title, 'The Tourist');

      await tester.pump(const Duration(seconds: 3));
      expect(playbackOf(tester).current!.track.title, 'Lucky');
    });

    testWidgets('previous, seek, shuffle and repeat show straight away', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice(
          'pc',
          state: fakePlayerState(index: 1, positionMs: 1000, playing: false),
        );
      await pumpApp(tester, desktop, server: server);
      await control(tester);
      final controller = controllerOf(tester);

      await controller.previous();
      await controller.toggleShuffle();
      await controller.setRepeat(Repeat.all);
      await controller.seek(const Duration(seconds: 70));
      await tester.pump();
      final shown = playbackOf(tester);
      expect(shown.index, 0);
      expect(shown.shuffled, isTrue);
      expect(shown.repeat, Repeat.all);
      expect(shown.remote!.state!.position, const Duration(seconds: 70));
      hub.setDevice('pc', state: fakePlayerState());
      await tester.pumpAndSettle();
    });

    testWidgets('a slow answer is shown to be waited for, and none is said', (
      tester,
    ) async {
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await control(tester);

      await controllerOf(tester).pause();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();
      expect(devicesSaying('Waiting for studio-pc…'), findsWidgets);

      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
      expect(find.textContaining("didn't answer"), findsOneWidget);
      expect(find.text('Waiting for studio-pc…'), findsNothing);
      // Shown as it is, not as was hoped.
      expect(playbackOf(tester).playing, isTrue);
    });

    testWidgets('a problem answered undoes the guess and says why', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await control(tester);

      await controllerOf(tester).next();
      await tester.pump();
      hub.answer(hub.commands.single, problem: 'No audio.');
      await tester.pumpAndSettle();
      expect(playbackOf(tester).index, 0);
      expect(
        find.text("studio-pc couldn't do that. No audio."),
        findsOneWidget,
      );
    });

    testWidgets("the other device's failure to play shows in the player", (
      tester,
    ) async {
      final server = FakeServer();
      server.devices.setDevice(
        'pc',
        state: {...fakePlayerState(playing: false), 'error': 'No audio.'},
      );
      await pumpApp(tester, desktop, server: server);
      await control(tester);
      expect(find.text('Could not play: No audio.'), findsOneWidget);
    });
  });

  group('volume', () {
    testWidgets('a pause or an older word does not pull it back', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState(volume: 0.4));
      await pumpApp(tester, desktop, server: server);
      await control(tester);
      final container = containerOf(tester);

      container.read(volumeProvider.notifier).set(0.9);
      await controllerOf(tester).pause();
      await tester.pump();
      expect(container.read(volumeProvider), 0.9);

      hub.setDevice('pc', state: fakePlayerState(volume: 0.5));
      await tester.pump();
      await tester.pump();
      expect(container.read(volumeProvider), 0.9);
    });

    testWidgets('a drag is sent a few times, ending where it ended', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await control(tester);
      final volume = containerOf(tester).read(volumeProvider.notifier);

      for (var step = 0; step <= 60; step++) {
        volume.set(1 - step / 100);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(const Duration(milliseconds: 200));
      final sent = hub.commands.where((c) => c['action'] == 'volume').toList();
      expect(sent.length, lessThan(15));
      expect(sent.last['level'], closeTo(0.4, 0.001));
    });

    testWidgets("another device's leaves nothing of itself on coming back", (
      tester,
    ) async {
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState(volume: 0.5));
      await pumpApp(tester, phone, server: server);
      await playHere(tester);
      await control(tester);
      // With the device controlled, chosen, and the only one: the player's
      // seek bar is folded away under the devices.
      await choose(tester, 'studio-pc');
      expect(inList(find.byType(Slider)), findsOneWidget);
      expect(inPlayer(find.byType(Slider)), findsOneWidget);

      controllerOf(tester).controlThisDevice();
      await tester.pumpAndSettle();
      expect(isChosen(tester, 'studio-pc'), isTrue);
      expect(inList(find.byType(Slider)), findsNothing);
    });

    testWidgets('a phone turned down from elsewhere can be turned back up', (
      tester,
    ) async {
      final app = await pumpApp(tester, phone);
      app.server.devices.setDevice('pc');
      await playHere(tester);
      app.server.devices.command('pc', 'volume', {'level': 0.1});
      await tester.pumpAndSettle();
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      // The player itself has only the seek bar.
      expect(inPlayer(find.byType(Slider)), findsOneWidget);

      // The volume is with this device among the devices, chosen, once
      // what was said of the other device turning it down has gone from
      // over their button.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await choose(tester, 'This phone');
      final volume = inList(find.byType(Slider));
      expect(volume, findsOneWidget);
      tester.widget<Slider>(volume).onChanged!(1);
      await tester.pumpAndSettle();
      expect(app.engine.volume, 1);
      // It stays until the list goes, not going from under the finger.
      expect(inList(find.byType(Slider)), findsOneWidget);
    });
  });

  group('within reach', () {
    testWidgets('the devices are on the mini player while another is '
        'controlled', (tester) async {
      final app = await pumpApp(tester, phone);
      await playHere(tester);
      final button = find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byType(DevicesButton),
      );
      expect(button, findsNothing);

      // Others to choose are not enough: they are in the full player.
      app.server.devices.setDevice('pc', state: fakePlayerState());
      await tester.pumpAndSettle();
      expect(button, findsNothing);

      await control(tester);
      expect(button, findsOneWidget);
      final size = tester.getSize(button);
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(DevicesList), findsOneWidget);
      await closePlayer(tester);

      controllerOf(tester).controlThisDevice();
      await tester.pumpAndSettle();
      expect(button, findsNothing);
    });

    testWidgets('on the narrowest phone they take the place of the heart', (
      tester,
    ) async {
      final app = await pumpApp(tester, const Size(320, 640));
      await playHere(tester);
      app.server.devices.setDevice('pc', state: fakePlayerState());
      await tester.pumpAndSettle();
      final heart = find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byType(FavoriteButton),
      );
      expect(heart, findsOneWidget);
      await control(tester);
      expect(heart, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets("at the foot of the phone's player", (tester) async {
      final app = await pumpApp(tester, phone);
      app.server.devices.setDevice('pc');
      await playHere(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();

      final button = inPlayer(find.byType(DevicesButton));
      expect(button, findsOneWidget);
      expect(tester.getCenter(button).dy, greaterThan(phone.height * 0.75));
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    });

    testWidgets('a phone with nothing in its player has a card for what '
        'plays elsewhere, as high as a thumb needs', (tester) async {
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, phone, server: server);
      // In the mini player's place and its shape: the other device's
      // track, and where it plays. Nothing is laid over the page.
      final card = find.byType(PlayingElsewhereCard);
      expect(
        find.descendant(of: card, matching: find.text('Lucky')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('Playing on studio-pc')),
        findsOneWidget,
      );
      final target = find.descendant(of: card, matching: find.byType(InkWell));
      expect(tester.getSize(target).height, greaterThanOrEqualTo(48));

      // It leads to the devices, in the player.
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
      await closePlayer(tester);

      // With something in the player here, the mini player has its place,
      // and keeps to its own track: the devices are in the full player.
      await playHere(tester);
      await controllerOf(tester).pause();
      await tester.pumpAndSettle();
      expect(card.hitTestable(), findsNothing);
      expect(find.textContaining('studio-pc'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byType(DevicesButton),
        ),
        findsNothing,
      );
    });

    testWidgets('in a window, what plays elsewhere is said under "Nothing '
        'playing", and not by a track', (tester) async {
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      Finder inBar(Finder matching) =>
          find.descendant(of: find.byType(NowPlayingBar), matching: matching);
      // With nothing here, under "Nothing playing".
      expect(inBar(find.text('studio-pc is playing Lucky')), findsOneWidget);
      await playHere(tester);
      expect(find.text('studio-pc is playing Lucky'), findsNothing);
      await controllerOf(tester).pause();
      await tester.pumpAndSettle();
      // A track in the bar is said with who made it, and nothing more.
      expect(inBar(find.text('studio-pc is playing Lucky')), findsNothing);
      expect(tester.getSize(find.byType(NowPlayingBar)).height, 88);
    });

    testWidgets('with nothing here, what waits elsewhere is offered', (
      tester,
    ) async {
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState(playing: false));
      await pumpApp(tester, phone, server: server);
      final card = find.byType(PlayingElsewhereCard);
      expect(
        find.descendant(of: card, matching: find.text('Lucky')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('Paused on studio-pc')),
        findsOneWidget,
      );
    });

    testWidgets("the mini player and its devices button say where its music "
        'is, in place of who made it', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, phone, server: server);
      await control(tester);
      Finder inMini(Finder matching) =>
          find.descendant(of: find.byType(NowPlayingBar), matching: matching);
      expect(inMini(find.text('Lucky')), findsWidgets);
      expect(inMini(devicesSaying('Playing on studio-pc')), findsOneWidget);
      // Under the track, in words, where who made it was.
      expect(
        find.descendant(
          of: inMini(find.byType(PlaysWhere)),
          matching: find.text('Playing on studio-pc'),
        ),
        findsOneWidget,
      );
      expect(inMini(find.text('Radiohead')), findsNothing);
      expect(find.byType(PlayingElsewhereCard).hitTestable(), findsNothing);

      // Out of touch, it waits; the devices are a press away.
      hub.setDevice('pc', online: false, state: fakePlayerState());
      await tester.pumpAndSettle();
      expect(
        inMini(devicesSaying('Reconnecting to studio-pc…')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: inMini(find.byType(DevicesButton)),
          matching: find.byType(WaitingMark),
        ),
        findsOneWidget,
      );
      await tester.tap(inMini(find.byType(DevicesButton)));
      await tester.pumpAndSettle();
      // The device out of touch is chosen by itself, with the way back.
      expect(isChosen(tester, 'studio-pc'), isTrue);
      await press(tester, 'studio-pc', 'Stop controlling');
      expect(playbackOf(tester).remote, isNull);
    });

    testWidgets('in a window, only what plays elsewhere is offered', (
      tester,
    ) async {
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState(playing: false));
      await pumpApp(tester, desktop, server: server);
      expect(find.textContaining('Paused on studio-pc'), findsNothing);
    });

    testWidgets('a player with nothing in it says where, and leads back to '
        'the devices', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, phone, server: server);
      await playHere(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      await control(tester);

      // The devices themselves, there to choose from, and not a button
      // that leads to them; and they say where music played will play.
      expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
      expect(
        inList(find.text('Music you play will play on studio-pc.')),
        findsOneWidget,
      );
      expect(hub.commands, isEmpty);
      // At the foot, where a thumb reaches them.
      expect(
        tester.getCenter(inList(find.text('This phone'))).dy,
        greaterThan(phone.height / 2),
      );

      // Back to this device, which has what it played.
      await press(tester, 'This phone', 'Stop controlling studio-pc');
      expect(playbackOf(tester).remote, isNull);
      expect(inPlayer(find.text('Paranoid Android')), findsWidgets);
    });

    testWidgets('in a window they are a panel beside the page, there while '
        'what is chosen happens', (tester) async {
      final semantics = tester.ensureSemantics();
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, desktop, server: server);
      await playHere(tester);

      final button = find.byType(DevicesButton);
      // Said of the button itself: the devices' icon, or, while the music
      // is elsewhere, the name of the device it is on.
      Tristate saysShown() => tester
          .getSemantics(
            find
                .descendant(
                  of: button,
                  matching: find.byWidgetPredicate(
                    (widget) => widget is ButtonStyleButton,
                  ),
                )
                .first,
          )
          .flagsCollection
          .isSelected;
      final panel = find.descendant(
        of: find.byType(SidePanels),
        matching: find.byType(DevicesList),
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      // Nothing is opened over the page, which is still there to use.
      expect(panel, findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Airbag').hitTestable(), findsOneWidget);
      // Their button says that they show.
      expect(saysShown(), Tristate.isTrue);
      // The volume is in the bar under them, and not here too.
      expect(inList(find.byType(Slider)), findsNothing);

      await moveTo(tester, 'studio-pc');
      // Still there, saying that it is on its way, and how to call it off.
      expect(panel, findsOneWidget);
      expect(inList(find.text('Moving here…')), findsOneWidget);
      expect(inList(find.byTooltip('Cancel moving')), findsOneWidget);

      hub.setDevice('pc', state: playingParanoid());
      await tester.pumpAndSettle();
      await tester.pump(DeviceMoves.holdsFor);
      await tester.pumpAndSettle();
      expect(playbackOf(tester).remote?.id, 'pc');
      expect(panel, findsOneWidget);
      expect(
        tester.getSemantics(inList(find.text('studio-pc'))).label,
        contains('controlled'),
      );

      // Their button closes them again.
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(DevicesList), findsNothing);
      expect(saysShown(), Tristate.isFalse);
      // And again, they show; the button says where the music is.
      expect(devicesSaying('Playing on studio-pc'), findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      expect(saysShown(), Tristate.isTrue);
      semantics.dispose();
    });

    testWidgets('in a window too narrow for the panel, they are in the '
        'full player, beside its cover', (tester) async {
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, const Size(1000, 700), server: server);
      await playHere(tester);

      await tester.tap(find.byType(DevicesButton));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
      expect(inPlayer(find.text('studio-pc')), findsOneWidget);
      // The player has no volume of its own: it is with the device, chosen.
      await control(tester);
      await choose(tester, 'studio-pc');
      expect(inList(find.byType(Slider)), findsOneWidget);

      // In the place of what is up next, which its button brings back;
      // and their own button shows them, and hides them again.
      await tester.tap(inPlayer(find.byTooltip('Up next')));
      await tester.pumpAndSettle();
      expect(find.byType(DevicesList), findsNothing);
      expect(inPlayer(find.byType(QueueView)), findsOneWidget);
      await tester.tap(inPlayer(find.byType(DevicesButton)));
      await tester.pumpAndSettle();
      expect(inPlayer(find.byType(DevicesList)).hitTestable(), findsOneWidget);
      await tester.tap(inPlayer(find.byType(DevicesButton)));
      await tester.pumpAndSettle();
      expect(find.byType(DevicesList), findsNothing);
    });

    testWidgets('with nothing playing there, the player lists them all the '
        'same', (tester) async {
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, const Size(1000, 700), server: server);

      await tester.tap(find.byType(DevicesButton));
      await tester.pumpAndSettle();
      expect(inPlayer(find.text('Nothing playing')), findsOneWidget);
      await press(tester, 'studio-pc', 'Play "Lucky" here');
      final moving = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      ).read(devicesProvider).moving;
      expect(moving, isNotNull);
      expect(moving!.to, isNull);
    });

    testWidgets('on a phone they come up in the player, and things move', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, phone, server: server, motion: true);
      // Music moves things for as long as it plays: a while, each time.
      Future<void> aWhile() async {
        for (var frame = 0; frame < 60; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      await tester.tap(find.text('OK Computer'));
      await aWhile();
      await tester.tap(find.text('Paranoid Android'));
      await aWhile();

      await tester.tap(find.byType(NowPlayingBar));
      // On its way up, and there.
      await aWhile();
      await tester.tap(inPlayer(find.byType(DevicesButton)));
      await aWhile();
      expect(tester.takeException(), isNull);
      expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
      // By the controls, not at the top of the screen.
      expect(
        tester.getCenter(inList(find.text('studio-pc'))).dy,
        greaterThan(phone.height * 0.3),
      );

      // Held, it offers to play what plays here on it.
      await tester.longPress(
        find
            .descendant(
              of: station('studio-pc'),
              matching: find.byType(InkWell),
            )
            .first,
      );
      await aWhile();
      expect(tester.takeException(), isNull);
      await tester.tap(menuEntry('Play "Paranoid Android" on it'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(hub.commands.last['action'], 'play');
      expect(find.byTooltip('Cancel moving'), findsOneWidget);

      // The cover again, and the devices again, each fading in.
      for (var times = 0; times < 2; times++) {
        await tester.tap(inPlayer(find.byType(DevicesButton)));
        await aWhile();
        expect(tester.takeException(), isNull);
      }
      expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
    });

    testWidgets('devices stay in the same order', (tester) async {
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('c', name: 'Study')
        ..setDevice('a', name: 'kitchen')
        ..setDevice('b', name: 'Bedroom');
      await pumpApp(tester, desktop, server: server);
      List<String> names() => [
        for (final device in devicesOf(tester).others) device.name,
      ];
      expect(names(), ['Bedroom', 'kitchen', 'Study']);
      hub.setDevice('b', name: 'Bedroom', state: fakePlayerState());
      await tester.pumpAndSettle();
      expect(names(), ['Bedroom', 'kitchen', 'Study']);
    });

    testWidgets('last played ages', (tester) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      hub.setDevice(
        'pc',
        online: false,
        state: fakePlayerState(playing: false),
      );
      await tester.pump(const Duration(hours: 3));
      await tester.pumpAndSettle();
      await choose(tester, 'studio-pc');
      expect(
        inList(find.text('Lucky · last played 3 hours ago')),
        findsOneWidget,
      );
    });

    testWidgets('on a phone on its side, wide as a window, the player fits '
        'and its devices button says where', (tester) async {
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, const Size(914, 411), server: server);
      await control(tester);
      showFullPlayer(tester.element(find.byType(NowPlayingBar))).ignore();
      await tester.pumpAndSettle();
      // The player lies on its side there, and fits.
      expect(tester.takeException(), isNull);
      expect(inPlayer(devicesSaying('Playing on studio-pc')), findsOneWidget);
      expect(inPlayer(find.byType(PlayingElsewhere)), findsNothing);
    });

    testWidgets('the line fits with text twice as large', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final server = FakeServer();
      final hub = server.devices..setDevice('pc');
      await pumpApp(tester, const Size(360, 780), server: server);
      await control(tester);
      hub.setDevice('pc', online: false);
      await tester.pumpAndSettle();
      expect(find.text('Stop controlling'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final (size, scale) in [
      (const Size(360, 640), 1.0),
      (const Size(360, 780), 1.3),
      (const Size(400, 800), 1.0),
      (const Size(780, 360), 1.0),
      (desktop, 1.0),
    ]) {
      testWidgets('controlling fits at $size, text x$scale', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final server = FakeServer();
        final hub = server.devices
          ..setDevice(
            'pc',
            name: "Somebody's Samsung Galaxy S24 Ultra",
            state: fakePlayerState(volume: 0.5),
          )
          ..setDevice(
            'tablet',
            name: 'Kitchen tablet',
            state: fakePlayerState(),
          );
        await pumpApp(tester, size, server: server);
        await control(tester);
        expect(tester.takeException(), isNull);

        showFullPlayer(tester.element(find.byType(NowPlayingBar))).ignore();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          inPlayer(
            devicesSaying("Playing on Somebody's Samsung Galaxy S24 Ultra"),
          ),
          findsOneWidget,
        );

        // The devices, in the player, and the cover again.
        await tester.tap(inPlayer(find.byType(DevicesButton)));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
        await tester.tap(inPlayer(find.byType(DevicesButton)));
        await tester.pumpAndSettle();

        hub.setDevice(
          'pc',
          name: "Somebody's Samsung Galaxy S24 Ultra",
          online: false,
          state: fakePlayerState(playing: false),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('said and shown to everyone', () {
    testWidgets('each row is said as one thing, apart from its controls', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, phone, server: server);
      await control(tester);
      await openDevices(tester);

      SemanticsNode row() =>
          tester.getSemantics(inList(find.text('studio-pc')));
      expect(row().label, 'studio-pc, playing Lucky, controlled');
      expect(
        row().getSemanticsData().flagsCollection.isSelected,
        Tristate.isFalse,
      );
      // This one, while another is controlled.
      final back = tester.getSemantics(inList(find.text('This phone')));
      expect(back.label, 'This phone, Remote');

      // Chosen, it says so, and what it offers is apart from it, each
      // saying what it does in full.
      await choose(tester, 'studio-pc');
      expect(
        row().getSemanticsData().flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(row().label, isNot(contains('Volume')));
      expect(row().label, isNot(contains('Stop controlling')));
      expect(inList(find.byType(Slider)), findsOneWidget);
      // What it offers is its menu, which a long press opens.
      expect(
        row().getSemanticsData().hasAction(SemanticsAction.longPress),
        isTrue,
      );
      semantics.dispose();
    });

    testWidgets('the line can be pressed by assistive technology, and says '
        'what changes', (tester) async {
      final semantics = tester.ensureSemantics();
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, phone, server: server);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      await tester.pumpAndSettle();

      final line = find.bySemanticsLabel(
        'studio-pc is playing Lucky. Choose a device',
      );
      expect(
        tester.getSemantics(line),
        isSemantics(isButton: true, hasTapAction: true, isLiveRegion: true),
      );
      semantics.dispose();
    });

    testWidgets('changes of device are announced, where that is spoken', (
      tester,
    ) async {
      final server = FakeServer();
      final hub = server.devices..setDevice('pc', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(
            disableAnimations: true,
            supportsAnnounce: true,
          );
      await tester.pumpAndSettle();
      tester.takeAnnouncements();

      await control(tester);
      hub.setDevice('pc', online: false, state: fakePlayerState());
      await tester.pumpAndSettle();
      containerOf(tester).read(deviceMovesProvider).controlThisDevice();
      await tester.pumpAndSettle();
      expect(
        [for (final said in tester.takeAnnouncements()) said.message],
        [
          'Controlling studio-pc',
          'Reconnecting to studio-pc',
          'Back to this device',
        ],
      );
    });

    testWidgets('waiting keeps still with reduced motion', (tester) async {
      final server = FakeServer();
      server.devices.setDevice('pc');
      await pumpApp(tester, phone, server: server);
      await playHere(tester);
      await moveTo(tester, 'studio-pc');
      final button = find.byType(DevicesButton).first;
      expect(
        find.descendant(of: button, matching: find.byIcon(Icons.hourglass_top)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: button, matching: find.byType(Ticking)),
        findsNothing,
      );
    });

    testWidgets('and moves without', (tester) async {
      final server = FakeServer();
      server.devices.setDevice('pc', state: fakePlayerState(playing: false));
      await pumpApp(tester, phone, server: server, motion: true);
      await control(tester);
      server.devices.setDevice('pc', online: false, state: fakePlayerState());
      await tester.pump();
      await tester.pump();
      // In the mini player, by the track: arcs going out, as for a device
      // that is waited on to answer. Its devices button is marked so too.
      final waiting = find.descendant(
        of: find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byType(PlaysWhere),
        ),
        matching: find.byType(WaitingMark),
      );
      expect(waiting, findsOneWidget);
      expect(tester.widget<WaitingMark>(waiting).waitsFor, WaitsFor.answer);
      expect(
        find.descendant(of: waiting, matching: find.byType(Ticking)),
        findsOneWidget,
      );
      final onButton = find.descendant(
        of: find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byType(DevicesButton),
        ),
        matching: find.byType(WaitingMark),
      );
      expect(tester.widget<WaitingMark>(onButton).waitsFor, WaitsFor.answer);
      expect(
        find.descendant(of: onButton, matching: find.byType(Ticking)),
        findsOneWidget,
      );
    });

    testWidgets('pointing at the list and the line keeps the accessibility '
        'tree whole', (tester) async {
      final semantics = tester.ensureSemantics();
      final server = FakeServer();
      final hub = server.devices
        ..setDevice('pc', state: fakePlayerState(volume: 0.5))
        ..setDevice('tablet', name: 'Tablet', state: fakePlayerState());
      await pumpApp(tester, desktop, server: server);
      await control(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(640, 400));
      addTearDown(mouse.removePointer);
      Future<void> pointAt(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pump();
        await mouse.moveTo(tester.getCenter(target));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(seconds: 1));
      }

      await openDevices(tester);
      for (final target in [
        station('This device'),
        station('studio-pc'),
        station('Tablet'),
        find.byTooltip('Close Devices'),
      ]) {
        await pointAt(target);
      }
      // The one controlled, chosen.
      await choose(tester, 'studio-pc');
      for (final target in [station('studio-pc'), station('This device')]) {
        await pointAt(target.first);
      }
      // What is chosen happens with the list there, under the pointer.
      await press(tester, 'Tablet', 'Control');
      expect(playbackOf(tester).remote?.id, 'tablet');
      await pointAt(station('studio-pc'));
      await control(tester);
      await mouse.moveTo(const Offset(5, 5));
      await tester.pumpAndSettle();

      hub.setDevice('pc', online: false, state: fakePlayerState(volume: 0.5));
      await tester.pumpAndSettle();
      await pointAt(find.byType(DevicesButton).first);
      hub.setDevice('pc', state: fakePlayerState(volume: 0.5));
      await tester.pumpAndSettle();
      await mouse.moveTo(const Offset(640, 400));
      await tester.pumpAndSettle();
      semantics.dispose();
    });
  });
}
