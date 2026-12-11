// Listening to a listen party while the connection to the server comes and
// goes: the music plays on here, what would be asked of the host waits, as
// for a device controlled, leaving needs no server, and a party that ended
// meanwhile is said where the party shows.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/theme/modulo_theme.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PartyState _party(WidgetTester tester) =>
    _container(tester).read(partyProvider);

PlaybackState _playback(WidgetTester tester) =>
    _container(tester).read(playbackProvider);

PlaybackController _controller(WidgetTester tester) =>
    _container(tester).read(playbackProvider.notifier);

Finder _inList(Finder matching) =>
    find.descendant(of: find.byType(PartyList), matching: matching);

Finder _partyButtonSaying(String words) => find.descendant(
  of: find.byType(PartyButton),
  matching: find.byTooltip(words),
);

List<Map<String, dynamic>> _sent(FakeServer server, String type) => [
  for (final frame in server.devices.sent)
    if (frame['type'] == type) frame,
];

Future<void> _openParty(WidgetTester tester) async {
  if (find.byType(PartyList).evaluate().isNotEmpty) return;
  await tester.tap(find.byType(PartyButton).first);
  await tester.pumpAndSettle();
}

/// The app's device listening to Sam's party, in [mode], in step with it.
Future<TestApp> _listening(WidgetTester tester, {String mode = 'host'}) async {
  final server = FakeServer()
    ..devices.clock = (() => tester.binding.clock.now());
  final app = await pumpApp(tester, desktop, server: server);
  server.devices.host(
    FakeDeviceHub.partyView(
      mode: mode,
      state: fakePlayerState(positionMs: 30000),
    ),
  );
  _container(tester).read(playbackSyncProvider).joinParty('K7Q4MD');
  await tester.pumpAndSettle();
  expect(_party(tester).following, isTrue);
  return app;
}

/// The server can't be reached, and the devices channel goes with it.
Future<void> _loseTouch(WidgetTester tester, TestApp app) async {
  app.server.unreachable = true;
  app.server.devices.channel!.drop();
  await tester.pump();
  await tester.pump();
}

/// The server is back, and the app finds it again by itself.
Future<void> _backInTouch(WidgetTester tester, TestApp app) async {
  app.server.unreachable = false;
  for (var minute = 0; minute < 3; minute++) {
    await tester.pump(const Duration(seconds: 61));
  }
  await tester.pumpAndSettle();
}

Color? _colorOf(WidgetTester tester, String tooltip) => tester
    .widget<IconButton>(
      find
          .descendant(
            of: find.byType(NowPlayingBar),
            matching: find.ancestor(
              of: find.byTooltip(tooltip),
              matching: find.byType(IconButton),
            ),
          )
          .first,
    )
    .color;

