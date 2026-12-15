import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/commands_from_others.dart';
import 'package:modulo/devices/device_commands.dart';
import 'package:modulo/devices/device_moves.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/devices_channel.dart';
import 'package:modulo/devices/devices_state.dart';
import 'package:modulo/devices/playing_reporter.dart';
import 'package:modulo/devices/server_time.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_follow.dart';

export 'package:modulo/devices/devices_channel.dart' show thisPlatform;
export 'package:modulo/devices/devices_state.dart';

/// Passes on what comes over the devices channel (see [DevicesChannel]):
/// tells the server what this device plays, keeps [devicesProvider] up to
/// date, passes commands to other devices and obeys theirs.
///
/// While the server cannot be reached, the rest of the app goes on as it
/// would without it. A device controlled is then waited for: what is meant
/// for it is never done here in its place.
///
/// Devices answer the commands that ask them to (with
/// [DeviceCommands.answerAction], itself a
/// command): that one came, or what went wrong. A device from before
/// answers is known to have heard by what it says it plays.
class PlaybackSync {
  PlaybackSync(this._ref) {
    _ref
      ..listen(sessionProvider.select((session) => session.value?.identity), (
        _,
        _,
      ) {
        // The devices of whoever was signed in are not theirs to control,
        // nor their parties to be in.
        _moves.forget();
        _controller.controlThisDevice();
        _partyNow.forget();
        _channels.restart();
      })
      ..listen(
        partyProvider,
        (_, _) => _ref.read(partyFollowerProvider).check(),
      )
      ..listen(playbackProvider, (_, _) => _playbackChanged())
      ..listen(volumeProvider, (_, _) => _playbackChanged());
    _positions = _ref
        .read(playbackEngineProvider)
        .position
        .listen(_positionChanged);
    _channels = _ref.read(devicesChannelProvider);
    _heard = _channels.events.listen(
      (event) => switch (event) {
        ChannelFrame(:final text) => _received(text),
        ChannelLost() => _lostTouch(),
      },
    );
    // Out of sight, what plays here is told at once: the app may not get
    // to it later.
    _lifecycle = AppLifecycleListener(onHide: _reportNow);
  }

  /// A device out of touch this long is no longer said to be reconnecting.
  static const cantReachAfter = Duration(seconds: 30);

  final Ref _ref;

  /// Music on its way between devices.
  DeviceMoves get _moves => _ref.read(deviceMovesProvider);

  /// What other devices ask of this one.
  CommandsFromOthers get _obeyer => _ref.read(commandsFromOthersProvider);

  /// What is asked of other devices, and their answers.
  DeviceCommands get _commands => _ref.read(deviceCommandsProvider);
  late final AppLifecycleListener _lifecycle;
  late final StreamSubscription<Duration> _positions;

  /// The channel to the server, and what comes over it.
  late final DevicesChannel _channels;
  late final StreamSubscription<ChannelEvent> _heard;
  bool _disposed = false;

  /// What this device plays, as the server is told.
  PlayingReporter get _reporter => _ref.read(playingReporterProvider);

  /// Where the engine last said it was.
  Duration? _lastPosition;

  /// The server's clock, as far as it is known here.
  ServerTime get _time => _ref.read(serverTimeProvider);

  /// How far the server's clock is ahead of this device's, where it says.
  Duration? get _serverAhead => _time.ahead;

  /// The same, and the quickest round trip it was found by, for tests and
  /// live checks.
  @visibleForTesting
  ({Duration? ahead, Duration? trip}) get serverClock => _time.compared;

  PartyNotifier get _partyNow => _ref.read(partyProvider.notifier);

  Timer? _outOfTouch;

  DevicesState get _devices => _ref.read(devicesProvider);

  DevicesNotifier get _devicesNow => _ref.read(devicesProvider.notifier);

  PlaybackController get _controller => _ref.read(playbackProvider.notifier);

  /// Without the channel, other devices can no longer be known or
  /// controlled. One being controlled is waited for.
  void _lostTouch() {
    _reporter.stop();
    _time.stop();
    if (_disposed) return;
    final now = _ref.read(clockProvider)();
    _commands.forgetAsked();
    _devicesNow.lostTouch(now);
    final remote = _ref.read(playbackProvider).remote;
    if (remote != null) {
      _controller.mirror(
        _devices.devices[remote.id] ?? remote.copyWith(online: false),
      );
    }
    // Listening to a party, this device plays on by itself, and what would
    // be asked of the host waits, as for a device controlled.
    _partyNow.lostTouch();
  }

