// Listen parties: hosting one from the devices list, and listening along,
// in step with the host, as far as the host lets those listening change
// the music.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/social/party.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// Long enough for changes to be told: they are gathered for a moment.
const told = Duration(milliseconds: 300);

ProviderContainer containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PlaybackState playbackOf(WidgetTester tester) =>
    containerOf(tester).read(playbackProvider);

PartyState partyOf(WidgetTester tester) =>
    containerOf(tester).read(partyProvider);

Finder inList(Finder matching) =>
    find.descendant(of: find.byType(DevicesList), matching: matching);

/// The frames of [type] the app sent.
List<Map<String, dynamic>> sentOf(FakeServer server, String type) => [
  for (final frame in server.devices.sent)
    if (frame['type'] == type) frame,
];

Future<void> openDevices(WidgetTester tester) async {
  if (find.byType(DevicesList).evaluate().isNotEmpty) return;
  await tester.tap(find.byType(DevicesButton).first);
  await tester.pumpAndSettle();
}

/// What Sam's laptop plays: Lucky, then The Tourist.
Map<String, dynamic> samPlays({
  int index = 0,
  int positionMs = 30000,
  bool playing = true,
  int queueVersion = 1,
  List<Map<String, dynamic>>? queue,
}) => fakePlayerState(
  queue: queue,
  index: index,
  positionMs: positionMs,
  playing: playing,
  queueVersion: queueVersion,
);

/// A server whose clock is the test's.
FakeServer clocked(WidgetTester tester) =>
    FakeServer()..devices.clock = (() => tester.binding.clock.now());

/// The app's device listening to Sam's party, in [mode].
Future<TestApp> listening(WidgetTester tester, {String mode = 'host'}) async {
  final app = await pumpApp(tester, desktop, server: clocked(tester));
  app.server.devices.invite(
    FakeDeviceHub.partyView(mode: mode, state: samPlays()),
  );
  await tester.pumpAndSettle();
  containerOf(tester).read(playbackSyncProvider).joinParty('party-1');
  await tester.pumpAndSettle();
  return app;
}

