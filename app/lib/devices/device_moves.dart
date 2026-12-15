import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_commands.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/devices_state.dart';
import 'package:modulo/devices/playing_reporter.dart';
import 'package:modulo/devices/queue_window.dart';
import 'package:modulo/devices/server_time.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/playback/local_player.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/social/in_step.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_follow.dart';
import 'package:modulo/system/precise_clock.dart';

/// Moves music between devices: from this one, or one the app controls, to
/// another, or here. Where it was, it plays on until it is heard playing
/// where it goes, and only then pauses. If it never is, nothing has been
/// lost.
class DeviceMoves {
  DeviceMoves(this._ref) {
    // Asked to play after all.
    _asks = _commands.asks.listen((asked) {
      if (const {'play', 'resume', 'jump'}.contains(asked.action)) {
        _calledOff.remove(asked.device);
        _takenFrom.remove(asked.device);
      }
    });
  }

  final Ref _ref;
  late final StreamSubscription<({String device, String action})> _asks;
  bool _disposed = false;

  DevicesState get _devices => _ref.read(devicesProvider);

  DevicesNotifier get _devicesNow => _ref.read(devicesProvider.notifier);

  PlaybackController get _controller => _ref.read(playbackProvider.notifier);

  /// This device's own playback, whichever device the app controls.
  LocalPlayer get _own => _ref.read(localPlayerProvider.notifier);

  /// What this device plays, as the server is told.
  PlayingReporter get _reporter => _ref.read(playingReporterProvider);

  /// What is asked of other devices, and their answers.
  DeviceCommands get _commands => _ref.read(deviceCommandsProvider);

  void _say(String message) =>
      _ref.read(deviceNoticeProvider.notifier).say(message);

  /// How long music being moved has to start where it goes: streamed from
  /// a source, it can take this long.
  static const startWait = Duration(seconds: 35);

  /// How near to where it was sent music called off says it is, starting
  /// late: an older app says so within the half second.
  static const lateStartWithin = Duration(seconds: 3);

  /// Music moved counts as playing where it went once it has played on
  /// this long: a system that will not let an app play pauses it again
  /// straight away, after it has said that it plays.
  static const holdsFor = Duration(seconds: 1);

  _Move? _move;

  /// What was called off before it had opened where it was sent, by that
  /// device's ID: see [_checkCalledOff].
  final _calledOff = <String, PlayerSnapshot>{};

  /// What was brought here from a device out of touch, by that device's ID,
  /// and when: see [_checkTakenFrom].
  final _takenFrom = <String, ({PlayerSnapshot music, DateTime at})>{};

  /// Where music moving from this device or [source] is, and when, for the
  /// device it goes to to start in step with it while it plays on here or
  /// there: see [playInStep].
  Future<Json> _whereItIs(RemoteDevice? source, PlayerSnapshot music) async {
    final ahead = _ref.read(serverTimeProvider).ahead;
    if (!music.playing || ahead == null) return const {};
    final clock = _ref.read(clockProvider);
    if (source != null) {
      final now = clock();
      return PlayingReporter.whenItWas(
        source.positionAt(now),
        now,
        ahead,
        exact: source.exact,
      );
    }
    Heard? heard;
    try {
      heard = await hear(_ref.read(playbackEngineProvider), clock);
    } on Object {
      // Said roughly, then.
    }
    final exact =
        heard != null &&
        !heard.position.isNegative &&
        (heard.position - music.position).abs() < const Duration(seconds: 2);
    return exact
        ? PlayingReporter.whenItWas(
            heard.position,
            heard.at,
            ahead,
            exact: true,
          )
        : PlayingReporter.whenItWas(
            music.position,
            clock(),
            ahead,
            exact: false,
          );
  }

  // --- Moving music between devices -------------------------------------------
  //
  // Where it was, it plays on until it is heard playing where it goes, and
  // only then pauses. If it never is, nothing has been lost.