  /// Says, after a while, that a device controlled that is out of touch
  /// can't be reached, rather than that it is reconnecting.
  void _watchTouch() {
    final remote = _ref.read(playbackProvider).remote;
    if (remote == null || remote.online) {
      _outOfTouch?.cancel();
      _outOfTouch = null;
      if (_devices.cantReach) _devicesNow.cantReach(false);
      return;
    }
    _outOfTouch ??= Timer(cantReachAfter, () {
      _devicesNow.cantReach(true);
    });
  }

  void _say(String message) =>
      _ref.read(deviceNoticeProvider.notifier).say(message);

  // --- What the server says ------------------------------------------------

  void _received(String text) {
    final Json frame;
    try {
      frame = jsonDecode(text) as Json;
    } on Object {
      return;
    }
    final now = _ref.read(clockProvider)();
    switch (frame['type']) {
      case 'welcome':
        _channels.welcomed();
        _time.welcomed(frame['now'], now);
        _devicesNow.welcomed(frame, now: now, serverAhead: _serverAhead);
        _moves.welcomed();
        final remote = _ref.read(playbackProvider).remote;
        if (remote != null) {
          // Back in touch, if it is there.
          _controller.mirror(
            _devices.devices[remote.id] ?? remote.copyWith(online: false),
          );
        }
        _time.start();
        _partyNow.heard(
          frame['party'],
          now: now,
          serverAhead: _serverAhead,
          welcome: true,
        );
        // Whatever it was told before may not have reached it.
        _reporter.welcomed();
        // A new connection starts out awake.
        _channels.sayAwake();
        unawaited(_replaceStandInName());
      case 'device':
        final json = frame['device'];
        if (json is! Json || json['id'] is! String) return;
        final (:was, :device) = _devicesNow.heard(
          json,
          now: now,
          serverAhead: _serverAhead,
        );
        final id = device.id;
        _commands.forgetAsked(of: id);
        if (_ref.read(playbackProvider).remote?.id == id) {
          _controller.mirror(device);
        }
        _moves.heard(device, was: was);
      case 'device_removed':
        final id = frame['id'];
        final gone = _devicesNow.remove(id);
        // Taken off the list while offline, or else signed out.
        final how = frame['reason'] == 'removed' ? 'removed' : 'signed out';
        _moves.removed(id, how);
        if (gone != null && _ref.read(playbackProvider).remote?.id == id) {
          _controller.controlThisDevice();
          _say('${gone.name} was $how. Back to this device.');
        }
      case 'command':
        if (frame['action'] == DeviceCommands.answerAction) {
          _answered(frame);
        } else {
          _obeyer.commanded(
            frame,
            DeviceCommands.onTheWay(utf8.encode(text).length),
          );
        }
      case 'command_failed':
        _undelivered('${frame['id']}', reason: frame['reason'] as String?);
      case 'clock':
        if (_time.heard(frame, now) case final by?) _toldAgain(by);
      case 'party':
        // Hosting now: those listening keep in step by what it says, more
        // often, from now on.
        if (_partyNow.heard(
          frame['party'],
          now: now,
          serverAhead: _serverAhead,
        )) {
          _reporter.hostingNow();
        }
      case 'party_state':
        _partyNow.heardHost(frame, now, serverAhead: _serverAhead);
      case 'party_ended':
        _partyNow.ended('${frame['party']}', frame['reason']);
      case 'party_refused':
        _partyNow.refused(frame['reason']);
      case 'replaced':
        _channels.replaced();
      case 'error':
        log(
          'The server refused a frame: ${frame['message']}',
          name: 'modulo.devices',
        );
        // It may have been what this device plays, queue and all: the next
        // word brings all of it, rather than leave the others with a queue
        // from before.
        _reporter.tellAllNext();
    }
  }

  // --- The clocks -------------------------------------------------------------

