// Listen parties: hosting one from its own panel, and joining one with its
// code to listen along,
// in step with the host, as far as the host lets those listening change
// the music.

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/social/in_step.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/widgets/account_picture.dart';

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
    find.descendant(of: find.byType(PartyList), matching: matching);

/// The frames of [type] the app sent.
List<Map<String, dynamic>> sentOf(FakeServer server, String type) => [
  for (final frame in server.devices.sent)
    if (frame['type'] == type) frame,
];

Future<void> openParty(WidgetTester tester) async {
  if (find.byType(PartyList).evaluate().isNotEmpty) return;
  await tester.tap(find.byType(PartyButton).first);
  await tester.pumpAndSettle();
}

/// What marks the party's button: how many listen to the party this
/// device hosts.
Badge badgeOf(WidgetTester tester) => tester.widget<Badge>(
  find
      .descendant(
        of: find.byType(PartyButton).first,
        matching: find.byType(Badge),
      )
      .first,
);

/// The party's button, saying [words] when pointed at.
Finder partyButtonSaying(String words) => find.descendant(
  of: find.byType(PartyButton),
  matching: find.byTooltip(words),
);

/// What the player says of the party in words of its own: nothing, but
/// for its button and tab.
void expectNoWordsOfTheParty() {
  for (final words in [
    'Listening with sam',
    'Listen party · 1 listening',
    'sam controls the music',
    'sam is listening along',
  ]) {
    expect(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.textContaining(words),
      ),
      findsNothing,
      reason: words,
    );
  }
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

/// The app's device listening to Sam's party, in [mode], joined with its
/// code.
Future<TestApp> listening(WidgetTester tester, {String mode = 'host'}) async {
  final app = await pumpApp(tester, desktop, server: clocked(tester));
  app.server.devices.host(
    FakeDeviceHub.partyView(mode: mode, state: samPlays()),
  );
  containerOf(tester).read(playbackSyncProvider).joinParty('K7Q4MD');
  await tester.pumpAndSettle();
  return app;
}

/// What the app put on the clipboard.
List<String> clipboardOf(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(
          (call.arguments as Map<Object?, Object?>)['text']! as String,
        );
      }
      return null;
    },
  );
  return copied;
}

