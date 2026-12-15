// Playback across devices: the server told what this device plays, the
// account's other devices shown with what they play, playback moved here
// or there, and another device controlled from this one, or this one from
// another.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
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
import 'package:modulo/social/in_step.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/track_row.dart';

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

/// The color of the line over the bar, which shows while the music is not
/// simply here; `null` while it does not.
Color? _barLine(WidgetTester tester) {
  final bar = tester.widget<AnimatedContainer>(
    find
        .descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byType(AnimatedContainer),
        )
        .first,
  );
  final color = ((bar.foregroundDecoration! as BoxDecoration).border! as Border)
      .top
      .color;
  return color.a == 0 ? null : color;
}

Finder _inBarTooltip(String tooltip) => find.descendant(
  of: find.byType(NowPlayingBar),
  matching: find.byTooltip(tooltip),
);

Finder _inList(Finder matching) =>
    find.descendant(of: find.byType(DevicesList), matching: matching);

/// The device called [name] among the devices: all it says, as one thing.
Finder _station(String name) => find
    .ancestor(
      of: _inList(find.text(name)),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.button == true &&
            widget.excludeSemantics,
      ),
    )
    .first;

/// What the device called [name] says of itself, as one thing.
String _said(WidgetTester tester, String name) =>
    tester.widget<Semantics>(_station(name)).properties.label ?? '';

/// The round of the device called [name], which is what is tapped.
Finder _round(String name) =>
    find.descendant(of: _station(name), matching: find.byType(InkWell)).first;

/// Chooses the device called [name] among the devices, unless it is chosen
/// already: one away says why it can't be controlled, and the one
/// controlled shows its volume. Any other, tapped, would be controlled.
Future<void> _choose(WidgetTester tester, String name) async {
  await _openDevices(tester);
  if (tester.widget<Semantics>(_station(name)).properties.selected ?? false) {
    return;
  }
  await tester.tap(_round(name));
  await tester.pumpAndSettle();
}

/// Taps the device called [name]: it takes control of one it can.
Future<void> _tapDevice(WidgetTester tester, String name) async {
  await _openDevices(tester);
  await tester.ensureVisible(_round(name));
  await tester.pumpAndSettle();
  await tester.tap(_round(name));
  await tester.pumpAndSettle();
}

/// Opens the menu of the device called [name]: right-clicked, or held on a
/// phone.
Future<void> _openMenu(WidgetTester tester, String name) async {
  await _openDevices(tester);
  final round = _round(name);
  await tester.ensureVisible(round);
  await tester.pumpAndSettle();
  if (isPhone(tester.element(round))) {
    await tester.longPress(round);
  } else {
    await tester.tap(round, buttons: kSecondaryButton);
  }
  await tester.pumpAndSettle();
}

/// Closes the menu open, doing nothing.
Future<void> _closeMenu(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
}

/// The entry saying [label] in the menu open.
Finder _entry(String label) => find.text(label).last;

/// Whether the menu of the device called [name] offers [label].
Future<bool> _offers(WidgetTester tester, String name, String label) async {
  await _openMenu(tester, name);
  final offered = find.text(label).evaluate().isNotEmpty;
  await _closeMenu(tester);
  return offered;
}