void main() {
  group('hosting', () {
    testWidgets('a party is started, people invited and who changes the '
        'music chosen, in the devices list', (tester) async {
      final server = FakeServer()
        ..addAccount('sam', 'x')
        ..addAccount('alex', 'x');
      await pumpApp(tester, desktop, server: server);
      await openDevices(tester);

      await tester.tap(inList(find.text('Start a listen party')));
      await tester.pumpAndSettle();
      expect(sentOf(server, 'party_start').single['mode'], 'host');
      expect(partyOf(tester).hosting, isTrue);
      expect(inList(find.text('Listen party')), findsOneWidget);
      expect(inList(find.text('Only me')), findsOneWidget);

      // Invited in place, one by one.
      await tester.tap(inList(find.text('Invite')));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      final sam = server.accounts['sam']!.id;
      await tester.tap(inList(find.bySemanticsLabel('Invite sam')));
      await tester.pumpAndSettle();
      expect(sentOf(server, 'party_invite').single['accounts'], [sam]);
      expect(inList(find.text('Invited')), findsOneWidget);
      expect(inList(find.bySemanticsLabel('Invite sam')), findsNothing);
      expect(inList(find.bySemanticsLabel('Invite alex')), findsOneWidget);

      await tester.tap(inList(find.text('Everyone')));
      await tester.pumpAndSettle();
      expect(sentOf(server, 'party_mode').single['mode'], 'everyone');

      // Someone coming is said.
      server.devices.tellParty({
        ...server.devices.party!,
        'people': [FakeDeviceHub.partyPerson('sam')],
      });
      await tester.pumpAndSettle();
      expect(find.text('sam is listening along.'), findsOneWidget);
      expect(inList(find.text('1 listening')), findsOneWidget);

      await tester.tap(inList(find.text('End')));
      await tester.pumpAndSettle();
      expect(sentOf(server, 'party_end'), hasLength(1));
      expect(partyOf(tester).party, isNull);
      expect(inList(find.text('Start a listen party')), findsOneWidget);
    });

    testWidgets('the host says when it was where it was, more often, and '
        'does what those listening ask without a word', (tester) async {
      final app = await pumpApp(tester, desktop, server: clocked(tester));
      final sync = containerOf(tester).read(playbackSyncProvider);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      sync.startParty(PartyMode.everyone);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      final states = app.server.devices.states;
      expect(states.last['playing'], isTrue);
      expect(states.last['position_at'], isA<int>());

      app.server.devices.command('sam-laptop', 'pause', {'party': 'party-1'});
      await tester.pumpAndSettle();
      expect(app.engine.calls.last, 'pause');
      expect(find.textContaining('paused playback here'), findsNothing);
    });
  });

  group('listening', () {
    testWidgets('an invitation is said, and joined plays what the host '
        'plays, in step', (tester) async {
      final app = await pumpApp(tester, desktop, server: clocked(tester));
      app.server.devices.invite(FakeDeviceHub.partyView(state: samPlays()));
      await tester.pumpAndSettle();
      expect(find.text('sam invited you to a listen party.'), findsOneWidget);
      await openDevices(tester);
      expect(inList(find.text("sam's listen party")), findsOneWidget);
      await tester.tap(inList(find.text('Join')));
      await tester.pumpAndSettle();

      expect(sentOf(app.server, 'party_join').single['party'], 'party-1');
      expect(partyOf(tester).following, isTrue);
      expect(playbackOf(tester).current!.track.title, 'Lucky');
      expect(playbackOf(tester).playing, isTrue);
      expect(app.engine.openedAt.inSeconds, closeTo(30, 1));
      expect(find.text('Listening with sam'), findsWidgets);
      expect(inList(find.text('sam controls the music')), findsOneWidget);

      // Drifted behind, it catches up.
      await tester.pump(const Duration(seconds: 5));
      final seeks = [
        for (final call in app.engine.calls)
          if (call.startsWith('seek ')) int.parse(call.substring(5)),
      ];
      expect(seeks, isNotEmpty);
      expect(seeks.last / 1000, closeTo(34, 1.5));

      // The host seeks, goes on to the next track and pauses.
      app.server.devices.hostState(samPlays(positionMs: 120000));
      await tester.pump(told);
      expect(app.engine.calls.last, 'seek 120000');
      app.server.devices.hostState(samPlays(index: 1, positionMs: 0));
      await tester.pump(told);
      expect(playbackOf(tester).current!.track.title, 'The Tourist');
      app.server.devices.hostState(
        samPlays(index: 1, positionMs: 1000, playing: false),
      );
      await tester.pumpAndSettle();
      expect(playbackOf(tester).playing, isFalse);
    });

    testWidgets('songs the host adds come in without stopping what plays', (
      tester,
    ) async {
      final app = await listening(tester);
      app.engine.calls.clear();
      app.server.devices.hostState(
        samPlays(
          queueVersion: 2,
          queue: [
            fakeQueueEntry('remote-1', 'Lucky'),
            fakeQueueEntry('remote-2', 'The Tourist'),
            fakeQueueEntry('remote-3', 'Airbag'),
          ],
        ),
      );
      await tester.pump(told);
      expect(playbackOf(tester).queue, hasLength(3));
      expect(playbackOf(tester).current!.track.title, 'Lucky');
      expect(app.engine.calls, contains('append 2'));
      expect(app.engine.openedAt.inSeconds, closeTo(30, 1));
    });

    testWidgets('what those listening may do is up to the host', (
      tester,
    ) async {
      final app = await listening(tester);
      final controller = containerOf(tester).read(playbackProvider.notifier);

      // Only the host: nothing goes to it, and that is said.
      await controller.next();
      await tester.pumpAndSettle();
      expect(find.text('sam controls the music.'), findsOneWidget);
      expect(app.server.devices.commands, isEmpty);

      // Pausing sits out, here only; playing again catches up.
      await controller.pause();
      await tester.pumpAndSettle();
      expect(playbackOf(tester).playing, isFalse);
      expect(partyOf(tester).sittingOut, isTrue);
      expect(find.text("Paused: sam's listen party"), findsWidgets);
      app.server.devices.hostState(samPlays(positionMs: 60000));
      await tester.pump(told);
      expect(playbackOf(tester).playing, isFalse);
      await controller.resume();
      await tester.pump(told);
      expect(playbackOf(tester).playing, isTrue);
      // Where the host is by now.
      final caughtUp = app.engine.calls.lastWhere(
        (call) => call.startsWith('seek '),
      );
      expect(int.parse(caughtUp.substring(5)) / 1000, closeTo(60, 1));

      // Adding songs.
      app.server.devices.tellParty({
        ...app.server.devices.party!,
        'mode': 'add',
      });
      await tester.pump(told);
      await controller.enqueue([playbackOf(tester).current!], next: false);
      await tester.pump();
      expect(app.server.devices.commands.last['action'], 'enqueue');
      expect(app.server.devices.commands.last['to'], 'sam-laptop');
      await controller.next();
      await tester.pumpAndSettle();
      expect(
        find.text('sam controls the music. You can add songs.'),
        findsOneWidget,
      );

      // Everyone: what is done goes to the host.
      app.server.devices.tellParty({
        ...app.server.devices.party!,
        'mode': 'everyone',
      });
      await tester.pump(told);
      await controller.next();
      await controller.pause();
      await tester.pump();
      expect(
        [for (final c in app.server.devices.commands.skip(1)) c['action']],
        ['next', 'pause'],
      );
    });

    testWidgets('leaving keeps the music, and an ending is said', (
      tester,
    ) async {
      final app = await listening(tester);
      await openDevices(tester);
      await tester.tap(inList(find.text('Leave')));
      await tester.pumpAndSettle();
      expect(sentOf(app.server, 'party_leave'), hasLength(1));
      expect(partyOf(tester).party, isNull);
      expect(playbackOf(tester).playing, isTrue);
      expect(find.text('Listening with sam'), findsNothing);

      // Joined again, Sam ends it.
      app.server.devices.invite(FakeDeviceHub.partyView(state: samPlays()));
      await tester.pumpAndSettle();
      containerOf(tester).read(playbackSyncProvider).joinParty('party-1');
      await tester.pumpAndSettle();
      app.server.devices.endParty('party-1', 'ended');
      await tester.pumpAndSettle();
      expect(find.text('sam ended the listen party.'), findsOneWidget);
      expect(partyOf(tester).party, isNull);
    });

    testWidgets('a device connecting again carries on with its party', (
      tester,
    ) async {
      final app = await listening(tester, mode: 'everyone');
      app.server.devices.channel!.drop();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(partyOf(tester).following, isTrue);
      expect(partyOf(tester).party!.mode, PartyMode.everyone);
    });
  });
}
