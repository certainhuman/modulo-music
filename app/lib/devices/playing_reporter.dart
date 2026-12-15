import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/devices_channel.dart';
import 'package:modulo/devices/devices_state.dart';
import 'package:modulo/devices/queue_window.dart';
import 'package:modulo/devices/server_time.dart';
import 'package:modulo/devices/sync_channel.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/playback/local_player.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/social/in_step.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/system/precise_clock.dart';

/// Tells the server, and so the account's other devices, what this device
/// itself plays: soon after it changes, and while it plays, every
/// [heartbeat] (a party's host more often), saying when it was where it
/// says, as exactly as the engine can tell.
class PlayingReporter {
  PlayingReporter(this._ref);

  /// How often a device that is playing says how far in it is.
  static const heartbeat = Duration(seconds: 30);

  /// The same for a device hosting a listen party, whose members keep in
  /// step by it.
  static const hostBeat = Duration(seconds: 5);

  /// The same just after what a party's host plays has changed, a few
  /// times: those listening find sooner that its word holds.
  static const hostBeatAfterChange = Duration(seconds: 1);

  /// Where a report could only roughly say when this device was where it
  /// says, as when a song begins, it says it again exactly after this long.
  static const exactlyAfter = Duration(milliseconds: 300);

  /// Just after a change, the engine may not say where its sound is for a
  /// moment: a report waits this long at most for it to, rather than say
  /// roughly and then exactly, as those keeping in step would go by the
  /// rough word first. It asks every [askAgainEvery].
  static const exactlyWithin = Duration(milliseconds: 400);
  static const askAgainEvery = Duration(milliseconds: 25);

  /// Changes coming together are told together, after this long.
  static const settle = Duration(milliseconds: 250);

  /// The same for what another device just asked for, which it is waiting
  /// to see.
  static const settleAsked = Duration(milliseconds: 50);

  /// The most of an error another device is told.
  static const _longestError = 300;

  final Ref _ref;
  bool _disposed = false;

  // What this device has told, to tell only what changed.
  List<QueueItem>? _queue;
  int _queueVersion = 0;
  bool _queueToSend = true;
  String? _told;
  Timer? _settling;
  bool _settlingAsked = false;
  Timer? _beat;

  /// The part of the queue last told, which is what places in commands are
  /// places in.
  QueueWindow _window = QueueWindow.none;
  List<QueueItem> _windowed = const [];
  bool _windowDue = true;

  /// Running for a moment after another device asked something of this
  /// one.
  Timer? _justAsked;

  /// Whether another device asked this one to play and it has yet to say
  /// that sound has begun.
  bool _awaitingSound = false;

  /// Reports, one after another: one that says when this device was where
  /// it says waits a moment to ask the engine.
  Future<void> _sending = Future<void>.value();

  /// Running while a report has said only roughly when this device was
  /// where it says: one that says it exactly follows, a few times at most,
  /// where the engine can tell at all.
  Timer? _exactly;
  int _roughly = 0;
  bool _engineTells = false;

  /// How many of a party host's next beats come quicker, and what was
  /// last said to play, to tell that it changed.
  int _quickBeats = 0;
  ({int index, bool playing, QueueItem? current})? _lastSaid;

  /// The connection while the channel is open.
  SyncChannel? get _channel => _ref.read(devicesChannelProvider).current;

  /// The part of the queue last told: what places in commands are places in.
  QueueWindow get window => _window;

  /// The count of changes to the queue as told, which commands that name a
  /// place in it go by.
  int get queueVersion => _queueVersion;

  /// Another device just asked something of this one: what comes of it is
  /// told sooner, for a moment.
  void asked() {
    _justAsked?.cancel();
    _justAsked = Timer(const Duration(seconds: 1), () {});
  }

  /// Whether sound beginning here is waited for: another device asked this
  /// one to play, and is told as soon as it does.
  set awaitingSound(bool awaiting) => _awaitingSound = awaiting;

  /// Sound has moved on here: whether it is the sound waited for beginning
  /// (see [awaitingSound]), which is to be told at once.
  bool soundBegan() {
    if (!_awaitingSound || !_ref.read(localPlayerProvider).playing) {
      return false;
    }
    _awaitingSound = false;
    return true;
  }

