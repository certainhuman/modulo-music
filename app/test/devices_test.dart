// Playback across devices: the server told what this device plays, the
// account's other devices shown with what they play, playback moved here
// or there, and another device controlled from this one, or this one from
// another.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PlaybackState _playback(WidgetTester tester) =>
    _container(tester).read(playbackProvider);

/// Long enough for changes to be told: they are gathered for a moment.
const _told = Duration(milliseconds: 300);

/// Plays "Paranoid Android", the one track of "OK Computer" with audio.
Future<void> _playOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  await tester.pump(_told);
}

/// Shows the devices, unless they show already, from the button by the
/// player: "Devices", or while another device is controlled, "Playing on"
/// it.
Future<void> _openDevices(WidgetTester tester) async {
  if (find.byType(DevicesList).evaluate().isNotEmpty) return;
  await tester.tap(find.byType(DevicesButton).first);
  await tester.pumpAndSettle();
}

Finder _inBar(String text) =>
    find.descendant(of: find.byType(NowPlayingBar), matching: find.text(text));

Finder _inBarTooltip(String tooltip) => find.descendant(
  of: find.byType(NowPlayingBar),
  matching: find.byTooltip(tooltip),
);

void main() {
  testWidgets('this device tells the server what it plays', (tester) async {
    final app = await pumpApp(tester, desktop);
    final hub = app.server.devices;
    expect(hub.sent.first['type'], 'hello');
    expect(hub.sent.first['platform'], isNotEmpty);
    expect(hub.states.last['queue'], isEmpty);

    await _playOkComputer(tester);
    final playing = hub.states.last;
    expect(playing['playing'], isTrue);
    expect(playing['index'], 0);
    expect(
      [
        for (final entry in playing['queue'] as List<dynamic>)
          (entry as Map<String, dynamic>)['track']['title'],
      ],
      ['Paranoid Android'],
    );
    expect(playing['queue'][0]['album_title'], 'OK Computer');

    await tester.tap(_inBarTooltip('Pause'));
    await tester.pump(_told);
    final paused = hub.states.last;
    expect(paused['playing'], isFalse);
    // The queue is not sent again when it has not changed.
    expect(paused.containsKey('queue'), isFalse);
    expect(paused['queue_version'], playing['queue_version']);

    // Seeking is told at once, with where it went.
    app.engine.reportPosition(const Duration(seconds: 1));
    await tester.pump();
    app.engine.reportPosition(const Duration(seconds: 95));
    await tester.pump(_told);
    expect(hub.states.last['position_ms'], 95000);
  });

  testWidgets('the devices show what each plays, and those gone with what '
      'they played', (tester) async {
    final server = FakeServer();
    server.devices
      ..setDevice(
        'phone',
        name: 'Galaxy S24',
        platform: 'android',
        state: fakePlayerState(positionMs: 61000),
      )
      ..setDevice(
        'tablet',
        name: 'Kitchen tablet',
        platform: 'android',
        online: false,
        seenAgo: const Duration(hours: 2),
        state: fakePlayerState(index: 1, playing: false),
      );
    await pumpApp(tester, desktop, server: server);
    // Nothing plays here: what plays elsewhere is offered.
    expect(find.text('Galaxy S24 is playing Lucky'), findsOneWidget);

    final semantics = tester.ensureSemantics();
    await _openDevices(tester);
    // In the panel beside the page, with nothing opened over it.
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Your library'), findsOneWidget);
    // Each is its name and what it has, in as few words as that takes:
    // one with nothing says nothing.
    Finder inList(Finder matching) =>
        find.descendant(of: find.byType(DevicesList), matching: matching);
    String said(String device) =>
        tester.getSemantics(inList(find.text(device))).label;
    expect(inList(find.text('This device')), findsOneWidget);
    expect(inList(find.textContaining('Nothing playing')), findsNothing);
    expect(inList(find.text('Galaxy S24')), findsOneWidget);
    expect(inList(find.text('Lucky · Radiohead')), findsOneWidget);
    // That it plays is shown by bars, and said in a word.
    expect(said('Galaxy S24'), contains('Playing'));
    expect(inList(find.text('Kitchen tablet')), findsOneWidget);
    expect(inList(find.text('The Tourist · 2 hours ago')), findsOneWidget);
    expect(
      said('Kitchen tablet'),
      contains('Last played 2 hours ago: The Tourist'),
    );
    // What else each offers is a word or two, and says the rest when
    // pointed at.
    expect(inList(find.text('Play here')), findsNWidgets(2));
    expect(find.byTooltip('Play "Lucky" here'), findsOneWidget);
    expect(find.byTooltip('Play "The Tourist" here'), findsOneWidget);
    // A device is no higher than a thumb needs.
    expect(
      tester
          .getSize(
            find.ancestor(
              of: find.text('Galaxy S24'),
              matching: find.byType(InkWell),
            ),
          )
          .height,
      48,
    );
    semantics.dispose();
    // Nothing plays here, so there is nothing to move to them.
    expect(find.text('Move to it'), findsNothing);
    expect(find.text('Control'), findsOneWidget);
  });

  testWidgets('a device signed in again is not listed twice', (tester) async {
    final server = FakeServer();
    server.devices
      ..setDevice('pc', name: 'studio-pc', state: fakePlayerState())
      ..setDevice(
        'pc-before',
        name: 'studio-pc',
        online: false,
        state: fakePlayerState(playing: false),
      )
      ..setDevice(
        'this-before',
        name: 'test device',
        online: false,
        state: fakePlayerState(playing: false),
      );
    await pumpApp(tester, desktop, server: server);
    await _openDevices(tester);
    expect(
      find.descendant(
        of: find.byType(DevicesList),
        matching: find.text('studio-pc'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining(' ago'), findsNothing);
  });

  testWidgets('a device gone can be removed in place, until it is back', (
    tester,
  ) async {
    final server = FakeServer();
    final hub = server.devices
      ..setDevice(
        'phone',
        name: 'Galaxy S24',
        platform: 'android',
        state: fakePlayerState(),
      )
      ..setDevice(
        'tablet',
        name: 'Kitchen tablet',
        platform: 'android',
        online: false,
        seenAgo: const Duration(days: 40),
        state: fakePlayerState(playing: false),
      )
      ..setDevice(
        'old-pc',
        name: 'old-pc',
        online: false,
        seenAgo: const Duration(days: 90),
        state: fakePlayerState(playing: false),
      );
    await pumpApp(tester, desktop, server: server);
    await _openDevices(tester);
    Finder removeOf(String id) => find.descendant(
      of: find.byKey(ValueKey(id)),
      matching: find.byTooltip("Remove until it's back"),
    );
    // Only those gone: one online would come straight back.
    expect(find.byTooltip("Remove until it's back"), findsNWidgets(2));
    expect(removeOf('phone'), findsNothing);

    await tester.tap(removeOf('tablet'));
    await tester.pump();
    // At once, with nothing to confirm, and in no other words.
    expect(find.text('Kitchen tablet'), findsNothing);
    await tester.pumpAndSettle();
    expect(hub.removed, ['tablet']);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Kitchen tablet'), findsNothing);
    expect(find.text('old-pc'), findsOneWidget);
    expect(find.byTooltip("Remove until it's back"), findsOneWidget);

    // Back as soon as it connects again, as any device online.
    hub.setDevice(
      'tablet',
      name: 'Kitchen tablet',
      platform: 'android',
      state: fakePlayerState(),
    );
    await tester.pumpAndSettle();
    expect(find.text('Kitchen tablet'), findsOneWidget);
    expect(removeOf('tablet'), findsNothing);
  });

  testWidgets('a device the server will not remove is back, and why is said', (
    tester,
  ) async {
    final server = FakeServer();
    final hub = server.devices
      ..removes = false
      ..setDevice(
        'tablet',
        name: 'Kitchen tablet',
        platform: 'android',
        online: false,
        seenAgo: const Duration(days: 40),
        state: fakePlayerState(playing: false),
      );
    await pumpApp(tester, desktop, server: server);
    await _openDevices(tester);
    await tester.tap(find.byTooltip("Remove until it's back"));
    await tester.pumpAndSettle();
    expect(find.text('Kitchen tablet'), findsOneWidget);
    expect(
      find.text(
        "Couldn't remove Kitchen tablet: this server is older than the app.",
      ),
      findsOneWidget,
    );

    // Online again by the time it is asked: that it is says why.
    hub.removes = true;
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    hub.others['tablet']!['online'] = true;
    await tester.tap(find.byTooltip("Remove until it's back"));
    await tester.pumpAndSettle();
    expect(hub.removed, isEmpty);
    expect(find.text('Kitchen tablet'), findsOneWidget);
    expect(find.textContaining("Couldn't remove"), findsNothing);
  });

  testWidgets('pointing at a device gone and its remove button keeps the '
      'accessibility tree whole', (tester) async {
    final server = FakeServer();
    server.devices.setDevice(
      'tablet',
      name: 'Kitchen tablet',
      platform: 'android',
      online: false,
      seenAgo: const Duration(days: 40),
      state: fakePlayerState(playing: false),
    );
    await pumpApp(tester, desktop, server: server);
    await _openDevices(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(640, 400));
    addTearDown(mouse.removePointer);

    for (final target in [
      find.text('Kitchen tablet'),
      find.byTooltip("Remove until it's back"),
      find.byTooltip('Play "Lucky" here'),
    ]) {
      await mouse.moveTo(tester.getCenter(target.first));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.text("Remove until it's back"), findsNothing);
    await mouse.moveTo(
      tester.getCenter(find.byTooltip("Remove until it's back")),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 1));
    // Its tooltip says what it does, in full.
    expect(find.text("Remove until it's back"), findsOneWidget);
    await mouse.moveTo(const Offset(640, 400));
    await tester.pumpAndSettle();
  });

  testWidgets('on a phone, a device gone is removed from by the thumb', (
    tester,
  ) async {
    final server = FakeServer();
    server.devices.setDevice(
      'tablet',
      name: 'Kitchen tablet',
      platform: 'android',
      online: false,
      seenAgo: const Duration(days: 40),
      state: fakePlayerState(playing: false),
    );
    await pumpApp(tester, phone, server: server);
    await tester.tap(find.byTooltip('Account').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Devices'));
    await tester.pumpAndSettle();
    final remove = find.descendant(
      of: find.byType(FullPlayer),
      matching: find.byTooltip("Remove until it's back"),
    );
    expect(remove, findsOneWidget);
    // As large as a thumb needs, and at the foot, where a thumb reaches.
    final button = find.ancestor(of: remove, matching: find.byType(IconButton));
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    expect(tester.getSize(button).width, greaterThanOrEqualTo(48));
    expect(tester.getCenter(remove).dy, greaterThan(phone.height * 0.75));
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(server.devices.removed, ['tablet']);
    expect(find.text('Kitchen tablet'), findsNothing);
  });

  testWidgets('a device asleep out of sight says so, and is sent nothing '
      'it could not start', (tester) async {
    final server = FakeServer();
    server.devices.setDevice(
      'phone',
      name: 'Galaxy S24',
      platform: 'web',
      asleep: true,
      state: fakePlayerState(playing: false),
    );
    await pumpApp(tester, desktop, server: server);
    await _openDevices(tester);
    Finder inList(Finder matching) =>
        find.descendant(of: find.byType(DevicesList), matching: matching);
    final semantics = tester.ensureSemantics();
    expect(inList(find.text('Asleep · open Modulo on it')), findsOneWidget);
    expect(
      tester.getSemantics(inList(find.text('Galaxy S24'))).label,
      contains('Asleep: open Modulo on it to play there'),
    );
    semantics.dispose();
    expect(inList(find.text('Move to it')), findsNothing);
    expect(inList(find.text('Control')), findsNothing);
    await tester.tap(inList(find.text('Galaxy S24')));
    await tester.pumpAndSettle();
    expect(server.devices.commands, isEmpty);
    expect(_playback(tester).remote, isNull);
    // What it has can still play here.
    expect(find.byTooltip('Play "Lucky" here'), findsOneWidget);

    // Opened again, it is like any other.
    server.devices.setDevice(
      'phone',
      name: 'Galaxy S24',
      platform: 'web',
      state: fakePlayerState(playing: false),
    );
    await tester.pumpAndSettle();
    expect(inList(find.text('Asleep · open Modulo on it')), findsNothing);
    await tester.tap(inList(find.text('Galaxy S24')));
    await tester.pumpAndSettle();
    expect(_playback(tester).remote?.id, 'phone');
  });

  testWidgets('out of sight where nothing keeps it awake, this device says '
      'it is asleep, and awake again once back', (tester) async {
    final app = await pumpApp(tester, phone);
    final hub = app.server.devices;
    List<Object?> said() => [
      for (final frame in hub.sent)
        if (frame['type'] == 'asleep') frame['asleep'],
    ];
    Future<void> go(List<AppLifecycleState> states) async {
      for (final state in states) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      await tester.pump();
    }

    const away = [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ];
    const back = [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ];
    // Kept awake, as a desktop app is, or a phone by its service: nothing
    // to say.
    await go(away);
    await go(back);
    expect(said(), isEmpty);

    app.presence.playsHidden = false;
    await go(away);
    expect(said(), [true]);
    await go(back);
    expect(said(), [true, false]);
  });

  testWidgets('signed in, the app asks to stay where its other devices '
      'reach it, out of sight too; signed out, no longer', (tester) async {
    final app = await pumpApp(tester, desktop);
    expect(app.presence.reachableSaid.last, isTrue);
    await openSettings(tester);
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(app.presence.reachableSaid.last, isFalse);
  });

  testWidgets('playing it here carries on from where the other device is, '
      'and pauses it there once it plays here', (tester) async {
    final server = FakeServer();
    server.devices.setDevice(
      'phone',
      name: 'Galaxy S24',
      platform: 'android',
      state: fakePlayerState(index: 1, positionMs: 61000),
    );
    final app = await pumpApp(tester, desktop, server: server);
    await _openDevices(tester);
    await tester.tap(find.byTooltip('Play "The Tourist" here'));
    await tester.pumpAndSettle();
    // It plays on there until this device has it open.
    expect(server.devices.commands, isEmpty);
    expect(devicesSaying('Moving to this device…'), findsWidgets);
    app.engine.reportDuration(const Duration(minutes: 4));
    await tester.pumpAndSettle();

    expect(_playback(tester).current!.track.title, 'The Tourist');
    expect(_playback(tester).playing, isTrue);
    expect(app.engine.queue, hasLength(2));
    expect(app.engine.current, 1);
    expect(
      app.engine.openedAt,
      greaterThanOrEqualTo(const Duration(seconds: 61)),
    );
    expect(app.engine.openedAt, lessThan(const Duration(seconds: 65)));
    final pause = server.devices.commands.last;
    expect(pause['to'], 'phone');
    expect(pause['action'], 'pause');
    expect(find.text('Playing on Galaxy S24'), findsNothing);
    expect(devicesSaying('Devices'), findsWidgets);
  });

  testWidgets('controlling another device: the player shows what it plays, '
      'and its controls act there', (tester) async {
    final server = FakeServer();
    final hub = server.devices
      ..setDevice(
        'pc',
        name: 'studio-pc',
        state: fakePlayerState(positionMs: 30000, volume: 0.4),
      );
    final app = await pumpApp(tester, desktop, server: server);
    await _openDevices(tester);
    await tester.tap(find.text('studio-pc'));
    await tester.pumpAndSettle();

    expect(devicesSaying('Playing on studio-pc'), findsWidgets);
    expect(find.text('Playing on studio-pc'), findsNothing);
    expect(_inBar('Lucky'), findsOneWidget);
    expect(find.byTooltip('Playing on studio-pc'), findsOneWidget);

    await tester.tap(_inBarTooltip('Pause'));
    await tester.pump();
    expect(hub.commands.last, containsPair('action', 'pause'));
    expect(hub.commands.last, containsPair('to', 'pc'));
    // Shown paused at once, without waiting to hear back.
    expect(_inBarTooltip('Play'), findsOneWidget);

    await tester.tap(_inBarTooltip('Next'));
    await tester.pump();
    expect(hub.commands.last['action'], 'next');

    // The volume is the other device's.
    final slider = find
        .descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byType(Slider),
        )
        .last;
    expect(tester.widget<Slider>(slider).value, 0.4);
    tester.widget<Slider>(slider).onChanged!(0.7);
    await tester.pump();
    expect(hub.commands.last, containsPair('action', 'volume'));
    expect(hub.commands.last['level'], 0.7);
    expect(app.engine.volume, 1);

    // An album played plays there, not here.
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paranoid Android'));
    await tester.pumpAndSettle();
    final play = hub.commands.last;
    expect(play['action'], 'play');
    expect(play['to'], 'pc');
    final queue = play['queue'] as List<dynamic>;
    expect(queue[play['index'] as int]['track']['title'], 'Paranoid Android');
    expect(app.engine.queue, isEmpty);

    // When it says it plays it, the player follows.
    hub.setDevice(
      'pc',
      name: 'studio-pc',
      state: fakePlayerState(
        queue: [fakeQueueEntry(paranoidAndroidTrackId, 'Paranoid Android')],
        queueVersion: 2,
      ),
    );
    await tester.pumpAndSettle();
    expect(_inBar('Paranoid Android'), findsOneWidget);

    // And back to this device.
    await _openDevices(tester);
    await tester.tap(find.byTooltip('Stop controlling'));
    await tester.pumpAndSettle();
    expect(find.text('Playing on studio-pc'), findsNothing);
    expect(_playback(tester).remote, isNull);
  });

  testWidgets('tapping another device moves what plays here there, which '
      'the app then controls', (tester) async {
    final server = FakeServer();
    final hub = server.devices..setDevice('pc', name: 'studio-pc');
    final app = await pumpApp(tester, desktop, server: server);
    await _playOkComputer(tester);

    await _openDevices(tester);
    // It plays nothing to carry on with here.
    expect(find.textContaining(' here'), findsNothing);
    expect(find.text('Move to it'), findsOneWidget);
    await tester.tap(find.text('studio-pc'));
    await tester.pumpAndSettle();

    final play = hub.commands.last;
    expect(play['to'], 'pc');
    expect(play['action'], 'play');
    expect(play['playing'], isTrue);
    expect(play['queue'][0]['track']['title'], 'Paranoid Android');
    // It plays on here until it plays there.
    expect(app.engine.calls, isNot(contains('pause')));
    expect(devicesSaying('Moving to studio-pc…'), findsWidgets);

    hub.setDevice(
      'pc',
      name: 'studio-pc',
      state: fakePlayerState(
        queue: [fakeQueueEntry(paranoidAndroidTrackId, 'Paranoid Android')],
      ),
    );
    await tester.pumpAndSettle();
    // Once it has held there.
    await tester.pump(PlaybackSync.holdsFor);
    await tester.pumpAndSettle();
    expect(app.engine.calls, contains('pause'));
    expect(devicesSaying('Playing on studio-pc'), findsWidgets);
    expect(_inBar('Paranoid Android'), findsOneWidget);
  });

  testWidgets('other devices can play, pause, seek, skip and set the volume '
      'here', (tester) async {
    final app = await pumpApp(tester, desktop);
    final hub = app.server.devices
      ..setDevice('phone', name: 'Galaxy S24', platform: 'android');

    hub.command('phone', 'play', fakePlayerState(index: 1, positionMs: 5000));
    await tester.pumpAndSettle();
    expect(_playback(tester).current!.track.title, 'The Tourist');
    expect(app.engine.current, 1);
    expect(app.engine.openedAt, const Duration(seconds: 5));

    hub.command('phone', 'pause');
    await tester.pump();
    expect(app.engine.calls.last, 'pause');
    hub.command('phone', 'resume');
    await tester.pump();
    expect(app.engine.calls.last, 'play');
    hub.command('phone', 'seek', {'position_ms': 30000});
    await tester.pump();
    expect(app.engine.calls.last, 'seek 30000');
    hub.command('phone', 'volume', {'level': 0.25});
    await tester.pump();
    expect(app.engine.volume, 0.25);
    hub.command('phone', 'repeat', {'mode': 'one'});
    await tester.pump();
    expect(app.engine.repeat, Repeat.one);

    // A place in a queue that has changed since is not acted on.
    await tester.pump(_told);
    final version = hub.states.last['queue_version'] as int;
    hub.command('phone', 'jump', {'index': 0, 'queue_version': version - 1});
    await tester.pump();
    expect(app.engine.calls, isNot(contains('jump 0')));
    hub.command('phone', 'jump', {'index': 0, 'queue_version': version});
    await tester.pump();
    expect(app.engine.calls.last, 'jump 0');
  });

  testWidgets('losing the channel while controlling another device waits '
      'for it, and control carries on when it is back', (tester) async {
    final server = FakeServer();
    final hub = server.devices
      ..setDevice('pc', name: 'studio-pc', state: fakePlayerState());
    final app = await pumpApp(tester, desktop, server: server);
    await _playOkComputer(tester);
    await _openDevices(tester);
    await tester.tap(find.text('studio-pc'));
    await tester.pumpAndSettle();
    // Playing something of its own, it is only controlled: nothing stops.
    expect(app.engine.calls, isNot(contains('pause')));
    expect(hub.commands, isEmpty);
    expect(_inBar('Lucky'), findsOneWidget);

    hub.channel!.drop();
    await tester.pumpAndSettle();
    expect(devicesSaying('Reconnecting to studio-pc…'), findsWidgets);
    expect(_playback(tester).remote, isNotNull);
    expect(_playback(tester).playing, isFalse);

    expect(hub.connects, 1);
    await tester.pump(const Duration(seconds: 3));
    expect(hub.connects, 2);
    await tester.pumpAndSettle();
    expect(devicesSaying('Playing on studio-pc'), findsWidgets);
    expect(find.text('Playing on studio-pc'), findsNothing);
    expect(_inBar('Lucky'), findsOneWidget);
  });

  testWidgets('a device going offline while controlled is waited for, and '
      'can be left for this one', (tester) async {
    final server = FakeServer();
    final hub = server.devices
      ..setDevice('pc', name: 'studio-pc', state: fakePlayerState());
    await pumpApp(tester, desktop, server: server);
    await _openDevices(tester);
    await tester.tap(find.text('studio-pc'));
    await tester.pumpAndSettle();

    // A command to a device the server cannot reach says so.
    hub.others['pc']!['online'] = false;
    await tester.tap(_inBarTooltip('Pause'));
    await tester.pumpAndSettle();
    expect(find.text("studio-pc isn't reachable just now."), findsOneWidget);

    hub.setDevice('pc', name: 'studio-pc', online: false);
    await tester.pumpAndSettle();
    expect(devicesSaying('Reconnecting to studio-pc…'), findsWidgets);
    expect(_playback(tester).remote, isNotNull);

    await tester.tap(find.text('Use this device'));
    await tester.pumpAndSettle();
    expect(_playback(tester).remote, isNull);
  });

  testWidgets('offline, other devices are not looked for, until the server '
      'is back', (tester) async {
    final server = FakeServer()..unreachable = true;
    server.devices.setDevice('pc', name: 'studio-pc', state: fakePlayerState());
    await pumpApp(tester, desktop, server: server);
    await _openDevices(tester);
    expect(
      find.text('Your other devices show up when the server is reachable.'),
      findsOneWidget,
    );
    expect(find.text('studio-pc'), findsNothing);
    expect(server.devices.connects, 0);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    server.unreachable = false;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(server.devices.connects, 1);
    await _openDevices(tester);
    expect(find.text('studio-pc'), findsOneWidget);
  });

  testWidgets('a server without the devices channel is not asked again and '
      'again; one that fails is', (tester) async {
    final server = FakeServer();
    server.devices.refuse = 404;
    await pumpApp(tester, desktop, server: server);
    expect(server.devices.connects, 1);
    await tester.pump(const Duration(seconds: 70));
    expect(server.devices.connects, 1);
    await _openDevices(tester);
    expect(find.text('Looking for devices…'), findsOneWidget);
  });

  testWidgets('a server that fails to connect is tried again', (tester) async {
    final server = FakeServer();
    server.devices.refuse = 502;
    await pumpApp(tester, desktop, server: server);
    expect(server.devices.connects, 1);
    await tester.pump(const Duration(seconds: 3));
    expect(server.devices.connects, 2);
    server.devices.refuse = null;
    await tester.pump(const Duration(seconds: 6));
    expect(server.devices.connects, 3);
    expect(server.devices.channel, isNotNull);
  });

  testWidgets('a phone signed in as "localhost (android)" takes its own '
      'name once connected', (tester) async {
    // As a phone signed in before the app could ask it what it is called.
    final server = FakeServer()..devices.thisName = 'localhost (android)';
    await pumpApp(
      tester,
      desktop,
      server: server,
      deviceName: 'Galaxy S24 Ultra',
    );
    expect(server.devices.channel, isNotNull);
    expect(server.devices.thisName, 'Galaxy S24 Ultra');

    await openSettings(tester);
    expect(find.text('Galaxy S24 Ultra'), findsOneWidget);
    expect(find.text('localhost (android)'), findsNothing);
  });

  testWidgets('a name its owner gave a device stays', (tester) async {
    final server = FakeServer()..devices.thisName = 'Kitchen';
    await pumpApp(
      tester,
      desktop,
      server: server,
      deviceName: 'Galaxy S24 Ultra',
    );
    expect(server.devices.channel, isNotNull);
    expect(server.devices.thisName, 'Kitchen');
  });

  testWidgets('this device can be renamed in Settings', (tester) async {
    final app = await pumpApp(tester, desktop);
    await openSettings(tester);
    expect(find.text('Device name'), findsOneWidget);
    expect(find.text('test device'), findsOneWidget);

    await tester.tap(find.text('Device name'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Name'), '  ');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a name.'), findsOneWidget);

    await tester.enterText(field('Name'), 'Kitchen');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(app.server.devices.thisName, 'Kitchen');
    expect(find.text('Kitchen'), findsOneWidget);
  });

  testWidgets('on a phone, the devices open from the account menu and the '
      'player, and say what the app controls', (tester) async {
    final server = FakeServer();
    server.devices.setDevice('pc', name: 'studio-pc', state: fakePlayerState());
    await pumpApp(tester, phone, server: server);
    // Nothing plays here: where the mini player would be, what plays there.
    expect(
      find.descendant(
        of: find.byType(PlayingElsewhereCard),
        matching: find.text('Playing on studio-pc'),
      ),
      findsOneWidget,
    );

    Finder inPlayer(Finder matching) =>
        find.descendant(of: find.byType(FullPlayer), matching: matching);

    // From the account menu they are in the player, which has nothing in
    // it yet, with nothing opened over that.
    await tester.tap(find.byTooltip('Account').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Devices'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
    expect(inPlayer(find.text('Nothing playing')), findsOneWidget);
    // At the foot, where a thumb reaches them.
    expect(
      tester.getCenter(inPlayer(find.text('studio-pc'))).dy,
      greaterThan(phone.height * 0.75),
    );

    // Chosen, the player is that device's, and the list is still there
    // to say so.
    await tester.tap(inPlayer(find.text('studio-pc')));
    await tester.pumpAndSettle();
    expect(inPlayer(devicesSaying('Playing on studio-pc')), findsOneWidget);
    expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
    expect(inPlayer(find.byIcon(Icons.check)), findsOneWidget);
    // The player's own controls are the device's, under the list: its
    // volume too, as a phone's buttons are for the phone.
    expect(inPlayer(find.byType(Slider)), findsWidgets);
    await tester.tap(inPlayer(find.byTooltip('Next')));
    await tester.pump();
    expect(server.devices.commands.last['action'], 'next');

    // Its button puts the cover back, and brings the devices again.
    final button = inPlayer(find.byType(DevicesButton));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byType(DevicesList), findsNothing);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(inPlayer(find.byType(DevicesList)), findsOneWidget);

    // Closed, the mini player shows what it plays, and the line and the
    // mini player's own button lead back to the devices.
    await tester.tap(find.byTooltip('Close the player'));
    await tester.pumpAndSettle();
    expect(find.byType(FullPlayer), findsNothing);
    expect(
      find.descendant(
        of: find.byType(NowPlayingBar),
        // What it went on to.
        matching: find.text('The Tourist'),
      ),
      findsWidgets,
    );
    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byType(DevicesButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
    await tester.tap(find.byTooltip('Close the player'));
    await tester.pumpAndSettle();

    // Opened by tapping the mini player, it is the cover that shows.
    await tester.tap(find.byType(NowPlayingBar));
    await tester.pumpAndSettle();
    expect(find.byType(FullPlayer), findsOneWidget);
    expect(find.byType(DevicesList), findsNothing);
    expect(inPlayer(find.byType(DevicesButton)), findsOneWidget);
  });

  testWidgets('pointing at the devices button and the line keeps the '
      'accessibility tree whole', (tester) async {
    final server = FakeServer();
    server.devices.setDevice('pc', name: 'studio-pc', state: fakePlayerState());
    await pumpApp(tester, desktop, server: server);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(640, 400));
    addTearDown(mouse.removePointer);

    for (final target in [
      find.byTooltip('Devices'),
      find.text('studio-pc is playing Lucky'),
    ]) {
      await mouse.moveTo(tester.getCenter(target.first));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 1));
    }
    await mouse.moveTo(const Offset(640, 400));
    await tester.pumpAndSettle();
  });
}
