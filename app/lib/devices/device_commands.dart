import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/devices_channel.dart';
import 'package:modulo/devices/devices_state.dart';
import 'package:modulo/devices/queue_window.dart';
import 'package:modulo/server/models.dart';

/// A command to another device that came to nothing: refused there, not
/// delivered, or not answered in time.
class CommandFailure {
  const CommandFailure(this.device, {this.unanswered = false});

  /// The ID of the device it was for.
  final String device;

  /// Whether it went unanswered, rather than refused or not delivered.
  final bool unanswered;
}

/// Asks other devices to do things over the devices channel, and watches
/// for their answers: says so when one can't be asked, takes its time, or
/// doesn't do it.
class DeviceCommands {
  DeviceCommands(this._ref);

  /// How long a device has to answer.
  static const answerWait = Duration(seconds: 8);

  /// The slowest connection waited for, in bytes a second: a long queue
  /// takes this long on the way, beyond [answerWait] or a command's age.
  static const slowestConnection = 50 * 1024;

  /// How long [bytes] may take on the way.
  static Duration onTheWay(int bytes) =>
      Duration(milliseconds: bytes * 1000 ~/ slowestConnection);

  /// The same for starting radio, which first finds songs.
  static const radioWait = Duration(seconds: 25);

  /// An answer quicker than this is not shown to be waited for.
  static const waitingShownAfter = Duration(milliseconds: 600);

  /// A volume being dragged is sent no more often than this.
  static const volumeEvery = Duration(milliseconds: 100);

  /// The action a device answers a command with.
  static const answerAction = 'answer';

  /// What can be counted on to be answered, by a device from before
  /// answers too, as each changes what it says it plays.
  static const _seenWhenDone = {
    'play',
    'pause',
    'resume',
    'next',
    'jump',
    'start_radio',
  };

  final Ref _ref;

  Timer? _outOfTouchSaid;
  Timer? _waiting;
  Timer? _volumeGap;
  (RemoteDevice, double)? _volumeNext;

  int _commands = 0;

  /// The name of the device each command was for, by the command's ID.
  final _commandedDevices = <String, String>{};

  /// The commands waiting on an answer, by ID.
  final _asked = <String, _Asked>{};

  /// The devices that have answered, by ID.
  final _answering = <String>{};

  final _asks = StreamController<({String device, String action})>.broadcast(
    sync: true,
  );
  final _failures = StreamController<CommandFailure>.broadcast(sync: true);

  /// What is asked of which device, as it is asked: by its ID.
  Stream<({String device, String action})> get asks => _asks.stream;

  /// Commands that came to nothing, as each is known to.
  Stream<CommandFailure> get failures => _failures.stream;

  DevicesNotifier get _devicesNow => _ref.read(devicesProvider.notifier);

  void _say(String message) =>
      _ref.read(deviceNoticeProvider.notifier).say(message);

  /// Says that [device] is out of touch, and so was not asked.
  void sayOutOfTouch(RemoteDevice device) {
    // Once, however far a slider is dragged.
    if (_outOfTouchSaid?.isActive ?? false) return;
    _outOfTouchSaid = Timer(const Duration(seconds: 3), () {});
    _say(
      'Lost touch with ${device.name}. Play it here, or stop controlling '
      'it.',
    );
  }

  /// Asks [device] to do [action], unless it is out of touch, which is
  /// said. Returns whether it was asked: nothing is ever done here in its
  /// place.
  bool askIfInTouch(
    RemoteDevice device,
    String action, [
    Json arguments = const {},
  ]) {
    if (!device.online) {
      sayOutOfTouch(device);
      return false;
    }
    command(device, action, arguments);
    return true;
  }

  /// Asks [device] to do [action], and watches for its answer. Says so if
  /// it cannot be asked.
  void command(
    RemoteDevice device,
    String action, [
    Json arguments = const {},
  ]) {
    switch (action) {
      case 'volume':
        if (arguments['level'] case final num level) {
          _sendVolume(device, level.toDouble());
        }
      case 'enqueue' when arguments['at'] is num:
        // At a place in its queue: each lot after the one before.
        var at = (arguments['at'] as num).toInt();
        for (final lot in QueueWindow.lots(queueFromJson(arguments['items']))) {
          ask(device, 'enqueue', {
            'items': [for (final item in lot) queueItemToJson(item)],
            'next': false,
            'at': at,
          });
          at += lot.length;
        }
      case 'enqueue':
        final next = arguments['next'] == true;
        final lots = QueueWindow.lots(queueFromJson(arguments['items']));
        // Each lot to play next goes in ahead of the one before it, unless
        // there is nothing there: then the first starts playing, and the
        // rest follow it.
        final ahead = next && device.hasQueue;
        for (final (at, lot) in (ahead ? lots.reversed : lots).indexed) {
          ask(device, action, {
            'items': [for (final item in lot) queueItemToJson(item)],
            'next': ahead || (next && at == 0),
          });
        }
      default:
        ask(device, action, arguments);
    }
  }