  /// Counts a new queue here at once, so a command about a place in the
  /// queue is checked against the queue as it is.
  void countQueue() {
    final local = _ref.read(localPlayerProvider);
    if (!identical(local.queue, _queue)) {
      _queue = local.queue;
      _queueVersion++;
      _queueToSend = true;
      _windowDue = true;
    }
  }

  /// What plays here changed: it is told once what changes with it has.
  void changed() {
    countQueue();
    schedule();
  }

  /// Tells what plays here a moment from now, with whatever else changes
  /// meanwhile.
  void schedule() {
    if (_channel == null) return;
    final asked = _justAsked?.isActive ?? false;
    if ((_settling?.isActive ?? false) && (!asked || _settlingAsked)) return;
    _settling?.cancel();
    _settlingAsked = asked;
    _settling = Timer(asked ? settleAsked : settle, _report);
  }

  /// What plays here jumped, as by a seek, or sound began: told at once,
  /// and a party's host beats quicker for a while.
  void jumped() {
    _quickBeats = 2;
    schedule();
  }

  /// This device has just come to host a listen party: those listening
  /// keep in step by what it says, more often, from now on.
  void hostingNow() {
    _quickBeats = 2;
    reportNow();
  }

  /// The server welcomed this device: whatever it was told before may not
  /// have reached it, so all of it is told now.
  void welcomed() {
    _queueToSend = true;
    _told = null;
    reportNow();
  }

  /// The server refused a frame, which may have been what this device
  /// plays, queue and all: the next word brings all of it, rather than
  /// leave the others with a queue from before.
  void tellAllNext() {
    _queueToSend = true;
    _told = null;
  }

  /// The channel closed: nothing is told until it opens again.
  void stop() {
    _beat?.cancel();
    _settling?.cancel();
    _exactly?.cancel();
  }

  void reportNow() {
    _settling?.cancel();
    _report();
  }

  /// What this device itself plays now, with all of its queue.
  PlayerSnapshot ownSnapshot() {
    final local = _ref.read(localPlayerProvider);
    return PlayerSnapshot(
      queue: local.queue,
      queueVersion: _queueVersion,
      index: local.index,
      position: _ref.read(localPlayerProvider.notifier).position,
      duration: local.duration,
      playing: local.playing,
      repeat: local.repeat,
      shuffled: local.shuffled,
      volume: _ref.read(volumeProvider.notifier).local,
      radio: local.radio,
      error: switch (local.error) {
        final error? => short(error),
        null => null,
      },
    );
  }

  /// The same, as other devices are told of it: with as much of the queue
  /// as can be.
  PlayerSnapshot _snapshot() {
    final own = ownSnapshot();
    if (_windowDue || !_window.holds(own.index)) {
      final window = QueueWindow.around(own.queue, own.index);
      final moved = !_windowDue && !window.sameAs(_window);
      if (_windowDue || moved) {
        // Another part of it: places in the one before are places in this
        // one no longer.
        if (moved) _queueVersion++;
        _queueToSend = true;
        _window = window;
        _windowed = window.of(own.queue);
        _windowDue = false;
      }
    }
    return PlayerSnapshot(
      queue: _windowed,
      queueVersion: _queueVersion,
      index: own.current == null ? 0 : own.index - _window.start,
      position: own.position,
      duration: own.duration,
      playing: own.playing,
      repeat: own.repeat,
      shuffled: own.shuffled,
      volume: own.volume,
      radio: own.radio,
      error: own.error,
    );
  }

  /// [error], as short as another device is told it.
  static String short(String error) =>
      error.length > _longestError ? error.substring(0, _longestError) : error;