  /// Moves the music in the player, this device's or the one's the app
  /// controls, to [device], which the app then controls. Paused music
  /// moves paused.
  ///
  /// What moves is the music in the player, unless it is another's: what
  /// device [from] has, or this one's own with [fromHere]. The player only
  /// follows music that was in it; music moved between two others leaves
  /// it where it was.
  Future<void> moveTo(
    RemoteDevice device, {
    RemoteDevice? from,
    bool fromHere = false,
  }) async {
    final playback = _ref.read(playbackProvider);
    final inPlayer = musicSource(playback);
    final RemoteDevice? source = fromHere
        ? null
        : from == null
        ? inPlayer
        : _devices.devices[from.id] ?? from;
    if (source?.id == device.id) return;
    final follow = source?.id == inPlayer?.id;
    final now = _ref.read(clockProvider)();
    final PlayerSnapshot music;
    if (source == null) {
      music = _reporter.ownSnapshot();
    } else {
      final played = source.state;
      if (played == null) return;
      music = played.copyWith(
        position: source.positionAt(now),
        playing: source.playing,
      );
    }
    if (music.current == null) return;
    final fitted = QueueWindow.fit(music.copyWith(clearError: true));
    final when = await _whereItIs(source, fitted);
    cancelMove(except: device.id);
    _calledOff.remove(device.id);
    final sent = _commands.send(device, 'play', {...fitted.toJson(), ...when});
    if (sent == null) return _commands.sayOutOfTouch(device);
    final move = _Move(
      music: fitted,
      from: source,
      to: device,
      command: sent.id,
      handed: _devices.handedTo,
      follow: follow,
    );
    _move = move;
    move.timers.addAll([
      Timer(DeviceCommands.answerWait + sent.onItsWay, () {
        if (!move.heard) {
          _failed(move, "It didn't answer, and may be asleep.");
        }
      }),
      Timer(startWait + sent.onItsWay, () {
        final there = _devices.devices[device.id];
        if (there != null &&
            there.playing &&
            _sameSong(there.state?.current, fitted.current)) {
          unawaited(_arrivedThere(move));
        } else {
          _failed(move, "It didn't start there.");
        }
      }),
    ]);
    _devicesNow.moving(Moving(name: device.name, to: device.id));
  }

  /// Starts [items] on [device], or on this device where it is `null`, in
  /// place of what it plays. The player stays on the device it was on,
  /// unless it is this one they start on: it comes back here. Returns what
  /// puts back what was replaced, where something was.
  Future<void Function()?> playOn(
    RemoteDevice? device,
    List<QueueItem> items, {
    int startAt = 0,
  }) async {
    if (items.isEmpty) return null;
    if (device == null) {
      final before = _reporter.ownSnapshot();
      cancelMove();
      await _own.playList(items, startAt: startAt);
      _controller.controlThisDevice();
      if (before.current == null) return null;
      return () => unawaited(_controller.playSnapshot(before));
    }
    final there = _devices.devices[device.id] ?? device;
    final said = there.state;
    final before = said?.current == null
        ? null
        : said!.copyWith(
            position: there.positionAt(_ref.read(clockProvider)()),
            playing: there.playing,
          );
    _calledOff.remove(device.id);
    _commands.ask(
      device,
      'play',
      QueueWindow.fit(
        PlayerSnapshot(queue: items, index: startAt, playing: true),
      ).toJson(),
    );
    return () => before == null
        ? _commands.ask(device, 'pause', const {})
        : _commands.ask(device, 'play', QueueWindow.fit(before).toJson());
  }

  /// Brings what [device] plays, or last played, to this device, from where
  /// it is. It pauses there once it plays here. Paused music comes paused,
  /// unless told to [play].
  Future<void> moveHere(RemoteDevice device, {bool? play}) async {
    final playback = _ref.read(playbackProvider);
    final controlled = playback.remote;
    final from = controlled?.id == device.id ? controlled! : device;
    final played = from.state;
    if (played == null || played.current == null) return;
    final music = played.copyWith(
      position: from.positionAt(_ref.read(clockProvider)()),
      playing: play ?? from.playing,
      clearError: true,
    );
    cancelMove(except: device.id);
    final move = _Move(
      music: music,
      from: from,
      wasControlled: controlled?.id == device.id,
      handed: _devices.handedTo,
    );
    _move = move;
    move.timers.add(Timer(startWait, () => _hereTimedOut(move)));
    _devicesNow.moving(
      Moving(name: _devices.self?.name ?? _ref.read(deviceNameProvider)),
    );
    move.inStep = music.playing && from.playing;
    final loaded = move.inStep
        ? await playInStep(music, from.positionAt, exact: from.exact)
        : await _controller.playSnapshot(music);
    if (!identical(_move, move)) return;
    if (!loaded) {
      _failed(move, '"${music.current!.track.title}" can\'t be played here.');
      return;
    }
    if (move.inStep) move.startedAt = _controller.localPosition;
    move.heard = true;
    checkHere();
  }

