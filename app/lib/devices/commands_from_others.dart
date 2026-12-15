import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_commands.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/device_moves.dart';
import 'package:modulo/devices/devices_channel.dart';
import 'package:modulo/devices/playing_reporter.dart';
import 'package:modulo/devices/server_time.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/playback/local_player.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/system/precise_clock.dart';

/// Does what other devices ask of this one's own playback, whichever device
/// the app controls, one command after another, and answers those that ask
/// for it: that it came, or what went wrong. A command that waited while
/// this device slept is not done.
class CommandsFromOthers {
  CommandsFromOthers(this._ref);

  final Ref _ref;
  bool _disposed = false;

  PlaybackController get _controller => _ref.read(playbackProvider.notifier);

  /// This device's own playback, whichever device the app controls.
  LocalPlayer get _own => _ref.read(localPlayerProvider.notifier);

  /// What this device plays, as the server is told.
  PlayingReporter get _reporter => _ref.read(playingReporterProvider);

  /// What is asked of other devices, and the IDs of answers.
  DeviceCommands get _commands => _ref.read(deviceCommandsProvider);

  /// Music on its way between devices.
  DeviceMoves get _moves => _ref.read(deviceMovesProvider);

  /// A command older than this when it arrives is not done: the device was
  /// asleep, and whoever sent it has given up.
  static const tooOld = Duration(seconds: 15);

  /// How long one command keeps the next waiting. They are done in the
  /// order they came, but a track slow to open must not hold up a pause.
  static const _turn = Duration(seconds: 2);

  /// The furthest into a track a seek goes. Not written as a shift: past 31
  /// bits, a web browser shifts to zero.
  static final int _furthestMs = const Duration(days: 1).inMilliseconds;

  /// What another device last asked this one to play, to be answered if
  /// it fails as it starts.
  ({Json command, QueueItem wanted, DateTime at})? _startedFor;

  /// Commands from other devices, one after another.
  Future<void> _turns = Future<void>.value();

  /// Takes [command], come from another device: [onItsWay] is how long it
  /// may have been on the way. Answered at once that it came, it is done
  /// after the ones before it.
  void commanded(Json command, Duration onItsWay) {
    if (_isTooOld(command, onItsWay)) {
      _answer(command, 'It was asleep and missed this.');
      // What else came meanwhile is as old: connected again, none of it is
      // heard, and the clocks are compared afresh.
      _ref.read(devicesChannelProvider).restart();
      return;
    }
    _answer(command);
    if (command['action'] != 'volume') _reporter.asked();
    _turns = _turns.then(
      (_) => _obey(command).timeout(_turn, onTimeout: () {}),
    );
  }

  bool _isTooOld(Json command, Duration onItsWay) {
    final sentAt = command['sent_at'];
    final ahead = _ref.read(serverTimeProvider).ahead;
    if (sentAt is! num || ahead == null) return false;
    final serverNow = _ref.read(clockProvider)().add(ahead);
    final sent = DateTime.fromMillisecondsSinceEpoch(sentAt.round());
    return serverNow.difference(sent) > tooOld + onItsWay;
  }

  /// Answers [command], where it asks for that: that it came, or [problem].
  void _answer(Json command, [String? problem]) {
    if (command['answers'] != true || command['from'] is! String) return;
    _ref
        .read(devicesChannelProvider)
        .send(
          jsonEncode({
            'type': 'command',
            'to': command['from'],
            'id': _commands.answerId(),
            'action': DeviceCommands.answerAction,
            're': command['id'],
            'problem': ?problem,
          }),
        );
  }

  /// Does what another device asked of this one's own playback, whichever
  /// device the app controls, and answers with what went wrong.
  Future<void> _obey(Json command) async {
    if (_disposed) return;
    String? problem;
    try {
      problem = await _do(command);
    } on ServerException catch (error) {
      problem = error.message;
    } on Object catch (error, stackTrace) {
      log(
        'Could not do what another device asked',
        name: 'modulo.devices',
        error: error,
        stackTrace: stackTrace,
      );
      problem = 'Something went wrong there.';
    }
    if (problem != null && !_disposed) _answer(command, problem);
  }