  void _report() {
    final channel = _channel;
    if (channel == null || _disposed || !_ref.read(devicesProvider).connected) {
      return;
    }
    countQueue();
    _settling?.cancel();
    final snapshot = _snapshot();
    final json = snapshot.toJson(withQueue: _queueToSend);
    final hosting = _ref.read(partyProvider).hosting;
    final said = (
      index: snapshot.index,
      playing: snapshot.playing,
      current: snapshot.current,
    );
    if (said != _lastSaid) _quickBeats = 2;
    _lastSaid = said;
    _beat?.cancel();
    if (snapshot.playing) {
      final beat = !hosting
          ? heartbeat
          : _quickBeats-- > 0
          ? hostBeatAfterChange
          : hostBeat;
      _beat = Timer(beat, _report);
    }
    if (snapshot.playing && _ref.read(serverTimeProvider).ahead != null) {
      // Playing, it says when it was where it was, by the server's clock:
      // those listening to its party keep in step by it, and a device
      // controlling it shows how far in it is.
      _queueToSend = false;
      _sending = _sending
          .then((_) => _sendWhenItWas(channel, json, snapshot.position))
          // One that failed holds up none after it.
          .catchError((Object error) {
            log(
              'Could not say what this device plays',
              name: 'modulo.devices',
              error: error,
            );
          });
      return;
    }
    final told = jsonEncode(json);
    // Nothing new, and not playing on.
    if (told == _told && !snapshot.playing) return;
    _told = told;
    _queueToSend = false;
    channel.send('{"type":"state","state":$told}');
  }

  /// Sends [json], what this device plays at [position] as the player last
  /// heard, saying when it was where it says: as exactly as the engine can
  /// tell, to the microsecond, or else roughly, and exactly soon after.
  Future<void> _sendWhenItWas(
    SyncChannel channel,
    Json json,
    Duration position,
  ) async {
    final clock = _ref.read(clockProvider);
    final engine = _ref.read(playbackEngineProvider);
    bool exactly(Heard? heard) =>
        heard != null &&
        !heard.position.isNegative &&
        (heard.position - position).abs() < const Duration(seconds: 2);
    Heard? heard;
    try {
      heard = await hear(engine, clock);
      final until = clock().add(exactlyWithin);
      while (!exactly(heard) &&
          _engineTells &&
          clock().isBefore(until) &&
          !_disposed &&
          identical(_channel, channel)) {
        await Future<void>.delayed(askAgainEvery);
        heard = await hear(engine, clock);
      }
    } on Object catch (error) {
      log(
        'Could not hear where the sound is',
        name: 'modulo.devices',
        error: error,
      );
    }
    final ahead = _ref.read(serverTimeProvider).ahead;
    if (_disposed || !identical(_channel, channel) || ahead == null) return;
    // As the engine says, unless that is of another moment than the
    // player's, as just as the next song begins.
    final exact = exactly(heard);
    if (exact) position = heard!.position;
    json.addAll(
      whenItWas(position, exact ? heard!.at : clock(), ahead, exact: exact),
    );
    if (heard != null) _engineTells = true;
    if (exact) {
      _exactly?.cancel();
      _roughly = 0;
    } else if (_engineTells && _exactly?.isActive != true && _roughly++ < 5) {
      _exactly = Timer(exactlyAfter, _report);
    }
    final told = jsonEncode(json);
    _told = told;
    channel.send('{"type":"state","state":$told}');
  }

  /// What says that music was at [position] at [at] by this device's
  /// clock, the server's being [ahead]: the whole millisecond it was at,
  /// and when it was there by the server's clock, to the microsecond where
  /// that is known [exact]ly.
  static Json whenItWas(
    Duration position,
    DateTime at,
    Duration ahead, {
    required bool exact,
  }) {
    final whole = Duration(
      milliseconds: position.isNegative ? 0 : position.inMilliseconds,
    );
    final then = at.subtract(position - whole).add(ahead);
    return {
      'position_ms': whole.inMilliseconds,
      'position_at': (then.microsecondsSinceEpoch / 1000).round(),
      if (exact) 'position_at_us': then.microsecondsSinceEpoch,
    };
  }

  void dispose() {
    _disposed = true;
    for (final timer in [_settling, _beat, _justAsked, _exactly]) {
      timer?.cancel();
    }
  }
}

final playingReporterProvider = Provider<PlayingReporter>((ref) {
  final reporter = PlayingReporter(ref);
  ref.onDispose(reporter.dispose);
  return reporter;
});