  /// How long music moved here is kept in step with where it was, which
  /// plays on until it hears that it plays here, and a moment more.
  static const inStepAfterMove = Duration(seconds: 4);

  /// Keeps music moved here in step with where it was, for a while.
  Timer? _moveStepping;
  InStep? _moveStep;

  /// Plays [snapshot] here in step with where it plays on, [other] saying
  /// where that is at a moment of this device's clock: opened paused, and
  /// started where the other will be as its sound begins, then kept in
  /// step for [inStepAfterMove], unless something else is played or
  /// sought meanwhile. [exact] as the other's word is. Returns whether it
  /// could be played.
  Future<bool> playInStep(
    PlayerSnapshot snapshot,
    Duration Function(DateTime at) other, {
    required bool exact,
    String? startedBy,
  }) async {
    final controller = _controller;
    final own = _own;
    final clock = _ref.read(clockProvider);
    final at = other(clock());
    final opened = await controller.playSnapshot(
      // A moment in, it waits until it is open, ready to start.
      snapshot.copyWith(
        position: at > Duration.zero ? at : const Duration(milliseconds: 1),
      ),
      play: false,
      startedBy: startedBy,
    );
    if (!opened || _disposed) return opened;
    _stopMoveStep();
    final inStep = _moveStep = InStep(
      engine: _ref.read(playbackEngineProvider),
      clock: clock,
      seek: own.seek,
      play: () => own.resume(startedBy: startedBy),
    );
    await inStep.start(other);
    final item = controller.localState.current;
    final until = clock().add(inStepAfterMove);
    var stepping = false;
    _moveStepping = Timer.periodic(PartyFollower.stepEvery, (_) async {
      final local = controller.localState;
      final now = clock();
      if (now.isAfter(until) ||
          !identical(local.current, item) ||
          !local.playing ||
          // The party's host is followed instead.
          _ref.read(partyProvider).following ||
          // Sought by the person meanwhile.
          (controller.localPosition - other(now)).abs() >
              const Duration(seconds: 2)) {
        _stopMoveStep();
        return;
      }
      if (stepping) return;
      stepping = true;
      try {
        await inStep.step(other, exact: exact);
      } finally {
        stepping = false;
      }
    });
    return true;
  }

  void _stopMoveStep() {
    _moveStepping?.cancel();
    _moveStepping = null;
    final inStep = _moveStep;
    _moveStep = null;
    if (inStep != null && !_disposed) unawaited(inStep.stop());
  }

  static bool _sameSong(QueueItem? a, QueueItem? b) =>
      a != null &&
      b != null &&
      // A song not yet added has another ID once it has been.
      (a.track.id == b.track.id ||
          a.track.title == b.track.title && a.track.artist == b.track.artist);

  /// Whether music being moved has got to [device].
  void _checkThere(RemoteDevice device) {
    final move = _move;
    if (move == null || move.to?.id != device.id || !device.online) return;
    move.heard = true;
    final said = device.state;
    final music = move.music;
    if (said == null || !_sameSong(said.current, music.current)) return;
    if (said.duration > Duration.zero) move.opened = true;
    if (said.error case final error?) return _failed(move, error);
    if (music.playing) {
      if (!said.playing) {
        if (move.holding != null) {
          _failed(
            move,
            'It paused right away. Modulo may need to be open on screen '
            'there.',
          );
        }
        return;
      }
      if (move.holding != null) return;
      final along = said.position - music.position;
      // Open, as its length says, or under way.
      final began =
          said.duration > Duration.zero ||
          along > Duration.zero && along < const Duration(seconds: 10);
      if (!began) return;
      move.holding = Timer(holdsFor, () {
        move.holding = null;
        final there = _devices.devices[device.id];
        // Out of touch meanwhile, it is waited for again.
        if (there != null && there.online && there.playing) {
          unawaited(_arrivedThere(move));
        }
      });
      return;
    }
    unawaited(_arrivedThere(move));
  }

  /// Whether music being moved here plays here.
  void checkHere() {
    final move = _move;
    if (move == null || move.to != null) return;
    final local = _controller.localState;
    final music = move.music;
    // The very one asked for, until it is added and takes its place.
    final there =
        identical(local.current, music.current) ||
        move.heard && _sameSong(local.current, music.current);
    if (!there) return;
    if (local.error case final error?) return _failed(move, error);
    if (!music.playing) {
      if (move.heard) _arrivedHere(move);
      return;
    }
    if (!local.playing) return;
    // Started in step, it was sought on from where it was sent: under way
    // from there.
    final from = move.inStep ? move.startedAt : music.position;
    final along = from == null ? null : _controller.localPosition - from;
    if (local.duration > Duration.zero ||
        along != null &&
            along > Duration.zero &&
            along < const Duration(seconds: 10)) {
      _arrivedHere(move);
    }
  }