  /// Does [command], returning what stopped it, if anything did.
  ///
  /// Only starting music here brings the player back from another device.
  /// What another device does here is shown by the player, not said.
  Future<String?> _do(Json command) async {
    final controller = _controller;
    final own = _own;
    final by = switch (command['from_name']) {
      final String name when name.isNotEmpty => name,
      _ => 'Another device',
    };
    const changed = 'Its queue has changed. Try again.';
    int number(String key) => (command[key] as num?)?.toInt() ?? -1;
    final wasControlling = _ref.read(playbackProvider).remote != null;

    switch (command['action']) {
      case 'play':
        final snapshot = PlayerSnapshot.fromJson(command);
        final wanted = snapshot.current;
        if (wanted == null) return 'There was nothing in it to play.';
        _moves.cancelMove();
        _reporter.awaitingSound = snapshot.playing;
        _startedFor = (
          command: command,
          wanted: wanted,
          at: _ref.read(clockProvider)(),
        );
        // Moved here as it plays on where it was: in step with it.
        final said = snapshot.playing
            ? saidAt(command, _ref.read(serverTimeProvider).ahead)
            : null;
        final played = said == null
            ? await controller.playSnapshot(snapshot, startedBy: by)
            : await _moves.playInStep(
                snapshot,
                (at) => snapshot.position + at.difference(said.at),
                exact: said.exact,
                startedBy: by,
              );
        if (!played) {
          return 'It can\'t play "${wanted.track.title}" just now.';
        }
      case 'resume':
        if (controller.localState.current == null) {
          return 'It has nothing to play.';
        }
        controller.controlThisDevice();
        final resumed = own.resume(startedBy: by);
        final local = controller.localState;
        // A failure that was there already is no answer to this.
        if (local.error == null) {
          _startedFor = (
            command: command,
            wanted: local.current!,
            at: _ref.read(clockProvider)(),
          );
        }
        await resumed;
        return _heldBack;
      case 'start_radio':
        final station = RadioStation.fromJson(command['station']);
        if (station == null) return "It doesn't know that kind of radio.";
        _moves.cancelMove();
        _reporter.awaitingSound = true;
        await own.startRadio(
          station.seed,
          title: station.title,
          first: queueItemFromJson(command['first']),
          startedBy: by,
        );
        // Only once it has found something to play.
        controller.controlThisDevice();
        return _heldBack;
      case 'pause':
        await own.pause();
      case 'next':
        await own.next();
        return _heldBack;
      case 'previous':
        await own.previous();
        return _heldBack;
      case 'seek':
        await own.seek(
          Duration(milliseconds: number('position_ms').clamp(0, _furthestMs)),
        );
      case 'jump':
        final at = _placeOf(command, number('index'));
        if (at == null) return changed;
        // It starts music here.
        if (wasControlling && !controller.localState.playing) {
          controller.controlThisDevice();
        }
        await own.jumpTo(at, askedElsewhere: true);
        return _heldBack;
      case 'volume':
        if (command['level'] case final num level) {
          _ref.read(volumeProvider.notifier).setHere(level.toDouble());
          // The player may be showing another device's: only this says so.
          _reporter.changed();
        }
      case 'shuffle':
        if ((command['on'] == true) != controller.localState.shuffled) {
          await own.toggleShuffle();
        }
      case 'repeat':
        final mode = Repeat.values
            .where((repeat) => repeat.name == command['mode'])
            .firstOrNull;
        if (mode == null) return null;
        await own.setRepeat(mode);
      case 'enqueue':
        final items = queueFromJson(command['items']);
        // Into an empty queue, it starts playing.
        final starts = controller.localState.queue.isEmpty;
        final at = number('at');
        final added = await own.enqueue(
          items,
          next: command['next'] == true,
          // Where it was asked for, in the part of the queue told of.
          at: at < 0 ? null : _reporter.window.start + at,
          fromElsewhere: true,
        );
        if (added == 0) return "It can't play any of that just now.";
        if (starts) controller.controlThisDevice();
      case 'move':
        final at = _placeOf(command, number('from_index'));
        if (at == null) return changed;
        await own.moveInQueue(at, _reporter.window.start + number('to_index'));
      case 'remove':
        final at = _placeOf(command, number('index'));
        if (at == null) return changed;
        await own.removeFromQueue(at);
      case 'clear_up_next':
        // Cleared by whoever controls this device, autoplay is turned off
        // here, as it is there; not by someone listening to its party.
        if (command['autoplay'] == false && command['party'] == null) {
          await own.clear();
        } else {
          await own.clearUpNext();
        }
      case 'stop_radio':
        await own.stopRadio(dropSongs: command['drop'] == true);
    }
    return null;
  }

  String? get _heldBack => switch (_controller.localState.error) {
    final error? when _heldBackBy.contains(error) => error,
    _ => null,
  };

  /// Why this device may not start sound when told to, as it says.
  static const _heldBackBy = {PlaybackBlocked.message, NoAudioOutput.message};

  /// Where in the queue a place another device named is. A place in a queue
  /// that has changed since is `null`, rather than the wrong track's,
  /// unless the track named is still there.
  int? _placeOf(Json command, int told) {
    if (told < 0) return null;
    final at = _reporter.window.start + told;
    final version = (command['queue_version'] as num?)?.toInt();
    if (version == null || version == _reporter.queueVersion) return at;
    final track = _controller.localState.queue.elementAtOrNull(at)?.track.id;
    return track != null && track == command['track'] ? at : null;
  }

  /// Answers what another device asked this one to play, if it failed as
  /// it started: what plays here has changed.
  void checkStarted() {
    final local = _controller.localState;
    if (_startedFor case (:final command, :final wanted, :final at)?
        when identical(local.current, wanted)) {
      if (local.error case final error?) {
        _startedFor = null;
        // Long after, it is no answer: the player shows it.
        if (_ref.read(clockProvider)().difference(at) < DeviceMoves.startWait) {
          _answer(command, PlayingReporter.short(error));
        }
      }
    }
  }

  void dispose() => _disposed = true;
}

final commandsFromOthersProvider = Provider<CommandsFromOthers>((ref) {
  final obeyer = CommandsFromOthers(ref);
  ref.onDispose(obeyer.dispose);
  return obeyer;
});