void main() {
  group('hosting', () {
    testWidgets('a party is started in place, its code given, and who '
        'changes the music chosen', (tester) async {
      final server = FakeServer();
      await pumpApp(tester, desktop, server: server);
      final copied = clipboardOf(tester);
      await openParty(tester);
      expect(find.byType(DevicesList), findsNothing);

      expect(inList(find.text('Listen together')), findsOneWidget);
      await tester.tap(inList(find.bySemanticsLabel('Start a listen party')));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(sentOf(server, 'party_start').single['mode'], 'host');
      expect(partyOf(tester).hosting, isTrue);
      expect(inList(find.text('Listen party')), findsOneWidget);
      expect(inList(find.text('Give others the code to join')), findsOneWidget);
      // What everyone listening can do: only listen, at first, as is said
      // under the choice.
      expect(inList(find.text('Everyone can')), findsOneWidget);
      expect(inList(find.text('Only you change the music')), findsOneWidget);

      // Its code, in two threes, to read out or copy.
      expect(inList(find.text('ABC 234')), findsOneWidget);
      await tester.tap(inList(find.byTooltip('Copy the code')));
      await tester.pump();
      expect(copied, ['ABC234']);
      expect(inList(find.byTooltip('Copied')), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));

      await tester.tap(inList(find.text('Control')));
      await tester.pumpAndSettle();
      expect(sentOf(server, 'party_mode').single['mode'], 'everyone');
      expect(
        inList(find.text('They can skip, pause and change the queue')),
        findsOneWidget,
      );

      // Someone coming is said by the party's button, which counts
      // them, and not in words over the player.
      server.devices.tellParty({
        ...server.devices.party!,
        'people': [FakeDeviceHub.partyPerson('sam')],
      });
      await tester.pumpAndSettle();
      expect(partyButtonSaying('sam is listening along'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expectNoWordsOfTheParty();
      expect(inList(find.text('1 listening')), findsOneWidget);
      expect(inList(find.bySemanticsLabel('sam')), findsOneWidget);
      expect((badgeOf(tester).label! as Text).data, '1');
      await tester.pump(const Duration(seconds: 5));
      expect(partyButtonSaying('Listen party, 1 listening'), findsOneWidget);

      // With someone listening, ending asks again, in place.
      await tester.tap(inList(find.text('End')));
      await tester.pumpAndSettle();
      expect(sentOf(server, 'party_end'), isEmpty);
      await tester.tap(inList(find.text('End for 1?')));
      await tester.pumpAndSettle();
      expect(sentOf(server, 'party_end'), hasLength(1));
      expect(partyOf(tester).party, isNull);
      expect(inList(find.text('Listen together')), findsOneWidget);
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
      // Its engine can't say exactly where its sound is, as a web
      // browser's can't: it says when only roughly.
      expect(states.last.containsKey('position_at_us'), isFalse);

      app.server.devices.command('sam-laptop', 'pause', {'party': 'party-1'});
      await tester.pumpAndSettle();
      expect(app.engine.calls.last, 'pause');
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('listening', () {
    testWidgets('joined with its code, it plays what the host plays, in '
        'step', (tester) async {
      final app = await pumpApp(tester, desktop, server: clocked(tester));
      app.server.devices.host(FakeDeviceHub.partyView(state: samPlays()));
      await openParty(tester);
      final code = inList(find.byType(TextField));

      // Typed into its boxes, one letter to each, as it is shown; joined
      // once the last is filled, and not before. A wrong one is said.
      await tester.enterText(code, 'k7q');
      await tester.pump();
      for (final letter in ['K', '7', 'Q']) {
        expect(inList(find.text(letter)), findsOneWidget, reason: letter);
      }
      expect(sentOf(app.server, 'party_join'), isEmpty);
      await tester.enterText(code, 'zzz999');
      await tester.pumpAndSettle();
      expect(sentOf(app.server, 'party_join').single['code'], 'ZZZ999');
      expect(find.text('No listen party has that code.'), findsOneWidget);
      expect(partyOf(tester).party, isNull);

      // Pasted with its space, in either case.
      await tester.enterText(code, 'k7q 4md');
      await tester.pumpAndSettle();

      expect(sentOf(app.server, 'party_join').last['code'], 'K7Q4MD');
      expect(partyOf(tester).following, isTrue);
      expect(playbackOf(tester).current!.track.title, 'Lucky');
      expect(playbackOf(tester).playing, isTrue);
      expect(app.engine.openedAt.inSeconds, closeTo(30, 1));
      expect(partyButtonSaying('Listen party, with sam'), findsOneWidget);
      expectNoWordsOfTheParty();
      expect(inList(find.text("sam's listen party")), findsOneWidget);
      expect(inList(find.text('sam controls the music')), findsOneWidget);
      expect(inList(find.text('K7Q 4MD')), findsOneWidget);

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

      // Only the host: nothing goes to it, and the party's button says
      // so, for a moment.
      await controller.next();
      await tester.pumpAndSettle();
      expect(partyButtonSaying('sam controls the music'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expectNoWordsOfTheParty();
      expect(app.server.devices.commands, isEmpty);
      await tester.pump(const Duration(seconds: 5));
      expect(partyButtonSaying('Listen party, with sam'), findsOneWidget);

      // Pausing sits out, here only; playing again catches up.
      await controller.pause();
      await tester.pumpAndSettle();
      expect(playbackOf(tester).playing, isFalse);
      expect(partyOf(tester).sittingOut, isTrue);
      expect(
        partyButtonSaying('Listen party, with sam, paused here'),
        findsOneWidget,
      );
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
        partyButtonSaying('sam controls the music · you can add songs'),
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

    testWidgets('a change to the queue made while listening shows at once, '
        'and is not undone while the host makes it', (tester) async {
      final app = await listening(tester, mode: 'everyone');
      final hub = app.server.devices;
      final controller = containerOf(tester).read(playbackProvider.notifier);
      final three = [
        fakeQueueEntry('remote-1', 'Lucky'),
        fakeQueueEntry('remote-2', 'The Tourist'),
        fakeQueueEntry('remote-3', 'Airbag'),
      ];
      hub.hostState(samPlays(queue: three, queueVersion: 2));
      await tester.pump(told);
      List<String> order() => [
        for (final item in playbackOf(tester).queue) item.track.title,
      ];
      expect(order(), ['Lucky', 'The Tourist', 'Airbag']);
      app.engine.calls.clear();

      // Here at once, and asked of the host.
      await controller.moveInQueue(2, 1);
      await tester.pump();
      expect(order(), ['Lucky', 'Airbag', 'The Tourist']);
      expect(app.engine.calls, ['move 2 1']);
      final move = hub.commands.last;
      expect(move['action'], 'move');
      expect(move['from_index'], 2);
      expect(move['to_index'], 1);
      expect(move['queue_version'], 2);

      // Neither what the host said before it made the change, nor a check
      // meanwhile, undoes it.
      hub.hostState(samPlays(queue: three, queueVersion: 2, positionMs: 31000));
      await tester.pump(const Duration(milliseconds: 2100));
      expect(order(), ['Lucky', 'Airbag', 'The Tourist']);

      // The host made it: nothing more happens here.
      app.engine.calls.clear();
      hub.hostState(
        samPlays(queue: [three[0], three[2], three[1]], queueVersion: 3),
      );
      await tester.pump(told);
      expect(order(), ['Lucky', 'Airbag', 'The Tourist']);
      expect(
        app.engine.calls.where((call) => !call.startsWith('seek')),
        isEmpty,
      );

      // One the host does not make is put back, once it has been waited for.
      await controller.moveInQueue(2, 1);
      await tester.pump();
      expect(order(), ['Lucky', 'The Tourist', 'Airbag']);
      await tester.pump(const Duration(seconds: 4));
      expect(order(), ['Lucky', 'Airbag', 'The Tourist']);

      // Where the host holds the music, nothing changes here.
      hub.tellParty({...hub.party!, 'mode': 'host'});
      await tester.pump(told);
      await controller.moveInQueue(2, 1);
      await tester.pump();
      expect(order(), ['Lucky', 'Airbag', 'The Tourist']);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('leaving keeps the music, and an ending is said', (
      tester,
    ) async {
      final app = await listening(tester);
      await openParty(tester);
      await tester.tap(inList(find.text('Leave')));
      await tester.pumpAndSettle();
      expect(sentOf(app.server, 'party_leave'), hasLength(1));
      expect(partyOf(tester).party, isNull);
      expect(playbackOf(tester).playing, isTrue);
      expect(partyButtonSaying('Listen party'), findsOneWidget);
      expect(inList(find.text('Listen together')), findsOneWidget);

      // Joined again, Sam ends it.
      containerOf(tester).read(playbackSyncProvider).joinParty('K7Q4MD');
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

  group('its own panel', () {
    testWidgets('the party is on its button, in the full player too, and in '
        'no words of its own', (tester) async {
      await listening(tester);
      expectNoWordsOfTheParty();
      await tester.tap(partyButtonSaying('Listen party, with sam'));
      await tester.pumpAndSettle();
      expect(inList(find.text("sam's listen party")), findsOneWidget);
      expect(find.byType(DevicesList), findsNothing);
      // Its button closes it again.
      await tester.tap(find.byType(PartyButton).first);
      await tester.pumpAndSettle();
      expect(find.byType(PartyList), findsNothing);

      // In the full player, its button says it too, among its controls.
      await tester.tap(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byTooltip('Open the player'),
        ),
      );
      await tester.pumpAndSettle();
      final inPlayer = find.descendant(
        of: find.byType(FullPlayer),
        matching: partyButtonSaying('Listen party, with sam'),
      );
      expect(inPlayer, findsOneWidget);
      final button = find.ancestor(
        of: inPlayer,
        matching: find.byType(PartyButton),
      );
      expect(
        tester
            .widget<IconButton>(
              find.descendant(of: button, matching: find.byType(IconButton)),
            )
            .color,
        Theme.of(tester.element(button)).colorScheme.primary,
      );

      // Asked for there, it is named once: by the heading over it.
      await tester.tap(inPlayer);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(FullPlayer),
          matching: find.text("sam's listen party"),
        ),
        findsOneWidget,
      );
      expect(inList(find.text("sam's listen party")), findsNothing);
    });

    testWidgets('on a phone it is at the foot of the player, by the '
        'devices, and in the account menu with nothing playing', (
      tester,
    ) async {
      final server = FakeServer();
      await pumpApp(tester, phone, server: server);
      Finder inPlayer(Finder matching) =>
          find.descendant(of: find.byType(FullPlayer), matching: matching);

      // Nothing plays: the account menu leads to it, in the player.
      await tester.tap(find.byTooltip('Account').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Listen party'));
      await tester.pumpAndSettle();
      expect(inPlayer(find.byType(PartyList)), findsOneWidget);
      expect(inPlayer(find.byType(DevicesList)), findsNothing);
      // Its button is at the foot too, where a thumb reaches it.
      expect(
        tester.getCenter(inPlayer(find.byType(PartyButton))).dy,
        greaterThan(phone.height * 0.75),
      );
      // It goes back to the devices.
      await tester.tap(inPlayer(find.byType(PartyButton)));
      await tester.pumpAndSettle();
      expect(inPlayer(find.byType(DevicesList)), findsOneWidget);
      await tester.tap(find.byTooltip('Close the player'));
      await tester.pumpAndSettle();

      // Something plays: its button is at the player's foot.
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);
      await tester.tap(inPlayer(find.byType(PartyButton)));
      await tester.pumpAndSettle();
      expect(inPlayer(find.byType(PartyList)), findsOneWidget);
      await tester.tap(inPlayer(find.bySemanticsLabel('Start a listen party')));
      await tester.pumpAndSettle();
      expect(sentOf(server, 'party_start'), hasLength(1));
      expect(inPlayer(find.text('Everyone can')), findsOneWidget);
      expect(inPlayer(find.text('ABC 234')), findsOneWidget);
    });

    testWidgets('on a phone a party is joined with its code at the foot of '
        'the player, and the mini player says nothing of it', (tester) async {
      final app = await pumpApp(tester, phone, server: clocked(tester));
      app.server.devices.host(FakeDeviceHub.partyView(state: samPlays()));
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(PartyButton).last);
      await tester.pumpAndSettle();
      await tester.enterText(inList(find.byType(TextField)), 'k7q');
      // The keyboard up, the player makes room for it with what is typed
      // kept, as it is shown.
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(inList(find.text('Q')), findsOneWidget);
      expect(find.byTooltip('Next'), findsNothing);
      await tester.enterText(inList(find.byType(TextField)), 'k7q4md');
      await tester.pumpAndSettle();
      expect(partyOf(tester).following, isTrue);
      expect(inList(find.text("sam's listen party")), findsOneWidget);
      expect(tester.takeException(), isNull);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Close the player'));
      await tester.pumpAndSettle();
      expectNoWordsOfTheParty();
    });

    testWidgets("the host's controls look the host's, and play stays "
        'bright', (tester) async {
      final app = await listening(tester);
      final colors = ModuloColors.of(
        tester.element(find.byType(NowPlayingBar)),
      );
      Color? colorOf(String tooltip) => tester
          .widget<IconButton>(
            find
                .ancestor(
                  of: find.byTooltip(tooltip),
                  matching: find.byType(IconButton),
                )
                .first,
          )
          .color;
      expect(colorOf('Next'), colors.textMuted);
      expect(colorOf('Previous'), colors.textMuted);
      expect(colorOf('Repeat: off'), colors.textMuted);
      expect(colorOf('Pause'), isNot(colors.textMuted));

      // Everyone: they are everyone's.
      app.server.devices.tellParty({
        ...app.server.devices.party!,
        'mode': 'everyone',
      });
      await tester.pump(told);
      expect(colorOf('Next'), isNot(colors.textMuted));
    });
  });

  group('who is in it', () {
    testWidgets('the host sees each on a line, those away marked, and '
        'those listening by link on one of their own', (tester) async {
      final server = FakeServer();
      await pumpApp(tester, desktop, server: server);
      await openParty(tester);
      await tester.tap(inList(find.bySemanticsLabel('Start a listen party')));
      await tester.pumpAndSettle();
      server.devices.tellParty({
        ...server.devices.party!,
        'people': [
          FakeDeviceHub.partyPerson('alex'),
          FakeDeviceHub.partyPerson('robin', online: false),
        ],
        'link': {
          'url': 'https://music.example.org/s/partylinktoken0000000',
          'guests': 1,
        },
      });
      await tester.pumpAndSettle();

      expect(inList(find.text('3 listening')), findsOneWidget);
      expect((badgeOf(tester).label! as Text).data, '3');
      expect(inList(find.bySemanticsLabel('alex')), findsOneWidget);
      expect(inList(find.bySemanticsLabel('robin, away')), findsOneWidget);
      expect(inList(find.text('1 by link')), findsOneWidget);
      // Each on one line, as they are listed, by link last.
      final alex = tester.getRect(inList(find.bySemanticsLabel('alex')));
      final robin = tester.getRect(
        inList(find.bySemanticsLabel('robin, away')),
      );
      expect(alex.height, lessThan(48));
      expect(robin.top, greaterThanOrEqualTo(alex.bottom));
      expect(
        tester.getRect(inList(find.text('1 by link'))).top,
        greaterThan(robin.bottom),
      );
      // Their names are said once: not "Listening" under each.
      expect(inList(find.text('Listening')), findsNothing);
      // Each with their account's picture, faded while away.
      AccountPicture pictureOf(String id) => tester.widget<AccountPicture>(
        inList(
          find.byWidgetPredicate(
            (widget) => widget is AccountPicture && widget.accountId == id,
          ),
        ),
      );
      expect(pictureOf('account-alex').size, 26);
      double fadeOf(String id) => tester
          .widget<Opacity>(
            find
                .ancestor(
                  of: find.byWidget(pictureOf(id)),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity;
      expect(fadeOf('account-alex'), 1);
      expect(fadeOf('account-robin'), 0.35);

      // With everyone gone, its code is given out again, and nothing is
      // counted.
      server.devices.tellParty({
        ...server.devices.party!,
        'people': <Map<String, dynamic>>[],
        'link': null,
      });
      await tester.pumpAndSettle();
      expect(inList(find.text('Give others the code to join')), findsOneWidget);
      expect(badgeOf(tester).isLabelVisible, isFalse);
    });

    testWidgets('those listening see the host first, and the others, but '
        'not themselves', (tester) async {
      final app = await pumpApp(tester, desktop, server: clocked(tester));
      app.server.devices.host(
        FakeDeviceHub.partyView(
          mode: 'add',
          people: [
            FakeDeviceHub.partyPerson('alex'),
            FakeDeviceHub.partyPerson('robin', online: false),
          ],
          state: samPlays(),
        ),
      );
      containerOf(tester).read(playbackSyncProvider).joinParty('K7Q4MD');
      await tester.pumpAndSettle();
      await openParty(tester);

      expect(inList(find.text('You can add songs')), findsOneWidget);
      final sam = inList(find.bySemanticsLabel('sam, host'));
      expect(sam, findsOneWidget);
      expect(
        inList(
          find.byWidgetPredicate(
            (widget) =>
                widget is AccountPicture && widget.accountId == 'account-sam',
          ),
        ),
        findsOneWidget,
      );
      expect(inList(find.bySemanticsLabel('alex')), findsOneWidget);
      expect(inList(find.bySemanticsLabel('robin, away')), findsOneWidget);
      expect(inList(find.bySemanticsLabel(RegExp('^admin'))), findsNothing);
      expect(
        tester.getRect(sam).bottom,
        lessThanOrEqualTo(
          tester.getRect(inList(find.bySemanticsLabel('alex'))).top,
        ),
      );
      // Nobody is run together in the words under the party's name.
      expect(inList(find.textContaining('with alex')), findsNothing);

      // The host's device goes away: said under the party's name, and by
      // the host's line.
      app.server.devices.tellParty({
        ...app.server.devices.party!,
        'host': {
          ...(app.server.devices.party!['host'] as Map<String, dynamic>),
          'online': false,
        },
      });
      await tester.pumpAndSettle();
      expect(inList(find.text('Waiting for sam')), findsOneWidget);
      expect(inList(find.bySemanticsLabel('sam, host, away')), findsOneWidget);
    });
  });

  group('a link to the party', () {
    testWidgets('the host shares one in place, copied as it comes, sees who '
        'listens by it, and takes it back', (tester) async {
      final server = FakeServer();
      await pumpApp(tester, desktop, server: server);
      final copied = clipboardOf(tester);
      await openParty(tester);
      await tester.tap(inList(find.bySemanticsLabel('Start a listen party')));
      await tester.pumpAndSettle();

      expect(inList(find.text('Anyone with it can listen')), findsOneWidget);
      await tester.tap(inList(find.bySemanticsLabel('Share a link')));
      await tester.pumpAndSettle();
      expect(sentOf(server, 'party_share'), hasLength(1));
      expect(find.byType(Dialog), findsNothing);
      expect(copied, ['https://music.example.org/s/partylinktoken0000000']);
      expect(find.text('Link copied · ends with the party'), findsOneWidget);
      expect(inList(find.text('Link shared')), findsOneWidget);
      expect(inList(find.text('Ends with the party')), findsOneWidget);

      // Those listening by it are counted with everyone, on a line of
      // their own, and nobody is named.
      server.devices.tellParty({
        ...server.devices.party!,
        'link': {
          'url': 'https://music.example.org/s/partylinktoken0000000',
          'guests': 3,
        },
      });
      await tester.pumpAndSettle();
      expect(inList(find.text('3 by link')), findsOneWidget);
      expect(inList(find.text('3 listening')), findsOneWidget);
      expect((badgeOf(tester).label! as Text).data, '3');
      expect(partyButtonSaying('Listen party, 3 listening'), findsOneWidget);

      // Copied again, and taken back.
      await tester.tap(inList(find.byTooltip('Copy the link')));
      await tester.pumpAndSettle();
      expect(copied, hasLength(2));
      await tester.tap(inList(find.bySemanticsLabel('Stop sharing the link')));
      await tester.pumpAndSettle();
      expect(sentOf(server, 'party_unshare'), hasLength(1));
      expect(inList(find.text('Anyone with it can listen')), findsOneWidget);
      // Shared again later, it is copied again.
      await tester.tap(inList(find.bySemanticsLabel('Share a link')));
      await tester.pumpAndSettle();
      expect(copied, hasLength(3));
    });

    testWidgets('someone listening along is offered no link', (tester) async {
      await listening(tester);
      await openParty(tester);
      expect(inList(find.text('Anyone with it can listen')), findsNothing);
      expect(inList(find.bySemanticsLabel('Share a link')), findsNothing);
    });
  });

  group('in step', () {
    setUp(() {
      InStep.seekTakes = const Duration(milliseconds: 30);
      InStep.startTakes = const Duration(milliseconds: 30);
    });

    testWidgets('the host says to the microsecond when it was where it was, '
        'as its engine hears it, waiting a moment for it to; only if it '
        "can't, roughly and then exactly", (tester) async {
      final app = await pumpApp(tester, desktop, server: clocked(tester));
      final sync = containerOf(tester).read(playbackSyncProvider);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      sync.startParty();
      await tester.pumpAndSettle();
      app.engine.reportPosition(const Duration(seconds: 61));
      // When the engine was asked, by others too, as the player shows it.
      final asked = <int>[];
      app.engine.hearing = () async {
        asked.add(tester.binding.clock.now().microsecondsSinceEpoch);
        return const Duration(seconds: 61, microseconds: 234567);
      };
      await tester.pump(const Duration(seconds: 6));
      var said = app.server.devices.states.last;
      // The whole millisecond it was at, and the microsecond it was there.
      final there = said['position_at_us'] as int;
      expect(said['position_ms'], 61234);
      expect(asked, contains(there + 567));
      expect(said['position_at'], (there / 1000).round());

      int told() => app.server.devices.states.length;

      // Gone back to the start, where the end of what was heard before
      // still sounds, as when the next song begins: it waits to say.
      app.engine.hearing = () async => const Duration(milliseconds: -200);
      app.engine.reportPosition(Duration.zero);
      var before = told();
      await tester.pump(const Duration(milliseconds: 260));
      expect(told(), before, reason: 'not said roughly');
      asked.clear();
      app.engine.hearing = () async {
        asked.add(tester.binding.clock.now().microsecondsSinceEpoch);
        return const Duration(milliseconds: 120);
      };
      await tester.pump(PlaybackSync.askAgainEvery);
      expect(told(), before + 1, reason: 'said exactly, once it could');
      said = app.server.devices.states.last;
      expect(said['position_ms'], 120);
      expect(asked, contains(said['position_at_us']));

      // An engine that can't say for longer: roughly, then exactly.
      app.engine.hearing = () async => const Duration(milliseconds: -200);
      app.engine.reportPosition(const Duration(seconds: 30));
      before = told();
      await tester.pump(
        PlaybackSync.settle +
            PlaybackSync.exactlyWithin +
            const Duration(milliseconds: 50),
      );
      expect(told(), before + 1);
      said = app.server.devices.states.last;
      expect(said['position_at'], isA<int>());
      expect(said.containsKey('position_at_us'), isFalse);
      app.engine.hearing = () async => const Duration(seconds: 30);
      await tester.pump(PlaybackSync.exactlyAfter);
      expect(app.server.devices.states.last['position_at_us'], isA<int>());
    });

    testWidgets('a device starting a party says where it is at once, and '
        'every few seconds from then on', (tester) async {
      final app = await pumpApp(tester, desktop, server: clocked(tester));
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      int told() => app.server.devices.states.length;
      final before = told();

      containerOf(tester).read(playbackSyncProvider).startParty();
      await tester.pump(const Duration(milliseconds: 10));
      expect(told(), before + 1, reason: 'said at once');
      await tester.pump(const Duration(seconds: 2));
      expect(told(), before + 3, reason: 'each second, twice');
      await tester.pump(PlaybackSync.hostBeat);
      expect(told(), before + 4);
      expect(app.server.devices.states.last['position_at'], isA<int>());
    });

    testWidgets('listening, it starts in step with the host, keeps in step '
        'by playing a little faster or slower, and seeks only to follow '
        'the host', (tester) async {
      final app = await pumpApp(tester, desktop, server: clocked(tester));
      final engine = app.engine..soundClock = () => tester.binding.clock.now();
      // The fake engine seeks at once; it is thought to start in 30 ms.
      InStep.seekTakes = Duration.zero;
      final began = tester.binding.clock.now();
      // Sam's laptop is 30 s into Lucky as the party is joined, and plays
      // on.
      var from = const Duration(seconds: 30);
      var since = began;
      Duration sam(DateTime at) => from + at.difference(since);
      Map<String, dynamic> samSays({int index = 0, bool playing = true}) => {
        ...samPlays(
          index: index,
          positionMs: from.inMilliseconds,
          playing: playing,
        ),
        if (playing) 'position_at_us': since.microsecondsSinceEpoch,
      };
      Future<Duration> off() async =>
          (await engine.sounding())! - sam(tester.binding.clock.now());
      List<String> seeks() => [
        for (final call in engine.calls)
          if (call.startsWith('seek ')) call,
      ];

      app.server.devices.host(FakeDeviceHub.partyView(state: samSays()));
      containerOf(tester).read(playbackSyncProvider).joinParty('K7Q4MD');
      await tester.pumpAndSettle();

      // Opened paused where Sam is, then started where Sam will be as its
      // sound begins: here at once, so a little ahead, which one more seek
      // just after makes up for.
      expect(playbackOf(tester).playing, isTrue);
      expect(engine.calls.last, 'play');
      expect(seeks(), hasLength(1));
      await tester.pump(const Duration(seconds: 1));
      expect(seeks(), hasLength(2));
      expect((await off()).inMicroseconds.abs(), lessThan(1000));

      await tester.pump(const Duration(seconds: 15));
      expect((await off()).inMicroseconds.abs(), lessThan(1000));
      expect(seeks(), hasLength(2), reason: 'no seek to keep in step');

      // Sam's next word has it 5 ms further on: it catches up by playing a
      // little faster, without a seek.
      from = sam(tester.binding.clock.now()) + const Duration(milliseconds: 5);
      since = tester.binding.clock.now();
      app.server.devices.hostState(samSays());
      await tester.pump(const Duration(seconds: 5));
      expect((await off()).inMicroseconds.abs(), lessThan(1000));
      expect(seeks(), hasLength(2));
      expect(engine.rates.where((rate) => rate > 1), isNotEmpty);
      expect(
        engine.rates.every(
          (rate) => (rate - 1).abs() <= InStep.furthest + 1e-9,
        ),
        isTrue,
      );

      // Sam seeks: it seeks too, to where Sam will be.
      from = const Duration(minutes: 2);
      since = tester.binding.clock.now();
      app.server.devices.hostState(samSays());
      await tester.pump(const Duration(seconds: 10));
      // And perhaps once more, just after, to land.
      expect(seeks().length, inInclusiveRange(3, 4));
      expect((await off()).inMicroseconds.abs(), lessThan(1000));

      // Sam pauses: so does it, at its own pace again.
      from = sam(tester.binding.clock.now());
      app.server.devices.hostState(samSays(playing: false));
      await tester.pump(const Duration(seconds: 3));
      expect(playbackOf(tester).playing, isFalse);
      expect(engine.rate, 1);

      // Sam plays on, then skips to The Tourist.
      since = tester.binding.clock.now();
      app.server.devices.hostState(samSays());
      await tester.pump(const Duration(seconds: 5));
      expect(playbackOf(tester).playing, isTrue);
      expect((await off()).inMicroseconds.abs(), lessThan(1000));
      from = const Duration(milliseconds: 400);
      since = tester.binding.clock.now().subtract(from);
      app.server.devices.hostState(samSays(index: 1));
      await tester.pump(const Duration(seconds: 10));
      expect(playbackOf(tester).current!.track.title, 'The Tourist');
      expect((await off()).inMicroseconds.abs(), lessThan(1000));

      // Left, it plays on at its own pace.
      containerOf(tester).read(playbackSyncProvider).leaveParty();
      await tester.pumpAndSettle();
      expect(partyOf(tester).party, isNull);
      expect(engine.rate, 1);
      expect(playbackOf(tester).playing, isTrue);
    });

    testWidgets("on a server from before, the host's word is kept to "
        'exactly once its words agree; an app\'s from before, only roughly', (
      tester,
    ) async {
      final server = clocked(tester)..devices.clockInMilliseconds = true;
      final app = await pumpApp(tester, desktop, server: server);
      final engine = app.engine..soundClock = () => tester.binding.clock.now();
      final began = tester.binding.clock.now();
      Duration sam(DateTime at) =>
          const Duration(seconds: 30) + at.difference(began);
      // What Sam says every few seconds, the server passing on when only
      // to the millisecond; an app from before says it up to a tenth of a
      // second out either way.
      var said = 0;
      void samSays({Duration out = Duration.zero}) {
        final now = tester.binding.clock.now();
        final either = (said++).isEven ? out : -out;
        app.server.devices.hostState(
          samPlays(positionMs: (sam(now) + either).inMilliseconds),
          positionAt: now.millisecondsSinceEpoch,
        );
      }

      app.server.devices.host(
        FakeDeviceHub.partyView(
          state: {...samPlays(), 'position_at': began.millisecondsSinceEpoch},
        ),
      );
      containerOf(tester).read(playbackSyncProvider).joinParty('K7Q4MD');
      await tester.pumpAndSettle();
      for (var beat = 0; beat < 4; beat++) {
        await tester.pump(const Duration(seconds: 5));
        samSays(out: const Duration(milliseconds: 60));
      }
      await tester.pump(const Duration(seconds: 2));
      expect(engine.rates.where((rate) => rate != 1), isEmpty);

      for (var beat = 0; beat < 4; beat++) {
        await tester.pump(const Duration(seconds: 5));
        samSays();
      }
      await tester.pump(const Duration(seconds: 2));
      expect(engine.rates.where((rate) => rate != 1), isNotEmpty);
      final off = (await engine.sounding())! - sam(tester.binding.clock.now());
      expect(off.inMicroseconds.abs(), lessThan(2000));
    });
  });
}