  void _hereTimedOut(_Move move) {
    final local = _controller.localState;
    if (!_sameSong(local.current, move.music.current)) {
      // Something else was chosen meanwhile.
      _endMove();
    } else if (local.playing || local.duration > Duration.zero) {
      _arrivedHere(move);
    } else {
      _failed(move, "It didn't start.");
    }
  }

  Future<void> _arrivedThere(_Move move) async {
    _endMove();
    final to = move.to!;
    var device = _devices.devices[to.id] ?? to;
    final from = move.from;
    final fromNow = from == null ? null : _devices.devices[from.id] ?? from;
    final playsOn = fromNow?.playing ?? _controller.localState.playing;
    if (move.music.playing && !playsOn && (fromNow?.online ?? true)) {
      // Paused as it went: paused is what was wanted.
      _commands.send(device, 'pause', const {});
      if (device.state case final said?) {
        device = device.withState(
          said.copyWith(playing: false),
          heardAt: _ref.read(clockProvider)(),
        );
      }
    } else if (fromNow != null && fromNow.playing) {
      _commands.send(fromNow, 'pause', const {});
    }
    if (!move.follow) {
      // Moved between devices the player was not on: it stays where it
      // was, and what moved stops where it came from.
      if (from == null) await _own.pause();
      return;
    }
    final fromHere = from == null || move.handed == from.id;
    final controlled = _controller.control(device, pauseHere: from == null);
    _devicesNow.handedTo(fromHere ? device.id : null);
    await controlled;
  }

  void _arrivedHere(_Move move) {
    _endMove();
    final from = _devices.devices[move.from!.id] ?? move.from!;
    if (!move.music.playing) return;
    if (from.playing) {
      _commands.send(from, 'pause', const {});
    } else if (!from.online) {
      // Out of touch, it may be playing on there: paused once heard from.
      _takenFrom[from.id] = (music: move.music, at: _ref.read(clockProvider)());
    }
  }

  /// What was brought here from a device out of touch may have played on
  /// there. Heard from again, still playing it, the device is paused: only
  /// what it says once back counts, not what it said before it went, which
  /// the server tells first. Playing something else, it is left be.
  void _checkTakenFrom(RemoteDevice device) {
    final taken = _takenFrom[device.id];
    final said = device.state;
    if (taken == null || !device.online || said == null) return;
    if (!device.heardAt.isAfter(taken.at)) return;
    _takenFrom.remove(device.id);
    if (device.playing &&
        taken.music.queue.any((item) => _sameSong(item, said.current))) {
      _commands.send(device, 'pause', const {});
    }
  }

  /// Music being moved did not get there: it plays on where it was.
  void _failed(_Move move, String problem) {
    if (!identical(_move, move)) return;
    _endMove();
    final from = move.from;
    final fromNow = from == null ? null : _devices.devices[from.id] ?? from;
    if (move.to case final to?) {
      _callOff(move);
      final playsOn = fromNow?.playing ?? _controller.localState.playing;
      final where = fromNow == null ? 'here' : 'on ${fromNow.name}';
      _say(
        "Couldn't move to ${to.name}. $problem"
        "${playsOn ? ' Still playing $where.' : ''}",
      );
    } else if (fromNow != null) {
      // Where the player never came here, nothing here has changed.
      if (move.wasControlled && _ref.read(playbackProvider).remote == null) {
        // Also where it has yet to say that it plays: it may be about to.
        unawaited(_own.pause());
        unawaited(_controller.control(fromNow, pauseHere: true));
        _devicesNow.handedTo(move.handed);
      }
      _say(
        "Couldn't play it on this device. $problem"
        "${fromNow.playing ? ' Still playing on ${fromNow.name}.' : ''}",
      );
    }
  }

  /// Gives up moving music, which stays where it was: where it was sent
  /// is told to, unless that is [except].
  void cancelMove({String? except}) {
    final move = _move;
    if (move == null) return;
    if (move.to != null && move.to!.id != except) _callOff(move);
    _endMove();
  }