/// Opens the menu of the device called [name] and presses [label] in it.
Future<void> _press(WidgetTester tester, String name, String label) async {
  await _openMenu(tester, name);
  await tester.tap(_entry(label));
  await tester.pumpAndSettle();
}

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
    // Each is its name and the cover of what it has, and says what that is
    // in as few words as that takes: one with nothing says nothing.
    String said(String device) =>
        tester.getSemantics(_inList(find.text(device))).label;
    expect(_inList(find.text('This device')), findsOneWidget);
    expect(said('This device'), 'This device');
    expect(_inList(find.textContaining('Nothing playing')), findsNothing);
    expect(_inList(find.text('Galaxy S24')), findsOneWidget);
    // That it plays is shown by bars over its cover, and said in a word.
    expect(said('Galaxy S24'), 'Galaxy S24, playing Lucky');
    // Drawn on the cover, inside its clip and exactly over it: in a box of
    // their own over it, rounded apart, the cover's corners showed round.
    final bars = _inList(find.byType(PlayingMark));
    expect(bars, findsOneWidget);
    final cover = find.ancestor(of: bars, matching: find.byType(ArtImage));
    expect(cover, findsOneWidget);
    expect(
      tester.getRect(find.ancestor(of: bars, matching: find.byType(CoverMark))),
      tester.getRect(cover),
    );
    // One gone says so under its name, and what it last played.
    expect(_inList(find.text('Kitchen tablet')), findsOneWidget);
    expect(
      find.descendant(
        of: _station('Kitchen tablet'),
        matching: find.text('Gone'),
      ),
      findsOneWidget,
    );
    expect(
      said('Kitchen tablet'),
      'Kitchen tablet, last played The Tourist, Gone',
    );
    // Its round is as large as a thumb needs.
    final round = tester.getSize(_round('Galaxy S24'));
    expect(round.width, greaterThanOrEqualTo(48));
    expect(round.height, greaterThanOrEqualTo(48));
    semantics.dispose();

    // What each offers is in its menu, right-clicked. Nothing plays here,
    // so there is nothing to move to them.
    await _openMenu(tester, 'Galaxy S24');
    expect(find.text('Play "Lucky" here'), findsOneWidget);
    expect(find.text('Control'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Play .* on it')), findsNothing);
    await _closeMenu(tester);
    await _choose(tester, 'Kitchen tablet');
    expect(
      _inList(find.text('The Tourist · last played 2 hours ago')),
      findsOneWidget,
    );
    await _openMenu(tester, 'Kitchen tablet');
    expect(find.text('Play "The Tourist" here'), findsOneWidget);
    expect(find.text('Play "Lucky" here'), findsNothing);
    expect(find.text('Control'), findsNothing);
    await _closeMenu(tester);
  });

  testWidgets('a device tapped is controlled, this one tapped stops that, '
      'and one asleep says why it cannot be', (tester) async {
    final server = FakeServer();
    final hub = server.devices
      ..setDevice('pc', name: 'studio-pc', state: fakePlayerState())
      ..setDevice(
        'phone',
        name: 'Galaxy S24',
        platform: 'android/phone',
        asleep: true,
        state: fakePlayerState(playing: false),
      );
    await pumpApp(tester, desktop, server: server);
    await _tapDevice(tester, 'studio-pc');
    expect(_playback(tester).remote?.id, 'pc');
    expect(_said(tester, 'studio-pc'), endsWith(', controlled'));
    await _tapDevice(tester, 'This device');
    expect(_playback(tester).remote, isNull);
    await _tapDevice(tester, 'Galaxy S24');
    expect(_playback(tester).remote, isNull);
    expect(
      _inList(find.text('Asleep: open Modulo on it to play there')),
      findsOneWidget,
    );
    // Moving nothing, and sending nothing.
    expect(hub.commands, isEmpty);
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
    const remove = "Remove until it's back";
    // Only those gone: one online would come straight back.
    expect(await _offers(tester, 'Galaxy S24', remove), isFalse);
    expect(await _offers(tester, 'old-pc', remove), isTrue);
    await _openMenu(tester, 'Kitchen tablet');
    await tester.tap(_entry(remove));
    // A menu's entry acts once the frame that closes the menu is drawn.
    await tester.pump();
    await tester.pump();
    // At once, with nothing to confirm, and in no other words.
    expect(find.text('Kitchen tablet'), findsNothing);
    await tester.pumpAndSettle();
    expect(hub.removed, ['tablet']);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Kitchen tablet'), findsNothing);
    expect(find.text('old-pc'), findsOneWidget);
    expect(await _offers(tester, 'old-pc', remove), isTrue);

    // Back as soon as it connects again, as any device online.
    hub.setDevice(
      'tablet',
      name: 'Kitchen tablet',
      platform: 'android',
      state: fakePlayerState(),
    );
    await tester.pumpAndSettle();
    expect(find.text('Kitchen tablet'), findsOneWidget);
    expect(await _offers(tester, 'Kitchen tablet', remove), isFalse);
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
    await _press(tester, 'Kitchen tablet', "Remove until it's back");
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
    await _press(tester, 'Kitchen tablet', "Remove until it's back");
    expect(hub.removed, isEmpty);
    expect(find.text('Kitchen tablet'), findsOneWidget);
    expect(find.textContaining("Couldn't remove"), findsNothing);
  });

  testWidgets('pointing at a device gone and its menu keeps the '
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
    Future<void> pointAt(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pump();
      await mouse.moveTo(tester.getCenter(target));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 1));
    }

    await pointAt(_station('Kitchen tablet'));
    await _choose(tester, 'Kitchen tablet');
    await pointAt(_station('Kitchen tablet'));
    await _openMenu(tester, 'Kitchen tablet');
    for (final entry in [
      _entry("Remove until it's back"),
      find.textContaining(RegExp(r'^Play ".*" here$')).last,
    ]) {
      await pointAt(entry);
    }
    await _closeMenu(tester);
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
    // Held, its menu comes up under the thumb, with a row as large as one
    // needs.
    await _openMenu(tester, 'Kitchen tablet');
    final remove = _entry("Remove until it's back");
    expect(
      tester
          .getSize(
            find.ancestor(of: remove, matching: find.byType(InkWell)).first,
          )
          .height,
      greaterThanOrEqualTo(48),
    );
    expect(tester.getCenter(remove).dy, greaterThan(phone.height / 2));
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
    final asleep = find.descendant(
      of: _station('Galaxy S24'),
      matching: find.text('Asleep'),
    );
    expect(asleep, findsOneWidget);
    expect(_said(tester, 'Galaxy S24'), 'Galaxy S24, paused Lucky, Asleep');
    // Chosen, it says what wakes it; choosing it sends it nothing.
    await _choose(tester, 'Galaxy S24');
    expect(
      _inList(find.text('Asleep: open Modulo on it to play there')),
      findsOneWidget,
    );
    expect(server.devices.commands, isEmpty);
    expect(_playback(tester).remote, isNull);
    // Its menu offers nothing it could not start, and what it has can
    // still play here.
    await _openMenu(tester, 'Galaxy S24');
    expect(find.textContaining(RegExp(r'^Play .* on it')), findsNothing);
    expect(find.text('Control'), findsNothing);
    expect(find.text('Play "Lucky" here'), findsOneWidget);
    await _closeMenu(tester);

    // Opened again, it is like any other.
    server.devices.setDevice(
      'phone',
      name: 'Galaxy S24',
      platform: 'web',
      state: fakePlayerState(playing: false),
    );
    await tester.pumpAndSettle();
    expect(asleep, findsNothing);
    expect(
      _inList(find.text('Asleep: open Modulo on it to play there')),
      findsNothing,
    );
    await _press(tester, 'Galaxy S24', 'Control');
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
    await _press(tester, 'Galaxy S24', 'Play "The Tourist" here');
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
    await _press(tester, 'studio-pc', 'Control');

    expect(devicesSaying('Playing on studio-pc'), findsWidgets);
    expect(_inBar('Lucky'), findsOneWidget);
    // Where it plays is the devices button, which is the name of that
    // device, and a line over the bar in the accent; under the song is
    // still who made it.
    expect(_inBar('Playing on studio-pc'), findsNothing);
    expect(
      _barLine(tester),
      Theme.of(tester.element(find.byType(NowPlayingBar))).colorScheme.primary,
    );
    expect(
      find.descendant(
        of: find.byType(DevicesButton),
        matching: find.text('studio-pc'),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Playing on studio-pc. Devices'), findsOneWidget);

    // Where it is moves on as often as when it plays here, where the engine
    // says so about every 50 ms: not in quarter-second steps.
    Duration at() =>
        _container(tester).read(playbackPositionProvider).value ??
        Duration.zero;
    var was = at();
    for (var step = 0; step < 10; step++) {
      await tester.pump(const Duration(milliseconds: 50));
      expect(at(), greaterThan(was), reason: 'step $step');
      was = at();
    }

    await tester.tap(_inBarTooltip('Pause'));
    await tester.pump();
    expect(hub.commands.last, containsPair('action', 'pause'));
    expect(hub.commands.last, containsPair('to', 'pc'));
    // Shown paused at once, without waiting to hear back.
    expect(_inBarTooltip('Play'), findsOneWidget);

    await tester.tap(_inBarTooltip('Next'));
    await tester.pump();
    expect(hub.commands.last['action'], 'next');

    // The volume is the other device's: the bar's button shows it, low,
    // and mutes it there and back, not here. Beside the name of the device
    // the bar has no room for its slider.
    final mute = _inBarTooltip('Mute');
    expect(
      find.descendant(of: mute, matching: find.byIcon(Icons.volume_down)),
      findsOneWidget,
    );
    await tester.tap(mute);
    await tester.pump();
    expect(hub.commands.last, containsPair('action', 'volume'));
    expect(hub.commands.last['level'], 0);
    // Sent once the one before it has had a moment.
    await tester.tap(_inBarTooltip('Unmute'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(hub.commands.last, containsPair('action', 'volume'));
    expect(hub.commands.last['level'], 0.4);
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

    // And back to this device, tapped.
    await _tapDevice(tester, 'This device');
    expect(find.text('Playing on studio-pc'), findsNothing);
    expect(_playback(tester).remote, isNull);
    expect(_barLine(tester), isNull);
  });

  testWidgets('music another device starts here draws no line over the bar: '
      'that is for controlling another device', (tester) async {
    final app = await pumpApp(tester, desktop);
    app.server.devices
      ..setDevice('pc', name: 'studio-pc')
      ..command('pc', 'play', fakePlayerState());
    await tester.pumpAndSettle();

    expect(_playback(tester).playing, isTrue);
    expect(_playback(tester).remote, isNull);
    expect(_barLine(tester), isNull);
  });

  testWidgets('another device chosen takes what plays here, which the app '
      'then controls', (tester) async {
    final server = FakeServer();
    final hub = server.devices..setDevice('pc', name: 'studio-pc');
    final app = await pumpApp(tester, desktop, server: server);
    await _playOkComputer(tester);

    await _openMenu(tester, 'studio-pc');
    // It plays nothing to carry on with here.
    expect(find.textContaining(RegExp(r'^Play .* here')), findsNothing);
    await tester.tap(_entry('Play "Paranoid Android" on it'));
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
    await _press(tester, 'studio-pc', 'Control');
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
    expect(_barLine(tester), isNotNull);
    expect(_inBar('Lucky'), findsOneWidget);
  });

  testWidgets('a device going offline while controlled is waited for, and '
      'can be left for this one', (tester) async {
    final server = FakeServer();
    final hub = server.devices
      ..setDevice('pc', name: 'studio-pc', state: fakePlayerState());
    await pumpApp(tester, desktop, server: server);
    await _press(tester, 'studio-pc', 'Control');

    // A command to a device the server cannot reach says so.
    hub.others['pc']!['online'] = false;
    await tester.tap(_inBarTooltip('Pause'));
    await tester.pumpAndSettle();
    expect(find.text("studio-pc isn't reachable just now."), findsOneWidget);

    hub.setDevice('pc', name: 'studio-pc', online: false);
    await tester.pumpAndSettle();
    expect(devicesSaying('Reconnecting to studio-pc…'), findsWidgets);
    expect(_playback(tester).remote, isNotNull);

    // Out of touch, with the way back in its menu.
    expect(_said(tester, 'studio-pc'), contains("Can't reach it"));
    await _press(tester, 'studio-pc', 'Stop controlling');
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

    await openSettings(tester, section: 'This device');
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
    await openSettings(tester, section: 'This device');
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
    // Where a thumb reaches them: this phone at the foot, the others
    // around it, by the controls rather than at the top of the screen; and
    // where they are when something plays, the player folded under them.
    expect(
      tester.getCenter(_round('This phone')).dy,
      greaterThan(phone.height * 0.6),
    );
    expect(
      tester.getCenter(_round('studio-pc')).dy,
      greaterThan(phone.height * 0.3),
    );

    // Held, it offers Control; controlled, the player is that device's,
    // and the devices are still there to say so.
    await _press(tester, 'studio-pc', 'Control');
    expect(inPlayer(devicesSaying('Playing on studio-pc')), findsOneWidget);
    expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
    expect(_said(tester, 'studio-pc'), endsWith(', controlled'));
    // The player's own controls are the device's, under the devices: its
    // volume too, with it chosen, as a phone's buttons are for the phone.
    await _choose(tester, 'studio-pc');
    expect(_inList(find.byType(Slider)), findsOneWidget);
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

    // At rest, the button says which other devices play.
    expect(find.byTooltip('Devices\nstudio-pc · Lucky'), findsOneWidget);
    for (final target in [
      find.byType(DevicesButton),
      find.text('studio-pc is playing Lucky'),
    ]) {
      await mouse.moveTo(tester.getCenter(target.first));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 1));
    }
    await mouse.moveTo(const Offset(640, 400));
    await tester.pumpAndSettle();
  });

  group('in step as it moves', () {
    setUp(() {
      // The fake engine starts and seeks at once.
      InStep.startTakes = Duration.zero;
      InStep.seekTakes = Duration.zero;
    });

    testWidgets('music moved on says exactly where it is as it goes', (
      tester,
    ) async {
      final server = FakeServer()
        ..devices.clock = (() => tester.binding.clock.now());
      final hub = server.devices..setDevice('pc', name: 'studio-pc');
      final app = await pumpApp(tester, desktop, server: server);
      await _playOkComputer(tester);
      app.engine.reportPosition(const Duration(seconds: 12));
      final asked = <int>[];
      app.engine.hearing = () async {
        asked.add(tester.binding.clock.now().microsecondsSinceEpoch);
        return const Duration(seconds: 12, microseconds: 345678);
      };

      await _openMenu(tester, 'studio-pc');
      await tester.tap(_entry('Play "Paranoid Android" on it'));
      await tester.pumpAndSettle();
      final play = hub.commands.last;
      expect(play['action'], 'play');
      expect(play['position_ms'], 12345);
      expect(asked, contains((play['position_at_us'] as int) + 678));
    });

    testWidgets('music moved here as it plays on where it was starts where '
        'that is as its sound begins, and keeps in step until it has moved', (
      tester,
    ) async {
      final server = FakeServer()
        ..devices.clock = (() => tester.binding.clock.now());
      final hub = server.devices
        ..setDevice('phone', name: 'Galaxy S24', platform: 'android');
      final app = await pumpApp(tester, desktop, server: server);
      final engine = app.engine..soundClock = () => tester.binding.clock.now();
      final began = tester.binding.clock.now();
      Duration phone(DateTime at) =>
          const Duration(seconds: 5) + at.difference(began);
      Future<Duration> off() async =>
          (await engine.sounding())! - phone(tester.binding.clock.now());

      hub.command('phone', 'play', {
        ...fakePlayerState(index: 1, positionMs: 5000),
        'position_at_us': began.microsecondsSinceEpoch,
      });
      await tester.pumpAndSettle();
      expect(_playback(tester).current!.track.title, 'The Tourist');
      expect(_playback(tester).playing, isTrue);
      expect(engine.calls.last, 'play');
      expect((await off()).inMicroseconds.abs(), lessThan(1000));

      await tester.pump(const Duration(seconds: 2));
      expect((await off()).inMicroseconds.abs(), lessThan(1000));
      await tester.pump(PlaybackSync.inStepAfterMove);
      expect(engine.rate, 1);
      expect(_playback(tester).playing, isTrue);
    });

    testWidgets('music moved here from an app from before starts where it '
        'was sent from, as ever', (tester) async {
      final app = await pumpApp(tester, desktop);
      app.server.devices.setDevice('phone', name: 'Galaxy S24');
      app.server.devices.command(
        'phone',
        'play',
        fakePlayerState(index: 1, positionMs: 5000),
      );
      await tester.pumpAndSettle();
      expect(app.engine.openedAt, const Duration(seconds: 5));
      expect(app.engine.calls, isNot(contains('seek 5000')));
    });
  });
}