  /// Sends [action] to [device], returning the command's ID and how long it
  /// may be on the way, or `null` if there is nothing to send it by. Unless
  /// it [answers], no answer comes.
  ({String id, Duration onItsWay})? send(
    RemoteDevice device,
    String action,
    Json arguments, {
    bool answers = true,
  }) {
    final channel = _ref.read(devicesChannelProvider);
    if (channel.current == null) return null;
    final id = '${++_commands}';
    _commandedDevices[id] = device.name;
    if (_commandedDevices.length > 50) {
      _commandedDevices.remove(_commandedDevices.keys.first);
    }
    final frame = jsonEncode({
      ...arguments,
      'type': 'command',
      'to': device.id,
      'id': id,
      'action': action,
      if (answers) 'answers': true,
    });
    channel.send(frame);
    return (id: id, onItsWay: onTheWay(utf8.encode(frame).length));
  }

  /// An ID for this device's answer to a command.
  String answerId() => 'a${++_commands}';

  /// Sends [action] to [device], and waits for its answer.
  void ask(RemoteDevice device, String action, Json arguments) {
    _asks.add((device: device.id, action: action));
    final sent = send(device, action, arguments);
    if (sent == null) return sayOutOfTouch(device);
    final id = sent.id;
    final wait =
        (action == 'start_radio' ? radioWait : answerWait) + sent.onItsWay;
    _asked[id] = _Asked(
      device: device.id,
      action: action,
      timer: Timer(wait, () => _unanswered(id)),
    );
    _waiting ??= Timer(waitingShownAfter, () {
      if (_asked.isNotEmpty) {
        _devicesNow.waitingFor(device.name);
      }
    });
  }

  void _sendVolume(RemoteDevice device, double level) {
    if (_volumeGap?.isActive ?? false) {
      _volumeNext = (device, level);
      return;
    }
    // Not waited on: a drag would be all waiting.
    if (send(device, 'volume', {'level': level}, answers: false) == null) {
      return sayOutOfTouch(device);
    }
    _volumeGap = Timer(volumeEvery, () {
      final next = _volumeNext;
      _volumeNext = null;
      if (next != null) _sendVolume(next.$1, next.$2);
    });
  }

  /// Stops waiting on [id].
  _Asked? _heardBack(String id) {
    final asked = _asked.remove(id);
    asked?.timer.cancel();
    if (_asked.isEmpty) {
      _waiting?.cancel();
      _waiting = null;
      if (_ref.read(devicesProvider).waitingFor != null) {
        _devicesNow.waitingFor(null);
      }
    }
    return asked;
  }

  /// Stops waiting on what was asked [of] a device, or of any.
  void forgetAsked({String? of}) {
    for (final id in [
      for (final MapEntry(:key, :value) in _asked.entries)
        if (of == null || value.device == of) key,
    ]) {
      _heardBack(id);
    }
  }

  void _unanswered(String id) {
    final name = _commandedDevices[id];
    final asked = _heardBack(id);
    if (asked == null) return;
    // One from before answers says nothing of what changed nothing.
    if (!_seenWhenDone.contains(asked.action) &&
        !_answering.contains(asked.device)) {
      return;
    }
    _failures.add(CommandFailure(asked.device, unanswered: true));
    _say("$name didn't answer. It may be asleep: open Modulo there.");
  }

  /// Notes that the device [answer] is from answers commands: it says when
  /// one comes to nothing. Returns the ID of the command it answers.
  String answering(Json answer) {
    if (answer['from'] case final String from) _answering.add(from);
    return '${answer['re']}';
  }

  /// The command with the ID [id] was answered: done, or not for [problem].
  void answered(String id, String? problem) {
    final asked = _heardBack(id);
    if (problem == null) return;
    final name = _commandedDevices.remove(id);
    if (name == null) return;
    _failures.add(CommandFailure(asked?.device ?? ''));
    _say("$name couldn't do that. $problem");
  }

  /// The command with the ID [id] could not be delivered, for [reason].
  void undelivered(String id, {String? reason}) {
    final asked = _heardBack(id);
    final name = _commandedDevices.remove(id);
    // An answer, which nobody is waiting to hear failed.
    if (name == null) return;
    _failures.add(CommandFailure(asked?.device ?? ''));
    _say(
      reason == 'not_allowed'
          ? "$name doesn't let those listening do that."
          : "$name isn't reachable just now.",
    );
  }

  void dispose() {
    for (final timer in [
      _outOfTouchSaid,
      _waiting,
      _volumeGap,
      for (final asked in _asked.values) asked.timer,
    ]) {
      timer?.cancel();
    }
    unawaited(_asks.close());
    unawaited(_failures.close());
  }
}

final deviceCommandsProvider = Provider<DeviceCommands>((ref) {
  final commands = DeviceCommands(ref);
  ref.onDispose(commands.dispose);
  return commands;
});

/// A command waiting on an answer.
class _Asked {
  const _Asked({
    required this.device,
    required this.action,
    required this.timer,
  });

  /// The ID of the device asked.
  final String device;
  final String action;
  final Timer timer;
}
