// What the app leaves alone while nobody looks, so that a phone in a pocket
// can sleep: the seek bar's time is not asked of the engine out of sight or
// while paused, a phone at rest lets go of the server, and the network is
// not watched out of sight.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/at_rest.dart';
import 'package:modulo/devices/server_time.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/social/party.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

Future<void> _go(WidgetTester tester, List<AppLifecycleState> states) async {
  for (final state in states) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
  await tester.pump();
  await tester.pump();
}

const _away = [
  AppLifecycleState.inactive,
  AppLifecycleState.hidden,
  AppLifecycleState.paused,
];
const _back = [
  AppLifecycleState.hidden,
  AppLifecycleState.inactive,
  AppLifecycleState.resumed,
];

/// Lets [time] pass a twentieth of a second at a time, as frames would.
Future<void> _pass(WidgetTester tester, Duration time) async {
  const step = Duration(milliseconds: 50);
  for (var passed = Duration.zero; passed < time; passed += step) {
    await tester.pump(step);
  }
}

Future<void> _playSong(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('where the sound is heard is asked many times a second only '
      'while it plays with the app in sight', (tester) async {
    final app = await pumpApp(tester, desktop);
    var asks = 0;
    app.engine.hearing = () async {
      asks++;
      return const Duration(seconds: 10);
    };
    await _playSong(tester);
    // As the player shows it.
    final shown = _container(tester)
        .listen(playbackPositionProvider, (_, _) {});
    addTearDown(shown.close);

    asks = 0;
    await _pass(tester, const Duration(seconds: 1));
    expect(asks, greaterThan(10), reason: 'playing, in sight');

    await _go(tester, _away);
    await tester.pump(const Duration(milliseconds: 500));
    asks = 0;
    await _pass(tester, const Duration(seconds: 2));
    expect(asks, 0, reason: 'out of sight');

    await _go(tester, _back);
    asks = 0;
    await _pass(tester, const Duration(seconds: 1));
    expect(asks, greaterThan(10), reason: 'back in sight');

    await _container(tester).read(playbackProvider.notifier).pause();
    await tester.pump(const Duration(milliseconds: 500));
    asks = 0;
    await _pass(tester, const Duration(seconds: 2));
    expect(asks, 0, reason: 'paused');
    // Paused out of sight, it is where it stopped, with no timer left.
    await _go(tester, _away);
    expect(_container(tester).read(playbackPositionProvider).value, isNotNull);
  });

  testWidgets('with its screen off and nothing playing, a phone lets go of '
      'the devices channel, and has it back once the screen is on or music '
      'plays', (tester) async {
    final screen = StreamController<bool>.broadcast();
    addTearDown(screen.close);
    final app = await pumpApp(
      tester,
      desktop,
      prepare: (app) async => app.presence.screen = screen,
    );
    final hub = app.server.devices;
    screen.add(true);
    await tester.pumpAndSettle();
    expect(hub.channel, isNotNull);

    // In a pocket, paused.
    await _go(tester, _away);
    screen.add(false);
    await tester.pumpAndSettle();
    await tester.pump(AtRest.quietFor);
    expect(hub.channel, isNull, reason: 'at rest');

    // The screen on, though the app is still out of sight: back in touch.
    final connects = hub.connects;
    screen.add(true);
    await tester.pumpAndSettle();
    expect(hub.connects, connects + 1);
    expect(hub.channel, isNotNull);

    // Playing, it stays in touch with the screen off, as other devices may
    // control it; paused again, it rests.
    await _go(tester, _back);
    await _playSong(tester);
    await _go(tester, _away);
    screen.add(false);
    await tester.pumpAndSettle();
    expect(hub.channel, isNotNull, reason: 'playing');
    // Between one song and the next, the engine says for a moment that it
    // does not play: no rest.
    final connected = hub.connects;
    app.engine.reportPlaying(false);
    await tester.pump(const Duration(milliseconds: 100));
    app.engine.reportPlaying(true);
    await tester.pump(AtRest.quietFor * 2);
    expect(hub.channel, isNotNull, reason: 'between songs');
    expect(hub.connects, connected);

    await _container(tester).read(playbackProvider.notifier).pause();
    await tester.pumpAndSettle();
    expect(hub.channel, isNotNull, reason: 'only just paused');
    await tester.pump(AtRest.quietFor);
    expect(hub.channel, isNull, reason: 'paused');

    // Played again from its notification, with the screen still off.
    await _container(tester).read(playbackProvider.notifier).resume();
    await tester.pumpAndSettle();
    expect(hub.channel, isNotNull, reason: 'playing again');
  });

  testWidgets('where the screen is not told of, as on a desktop, the app '
      'never rests', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _go(tester, _away);
    await tester.pump(const Duration(minutes: 5));
    expect(app.server.devices.channel, isNotNull);
  });

  testWidgets('alone, the clocks are compared once a minute, and every few '
      'seconds only in a listen party', (tester) async {
    final app = await pumpApp(tester, desktop);
    final hub = app.server.devices;
    int compared() =>
        hub.sent.where((frame) => frame['type'] == 'clock').length;
    final before = compared();
    await tester.pump(const Duration(minutes: 3));
    expect(compared() - before, 3);
    expect(ServerTime.clockEveryAlone, const Duration(minutes: 1));

    _container(tester).read(partyProvider.notifier).start();
    await tester.pumpAndSettle();
    expect(_container(tester).read(partyProvider).party, isNotNull);
    final inParty = compared();
    await tester.pump(const Duration(seconds: 20));
    expect(compared() - inParty, greaterThanOrEqualTo(4));
  });

  testWidgets('offline, the network is watched only while the app is in '
      'sight', (tester) async {
    final server = FakeServer()..unreachable = true;
    final app = await pumpApp(tester, desktop, server: server);
    expect(app.network.listeners, 1);
    await _go(tester, _away);
    expect(app.network.listeners, 0);
    await _go(tester, _back);
    expect(app.network.listeners, 1);
  });
}
