// What is worked out without a screen: what a tap on a device does, how
// much of a long queue devices tell each other of, and this device's own
// music going on while the app is another's remote.

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/devices/device_choice.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/queue_window.dart';
import 'package:modulo/devices/device_commands.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/local_player.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const nothing = (playing: false, hasQueue: false);
const paused = (playing: false, hasQueue: true);
const playing = (playing: true, hasQueue: true);

/// [count] tracks, each with an album title [padding] long.
List<QueueItem> tracks(int count, {int padding = 10, String letter = 'x'}) => [
  for (var at = 0; at < count; at++)
    queueItemFromJson(
      fakeQueueEntry('t$at', 'Track $at', album: letter * padding),
    )!,
];

int bytesOf(List<QueueItem> items) => utf8
    .encode(jsonEncode([for (final item in items) queueItemToJson(item)]))
    .length;

void main() {
  group('tapping a device', () {
    for (final (source, target, does) in [
      (playing, nothing, TapDoes.move),
      (playing, paused, TapDoes.move),
      (playing, playing, TapDoes.control),
      (paused, nothing, TapDoes.move),
      (paused, paused, TapDoes.control),
      (paused, playing, TapDoes.control),
      (nothing, nothing, TapDoes.control),
      (nothing, paused, TapDoes.control),
      (nothing, playing, TapDoes.control),
    ]) {
      test('with $source in the player, onto $target: ${does.name}', () {
        expect(tapDoes(source: source, target: target), does);
      });
    }

    test('takes back what came from it, paused or not', () {
      expect(
        tapDoes(source: paused, target: paused, handedOver: true),
        TapDoes.move,
      );
    });

    test('never takes the place of what plays, handed over or not', () {
      for (final source in [nothing, paused, playing]) {
        expect(
          tapDoes(source: source, target: playing, handedOver: true),
          TapDoes.control,
        );
      }
    });

    for (final (source, target, offers) in [
      (playing, nothing, RowOffers.nothing),
      (playing, paused, RowOffers.controlOnly),
      (playing, playing, RowOffers.replace),
      (paused, paused, RowOffers.replace),
      (paused, playing, RowOffers.playHere),
      (nothing, nothing, RowOffers.nothing),
      (nothing, paused, RowOffers.playHere),
      (nothing, playing, RowOffers.playHere),
    ]) {
      test('a row with $target, beside $source, offers ${offers.name}', () {
        expect(rowOffers(source: source, target: target), offers);
      });
    }
  });

  group('the part of a queue told', () {
    test('is all of it, the same list, where that fits', () {
      final queue = tracks(300);
      final window = QueueWindow.around(queue, 150);
      expect(window.whole, isTrue);
      expect(identical(window.of(queue), queue), isTrue);
      for (final index in [0, 150, 299]) {
        expect(window.holds(index), isTrue);
      }
    });

    test('is nothing of no queue', () {
      final window = QueueWindow.around(const [], 0);
      expect(window.whole, isTrue);
      expect(window.of(const []), isEmpty);
    });

    test('is no more tracks than the server takes', () {
      final queue = tracks(5000);
      for (final index in [0, 2500, 4999]) {
        final window = QueueWindow.around(queue, index);
        expect(window.of(queue), hasLength(QueueWindow.mostTracks));
        expect(index, inInclusiveRange(window.start, window.end - 1));
        expect(window.holds(index), isTrue);
      }
    });

    test('is no more bytes than a frame takes, counted as UTF-8', () {
      // Three bytes each.
      final queue = tracks(1500, padding: 400, letter: '音');
      for (final index in [0, 700, 1499]) {
        final window = QueueWindow.around(queue, index);
        final told = window.of(queue);
        expect(bytesOf(told), lessThanOrEqualTo(QueueWindow.mostBytes + 2));
        expect(bytesOf(told), lessThan(1 << 20));
        expect(index, inInclusiveRange(window.start, window.end - 1));
        expect(window.holds(index), isTrue);
      }
    });

    test('moves on before what plays reaches its edge', () {
      final queue = tracks(5000);
      final window = QueueWindow.around(queue, 2500);
      expect(window.start, 2500 - QueueWindow.keptBehind);
      expect(window.holds(window.end - QueueWindow.margin - 1), isTrue);
      expect(window.holds(window.end - QueueWindow.margin), isFalse);
      expect(window.holds(window.start + QueueWindow.margin - 1), isFalse);
    });

    test('keeps a snapshot on the same track', () {
      final queue = tracks(5000);
      final fitted = QueueWindow.fit(PlayerSnapshot(queue: queue, index: 3210));
      expect(fitted.queue, hasLength(QueueWindow.mostTracks));
      expect(fitted.current!.track.id, 't3210');
    });

    test('tracks queued at once go in lots that each fit', () {
      final items = tracks(2500, padding: 600);
      final lots = QueueWindow.lots(items);
      expect(lots.length, greaterThan(1));
      for (final lot in lots) {
        expect(lot.length, lessThanOrEqualTo(QueueWindow.mostTracks));
        expect(bytesOf(lot), lessThan(1 << 20));
      }
      expect([for (final lot in lots) ...lot], items);
    });
  });

  group("this device's music, while the app controls another", () {
    late FakeEngine engine;
    late FakeSystemMediaSession system;
    late ProviderContainer container;
    late List<String> asked;
    final now = DateTime.utc(2026, 11, 22, 12);

    PlaybackState state() => container.read(playbackProvider);
    PlaybackController controller() =>
        container.read(playbackProvider.notifier);
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    RemoteDevice pc({bool online = true}) => RemoteDevice.fromJson({
      'id': 'pc',
      'name': 'studio-pc',
      'online': online,
      'state': fakePlayerState(),
      'updated_ms_ago': 0,
    }, now: now);

    setUp(() async {
      engine = FakeEngine();
      system = FakeSystemMediaSession();
      // Autoplay off: on, its songs follow whatever plays.
      SharedPreferences.setMockInitialValues({'autoplay': false});
      final preferences = await SharedPreferences.getInstance();
      final server = FakeServer()..sessions['abc123'] = 'admin';
      container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          clockProvider.overrideWithValue(() => now),
          playbackEngineProvider.overrideWithValue(engine),
          systemMediaSessionProvider.overrideWithValue(system),
          offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
          serverUrlProvider.overrideWithBuild(
            (ref, notifier) => Uri.parse('http://server.test:4650'),
          ),
          deviceCommandsProvider.overrideWith(
            (ref) => _AskedOf(ref, (action) => asked.add(action)),
          ),
          serverApiProvider.overrideWithValue(
            ServerApi(
              baseUrl: Uri.parse('http://server.test:4650'),
              client: server.client,
              token: 'abc123',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      asked = [];
      container.listen(playbackProvider, (_, _) {});
      await controller().playList(tracks(4), startAt: 0);
      await settle();
    });

    test('plays on, through the end of a track', () async {
      await controller().control(pc());
      engine.finishTrack();
      await settle();

      expect(engine.calls, isNot(contains('pause')));
      expect(state().current!.track.title, 'Lucky');
      expect(controller().localState.index, 1);
      expect(controller().localState.playing, isTrue);
      expect(system.published.last!.title, 'Track 1');
      expect(asked, isEmpty);
    });

    test("keeps the system's media controls", () async {
      await controller().control(pc());
      system.send(const Pause());
      await settle();

      expect(engine.calls.last, 'pause');
      expect(asked, isEmpty);
      expect(system.published.last!.playing, isFalse);
    });

    test('gives them up once it has moved away', () async {
      await controller().control(pc(), pauseHere: true);
      await settle();

      expect(engine.calls.last, 'pause');
      expect(system.published.last, isNull);
      system.send(const Play());
      await settle();
      expect(engine.calls.last, 'pause');
    });

    test('refused by the system, says so, and not once it plays', () async {
      await controller().control(pc());
      system.send(const Refused());
      await settle();

      expect(engine.calls.last, 'pause');
      expect(controller().localState.error, Refused.message);
      expect(controller().localState.playing, isFalse);
      expect(asked, isEmpty);

      await container.read(localPlayerProvider.notifier).resume();
      await settle();
      expect(controller().localState.error, isNull);
    });

    test('is never played in the place of a device out of touch', () async {
      await controller().pause();
      await settle();
      await controller().control(pc(online: false));
      engine.calls.clear();

      await controller().resume();
      await controller().next();
      await controller().playList(tracks(2), startAt: 0);
      await settle();

      expect(engine.calls, isEmpty);
      expect(controller().localState.queue, hasLength(4));
      expect(asked, isEmpty);
    });
  });
}

/// Takes down what is asked of other devices, rather than send it.
class _AskedOf extends DeviceCommands {
  _AskedOf(super.ref, this._asked);

  final void Function(String action) _asked;

  @override
  void command(
    RemoteDevice device,
    String action, [
    Map<String, dynamic> arguments = const {},
  ]) => _asked(action);
}