  /// Moves what devices said of when they were where they were by [by], as
  /// the server's clock is now known better: the welcome's word on it is
  /// out by the time it took to come.
  void _toldAgain(Duration by) {
    if (by.abs() < const Duration(microseconds: 20)) return;
    _devicesNow.toldAgain(by);
    final remote = _ref.read(playbackProvider).remote;
    if (remote != null) {
      _controller.mirror(_devices.devices[remote.id] ?? remote.toldAgain(by));
    }
    _partyNow.toldAgain(by);
  }

  // --- Listen parties -----------------------------------------------------------

  // --- What this device plays changed -----------------------------------------

  void _playbackChanged() {
    final reporter = _reporter..countQueue();
    _obeyer.checkStarted();
    if (_devices.handedTo != null &&
        _ref.read(playbackProvider).remote == null) {
      _devicesNow.handedTo(null);
    }
    _watchTouch();
    _moves.checkHere();
    reporter.schedule();
  }

  void _positionChanged(Duration position) {
    final last = _lastPosition;
    _lastPosition = position;
    if (last == null) return;
    final step = position - last;
    const jump = Duration(seconds: 2);
    if (step.abs() < jump) {
      // Playing moves it a little at a time, and the first little is sound
      // begun, which whoever asked for it is waiting to hear of.
      if (step <= Duration.zero) return;
      _moves.checkHere();
      if (!_reporter.soundBegan()) return;
    }
    // Otherwise a jump, from seeking: worth saying at once.
    _reporter.jumped();
  }

  void _reportNow() => _reporter.reportNow();

  // --- Answers to what was asked ----------------------------------------------

  void _answered(Json answer) {
    final id = _commands.answering(answer);
    final problem = answer['problem'] as String?;
    if (_moves.answered(id, problem)) return;
    _commands.answered(id, problem);
  }

  void _undelivered(String id, {String? reason}) {
    if (_moves.undelivered(id)) return;
    _commands.undelivered(id, reason: reason);
  }

  /// What the app called a phone before it could ask the phone its name:
  /// every Android phone's host name is `localhost`. A phone signed in
  /// then keeps it on the server, as names are given at sign-in.
  static const standInNames = {'localhost (android)'};

  /// Gives this device its own name in place of a stand-in it was signed in
  /// with, once the server has said what it calls it. A name its owner gave
  /// it stays.
  Future<void> _replaceStandInName() async {
    final known = _devices.self?.name;
    final name = _ref.read(deviceNameProvider);
    if (known == null || !standInNames.contains(known) || name == known) {
      return;
    }
    try {
      await rename(name);
    } on Object catch (error) {
      // It is tried again the next time the channel opens.
      log('Could not rename this device: $error', name: 'modulo.devices');
    }
  }

  /// Renames this device on the server; throws if it cannot be reached.
  Future<void> rename(String name) async {
    final renamed = await _ref.read(serverApiProvider).renameDevice(name);
    _devicesNow.renamed(renamed);
  }

  /// Takes [device], offline, off the account's list until it connects
  /// again, as of now: should the server not take it, it is back, and
  /// why is said.
  Future<void> forget(RemoteDevice device) async {
    final id = device.id;
    final was = _devices.devices[id];
    if (was == null || was.online) return;
    _devicesNow.remove(id);
    try {
      await _ref.read(serverApiProvider).removeDevice(id);
    } on Object catch (error) {
      // Heard of since, it stands as the server said.
      if (_disposed || _devices.devices.containsKey(id)) return;
      _devicesNow.putBack(was);
      final name = was.name;
      final said = switch (error) {
        // Online again: that it is shows why.
        ServerException(code: 'device_online') => null,
        ServerException(code: 'not_found') =>
          "Couldn't remove $name: this server is older than the app.",
        _ => "Couldn't remove $name. $error",
      };
      if (said != null) _say(said);
    }
  }

  void dispose() {
    _disposed = true;
    for (final timer in [_outOfTouch]) {
      timer?.cancel();
    }
    unawaited(_positions.cancel());
    unawaited(_heard.cancel());
    _lifecycle.dispose();
  }
}

/// Created while signed in, by the app's shell.
final playbackSyncProvider = Provider<PlaybackSync>((ref) {
  final sync = PlaybackSync(ref);
  ref.onDispose(sync.dispose);
  return sync;
});