  /// The device music was sent to may yet act on it, so it is paused there.
  /// Not if that plays on with something of its own.
  void _callOff(_Move move) {
    final to = move.to;
    if (to == null || !move.music.playing) return;
    final there = _devices.devices[to.id] ?? to;
    if (!there.playing || _sameSong(there.state?.current, move.music.current)) {
      _commands.send(there, 'pause', const {});
      if (!move.opened) _calledOff[to.id] = move.music;
    }
  }

  /// An app from before commands went in turns takes in a pause while it
  /// opens the music, and then plays: as a phone asleep does once it wakes.
  /// So what was called off before it opened is paused again, once, if it
  /// starts where it was sent. Playing on past there is not starting.
  void _checkCalledOff(RemoteDevice device, {RemoteDevice? was}) {
    final music = _calledOff[device.id];
    final said = device.state;
    if (music == null || said == null || !device.online || !device.playing) {
      return;
    }
    if (!_sameSong(said.current, music.current)) return;
    final before = was?.state;
    if (before != null &&
        was!.playing &&
        before.duration > Duration.zero &&
        _sameSong(before.current, said.current)) {
      return;
    }
    if ((said.position - music.position).abs() > lateStartWithin) return;
    _calledOff.remove(device.id);
    _commands.send(device, 'pause', const {});
  }

  void _endMove() {
    final move = _move;
    if (move == null) return;
    _move = null;
    move.holding?.cancel();
    for (final timer in move.timers) {
      timer.cancel();
    }
    if (!_disposed) _devicesNow.moving(null);
  }

  /// Has the app control [device]. Nothing stops.
  Future<void> control(RemoteDevice device) =>
      _controller.control(_devices.devices[device.id] ?? device);

  /// Has the app control this device again.
  void controlThisDevice() => _controller.controlThisDevice();

  // --- What the devices channel brings ----------------------------------------

  /// The server welcomed this device, saying which devices the account has.
  void welcomed() => _devices.devices.values.forEach(_checkTakenFrom);

  /// The server told of [device], which was [was].
  void heard(RemoteDevice device, {RemoteDevice? was}) {
    _checkThere(device);
    _checkCalledOff(device, was: was);
    _checkTakenFrom(device);
  }

  /// The device with [id] was taken off the list, [how].
  void removed(Object? id, String how) {
    if (_move case final move? when move.to?.id == id) {
      _failed(move, 'It was $how.');
    }
  }

  /// The command with [id] was answered, done or not for [problem]: returns
  /// whether it was the one that sent music on its way.
  bool answered(String id, String? problem) {
    final move = _move;
    if (move == null || move.command != id) return false;
    if (problem == null) {
      move.heard = true;
    } else {
      _failed(move, problem);
    }
    return true;
  }

  /// The command with [id] could not be delivered: returns whether it was
  /// the one that sent music on its way.
  bool undelivered(String id) {
    final move = _move;
    if (move == null || move.command != id) return false;
    _failed(move, "It isn't reachable just now.");
    return true;
  }

  /// Someone else is signed in, or no one: what was on its way stays where
  /// it was.
  void forget() => _endMove();

  void dispose() {
    _disposed = true;
    unawaited(_asks.cancel());
    for (final timer in [_moveStepping, ...?_move?.timers, _move?.holding]) {
      timer?.cancel();
    }
  }
}

final deviceMovesProvider = Provider<DeviceMoves>((ref) {
  final moves = DeviceMoves(ref);
  ref.onDispose(moves.dispose);
  return moves;
});

/// Music on its way between devices.
class _Move {
  _Move({
    required this.music,
    this.from,
    this.to,
    this.command,
    this.wasControlled = false,
    this.handed,
    this.follow = true,
  });

  /// Whether the player goes with it: only where it was the music in it.
  final bool follow;

  /// What moves, as it was.
  final PlayerSnapshot music;

  /// The device it comes from; `null` for this one.
  final RemoteDevice? from;

  /// The device it goes to; `null` for this one.
  final RemoteDevice? to;

  /// The ID of the command that sent it, where it was sent.
  final String? command;

  /// Whether the app controlled the device it comes from.
  final bool wasControlled;

  /// [DevicesState.handedTo], as it was.
  final String? handed;

  /// Whether where it goes has been heard from since.
  bool heard = false;

  /// Whether it has said it has the music open.
  bool opened = false;

  /// Whether it comes here in step with where it plays on, and where it
  /// started here, once it has.
  bool inStep = false;
  Duration? startedAt;

  /// Running while it has begun playing there and has yet to hold.
  Timer? holding;

  final timers = <Timer>[];
}