void main() {
  testWidgets('out of touch, the music plays on here, and what would go to '
      'the host waits, as it looks and says', (tester) async {
    final app = await _listening(tester, mode: 'everyone');
    final muted = ModuloColors.of(tester.element(find.byType(NowPlayingBar)))
        .textMuted;
    expect(_colorOf(tester, 'Next'), isNot(muted));
    await _openParty(tester);

    await _loseTouch(tester, app);
    expect(_party(tester).following, isTrue);
    expect(_party(tester).outOfTouch, isTrue);
    expect(_inList(find.text("sam's listen party")), findsOneWidget);
    expect(_inList(find.text('Reconnecting')), findsOneWidget);
    expect(_inList(find.text('Leave')), findsOneWidget);
    expect(_partyButtonSaying('Listen party, reconnecting'), findsOneWidget);
    // Waiting, as the host's controls look where those listening may not
    // use them; play stays this device's.
    expect(_colorOf(tester, 'Next'), muted);
    expect(_colorOf(tester, 'Pause'), isNot(muted));

    // It plays on by itself, not kept to where the host was last heard.
    app.engine.calls.clear();
    await tester.pump(const Duration(seconds: 10));
    expect(_playback(tester).playing, isTrue);
    expect(app.engine.calls.where((call) => call.startsWith('seek')), isEmpty);

    // What would be asked of the host is not done, nor sent, and is said
    // by the party's button.
    final commands = app.server.devices.commands.length;
    await _controller(tester).next();
    await tester.pump();
    expect(app.engine.calls, isNot(contains('next')));
    expect(app.server.devices.commands, hasLength(commands));
    expect(_partyButtonSaying('Reconnecting to the party'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    // Pausing and playing are this device's own.
    await _controller(tester).pause();
    await tester.pump();
    expect(_playback(tester).playing, isFalse);
    expect(_party(tester).sittingOut, isTrue);
    await _controller(tester).resume();
    await tester.pump();
    expect(_playback(tester).playing, isTrue);
    expect(_party(tester).sittingOut, isFalse);

    // As for a device controlled, after a while it can't be reached.
    await tester.pump(const Duration(seconds: 31));
    expect(_inList(find.text("Can't be reached")), findsOneWidget);
    expect(
      _partyButtonSaying("Listen party, can't be reached"),
      findsOneWidget,
    );
    await _controller(tester).next();
    await tester.pump();
    expect(_partyButtonSaying("Can't reach the party"), findsOneWidget);
    expect(app.engine.calls, isNot(contains('next')));

    // Back in touch, it keeps up with the host again, and its controls
    // are everyone's again.
    await _backInTouch(tester, app);
    expect(_party(tester).following, isTrue);
    expect(_party(tester).outOfTouch, isFalse);
    expect(_inList(find.text('Everyone controls the music')), findsOneWidget);
    expect(_colorOf(tester, 'Next'), isNot(muted));
    app.engine.calls.clear();
    app.server.devices.hostState(fakePlayerState(positionMs: 120000));
    await tester.pump(const Duration(milliseconds: 300));
    expect(app.engine.calls, contains('seek 120000'));
  });

  testWidgets('leaving out of touch takes effect here at once, and the '
      'server is told once it is back', (tester) async {
    final app = await _listening(tester);
    await _openParty(tester);
    await _loseTouch(tester, app);

    await tester.tap(_inList(find.text('Leave')));
    await tester.pumpAndSettle();
    expect(_party(tester).party, isNull);
    expect(_sent(app.server, 'party_leave'), isEmpty);
    // The music plays on, and the controls are this device's own again.
    expect(_playback(tester).playing, isTrue);
    expect(_container(tester).read(heldByHostProvider), isFalse);
    app.engine.calls.clear();
    await _controller(tester).next();
    await tester.pump();
    expect(app.engine.calls, contains('next'));
    expect(_partyButtonSaying('Listen party'), findsOneWidget);

    // The server still has it in the party: it is told, and nothing more
    // is said.
    await _backInTouch(tester, app);
    expect(_sent(app.server, 'party_leave'), hasLength(1));
    expect(app.server.devices.party, isNull);
    expect(_party(tester).party, isNull);
    expect(_party(tester).endedAway, isNull);
    expect(_inList(find.text('Listen together')), findsOneWidget);
    expect(find.textContaining('ended'), findsNothing);
  });

  testWidgets('a party left out of touch is still left when the app was '
      'closed before it was back in touch', (tester) async {
    // The server still has this device in the party, and says so as the
    // app connects.
    final server = FakeServer()
      ..devices.clock = (() => tester.binding.clock.now())
      ..devices.party = FakeDeviceHub.partyView(
        mode: 'host',
        state: fakePlayerState(positionMs: 30000),
      );
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      prepare: (app) => app.preferences.setStringList(
        PlaybackSync.leaveOwedPreference,
        ['user-1', 'party-1'],
      ),
    );
    await tester.pumpAndSettle();
    expect(_sent(app.server, 'party_leave'), hasLength(1));
    expect(_party(tester).party, isNull);
    expect(
      app.preferences.getStringList(PlaybackSync.leaveOwedPreference),
      isNull,
    );
  });

  testWidgets("another account's leaving is not this one's", (tester) async {
    final server = FakeServer()
      ..devices.clock = (() => tester.binding.clock.now())
      ..devices.party = FakeDeviceHub.partyView(
        mode: 'host',
        state: fakePlayerState(positionMs: 30000),
      );
    final app = await pumpApp(
      tester,
      desktop,
      server: server,
      prepare: (app) => app.preferences.setStringList(
        PlaybackSync.leaveOwedPreference,
        ['someone-else', 'party-1'],
      ),
    );
    await tester.pumpAndSettle();
    expect(_sent(app.server, 'party_leave'), isEmpty);
    expect(_party(tester).following, isTrue);
  });

  testWidgets('a party left out of touch that ended meanwhile is not left '
      'again', (tester) async {
    final app = await _listening(tester);
    await _openParty(tester);
    await _loseTouch(tester, app);
    await tester.tap(_inList(find.text('Leave')));
    await tester.pumpAndSettle();
    app.server.devices.endParty('party-1', 'host_gone');

    await _backInTouch(tester, app);
    expect(_sent(app.server, 'party_leave'), isEmpty);
    expect(_party(tester).party, isNull);
    expect(find.textContaining('ended'), findsNothing);
  });

  testWidgets('a party that ended while out of touch is said where the '
      'party shows, and the controls are this device own again', (
    tester,
  ) async {
    final app = await _listening(tester);
    await _openParty(tester);
    await _loseTouch(tester, app);
    // The host's device went away, and the server ended the party: this
    // device was not there to be told.
    app.server.devices.endParty('party-1', 'host_gone');

    await _backInTouch(tester, app);
    expect(_party(tester).party, isNull);
    expect(
      _inList(find.text("sam's listen party ended while you were away")),
      findsOneWidget,
    );
    expect(_inList(find.text('Listen together')), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    // The music plays on, its own.
    expect(_playback(tester).playing, isTrue);
    expect(_container(tester).read(heldByHostProvider), isFalse);
    app.engine.calls.clear();
    await _controller(tester).next();
    await tester.pump();
    expect(app.engine.calls, contains('next'));

    // Joining another, it is no longer said.
    app.server.devices.host(
      FakeDeviceHub.partyView(id: 'party-2', state: fakePlayerState()),
    );
    _container(tester).read(playbackSyncProvider).joinParty('K7Q4MD');
    await tester.pumpAndSettle();
    expect(_party(tester).following, isTrue);
    expect(_party(tester).endedAway, isNull);
    expect(find.textContaining('while you were away'), findsNothing);
  });

  testWidgets('the app offline as a whole is out of touch too', (tester) async {
    final app = await _listening(tester);
    await _openParty(tester);
    app.server.unreachable = true;
    // As when a request fails: the app closes the devices channel itself.
    _container(tester).read(onlineProvider.notifier).set(online: false);
    await tester.pump();
    await tester.pump();
    expect(_party(tester).outOfTouch, isTrue);
    expect(_inList(find.text('Reconnecting')), findsOneWidget);
    expect(_inList(find.text('Leave')), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    expect(_inList(find.text("Can't be reached")), findsOneWidget);

    await _backInTouch(tester, app);
    expect(_party(tester).following, isTrue);
    expect(_inList(find.text('sam controls the music')), findsOneWidget);
  });
}
