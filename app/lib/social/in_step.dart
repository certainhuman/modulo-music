import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:modulo/playback/playback_engine.dart';

/// Where this device's sound was in its track, and when, by its clock.
typedef Heard = ({Duration position, DateTime at});

/// Asks [engine] where its sound is, timing the asking by [clock]: the
/// answer is taken to be of halfway between. One slow to come says less
/// exactly when it was true, so it is asked again, a few times at most.
Future<Heard?> hear(PlaybackEngine engine, DateTime Function() clock) async {
  for (var tries = 0; tries < 3; tries++) {
    final before = clock();
    final position = await engine.sounding();
    final after = clock();
    if (position == null) return null;
    final took = after.difference(before);
    if (took <= _slowestAnswer) {
      return (position: position, at: before.add(took ~/ 2));
    }
  }
  return null;
}

const _slowestAnswer = Duration(milliseconds: 2);

/// Keeps this device's sound in step with another device's: the same
/// moment of the same song, as near as the two can tell.
///
/// Where the other is comes from what it said, read by the server's clock
/// (see `ServerClock`); where this device is, from its engine (see
/// [hear]). A little out, it plays a little faster or slower until it is in
/// step, which is not heard as a jump; further out, it seeks, aiming where
/// the other will be once the seek is done, as it has found seeks take.
///
/// What it is told of the other may be [step]'s `exact` word, to the
/// millisecond, or only rough, as from an app from before: then it only
/// seeks when far out, as it would otherwise chase what is not so.
class InStep {
  InStep({
    required this._engine,
    required this._clock,
    required this._seek,
    required this._play,
  });

  /// Further out than this, it seeks.
  static const seekBeyond = Duration(milliseconds: 80);

  /// The same, when only roughly told where the other is.
  static const roughlyBeyond = Duration(milliseconds: 250);

  /// Just after the music moved, or the other's word on where it is did,
  /// it seeks once more if it is out by more than this: making up for a
  /// few tens of milliseconds a hundredth faster takes seconds, and a seek
  /// then is hardly heard.
  static const reaimBeyond = Duration(milliseconds: 15);

  /// Out by less than this, it is in step: closer than the engine and the
  /// clocks can tell.
  static const closeEnough = Duration(microseconds: 300);

  /// How long being out is made up over: the further out, the faster or
  /// slower it plays, up to [furthest].
  static const makeUpOver = Duration(milliseconds: 750);

  /// Two devices' audio clocks never run quite alike: what this one's
  /// runs slow or fast by is learned over this long, once within
  /// [trimWithin], and played faster or slower by all along, at most
  /// [mostTrimmed].
  static const trimOver = Duration(seconds: 60);
  static const mostTrimmed = 0.001;
  static const trimWithin = Duration(milliseconds: 1);

  /// The most faster or slower it plays: a hundredth, a sixth of a
  /// semitone, for a few seconds at most.
  static const furthest = 0.01;

  /// After a seek or a start, how long until the engine says where its
  /// sound is: it settles within some tens of milliseconds.
  static const settles = Duration(milliseconds: 150);

  /// How much the engine's audio output holds, as it says where its sound
  /// is: after a change of rate, what it held was played at the rate
  /// before, but is reckoned at the new one, until it has played. libmpv
  /// holds some 0.3 to 0.5 s. A web browser's engine reckons what it holds
  /// at the rates it was played at (see `BrowserHearing`).
  static const held = kIsWeb ? Duration.zero : Duration(milliseconds: 400);

  /// How many times it is heard before it seeks, the middle one counting:
  /// one heard at a bad moment does not move the music.
  static const heardTimes = 3;

  /// The least change of rate worth making.
  static const leastChange = 0.00002;

  /// It seeks no more than this often: should seeking not bring it in
  /// step, as where the engine can't seek exactly, it makes up for being
  /// out by playing faster or slower meanwhile.
  static const seeksAtMost = 3;
  static const seeksWithin = Duration(seconds: 10);

  /// How long a seek, and a start from paused, take to be heard, as found
  /// on this device: what they aim ahead by. Kept for as long as the app
  /// runs.
  static Duration seekTakes = const Duration(milliseconds: 20);
  static Duration startTakes = const Duration(milliseconds: 20);

  final PlaybackEngine _engine;
  final DateTime Function() _clock;
  final Future<void> Function(Duration to) _seek;
  final Future<void> Function() _play;

  double _rate = 1;

  /// The rate it plays at now.
  double get rate => _rate;

  /// The rate it plays at to keep up with the other's clock, as learned,
  /// and when it was last heard by.
  double _trim = 1;
  DateTime? _trimmedAt;

  /// Until when what the engine says is not trusted.
  DateTime? _quietUntil;

  /// The changes of rate made lately, by how much and when: see [held].
  final _changes = <({double by, DateTime at})>[];

  /// How far behind where the sound is the engine says it is, after the
  /// changes of rate made lately, at [at].
  Duration _misreckoned(DateTime at) {
    _changes.removeWhere((change) => at.difference(change.at) > held);
    var micros = 0.0;
    for (final change in _changes) {
      final left = held - at.difference(change.at);
      if (!left.isNegative) micros += change.by * left.inMicroseconds;
    }
    return Duration(microseconds: micros.round());
  }

  /// How far out it was heard to be since the music last moved.
  final _offs = <Duration>[];

  /// What the music last moved by: a seek or a start, which the next time
  /// it is heard says how long that took.
  _Aim? _aimed;

  /// Whether it may seek again on being out by more than [reaimBeyond], the
  /// next time it is heard: see [wordMoved].
  bool _mayReaim = false;

  /// How far out it was last heard to be, for tests and the log.
  Duration? lastOff;

  /// When it last sought, the latest last.
  final _sought = <DateTime>[];

  bool get _maySeek {
    final now = _clock();
    _sought.removeWhere((at) => now.difference(at) > seeksWithin);
    return _sought.length < seeksAtMost;
  }

  /// Hears where this device is against [other], where the other device
  /// is at a moment by this device's clock, and makes up for it. Returns
  /// how far ahead it was, or `null` if it couldn't tell.
  Future<Duration?> step(
    Duration Function(DateTime at) other, {
    bool exact = true,
  }) async {
    final quiet = _quietUntil;
    if (quiet != null && _clock().isBefore(quiet)) return null;
    final heard = await hear(_engine, _clock);
    // Before the song's start, the end of the one before still sounds.
    if (heard == null || heard.position.isNegative) return null;
    final off = heard.position + _misreckoned(heard.at) - other(heard.at);
    lastOff = off;
    _learn(off);
    _offs.add(off);
    if (_offs.length > heardTimes) _offs.removeAt(0);
    final middle = ([..._offs]..sort())[_offs.length ~/ 2];
    final reaim = exact && _mayReaim;
    if (exact) _mayReaim = false;
    if (middle.abs() > (exact ? seekBeyond : roughlyBeyond) && _maySeek) {
      _trimmedAt = null;
      await _seekTo(other);
    } else if (reaim && off.abs() > reaimBeyond && _maySeek) {
      // Just moved, it lands where it is told at once.
      _trimmedAt = null;
      await _seekTo(other, again: true);
    } else if (!exact) {
      _trimmedAt = null;
      await _setRate(1);
    } else {
      // Slower ahead, faster behind: by how far out as last heard, which
      // is exact enough to need no other, and by what its clock is found
      // to run slow or fast by.
      final seconds = off.inMicroseconds / 1e6;
      // Only once in step: making up for a seek's landing is no word on
      // the clocks.
      if (_trimmedAt case final last? when off.abs() < trimWithin) {
        final since = heard.at.difference(last).inMicroseconds / 1e6;
        _trim = (_trim - seconds * since.clamp(0, 2) / _seconds(trimOver))
            .clamp(1 - mostTrimmed, 1 + mostTrimmed);
      }
      _trimmedAt = heard.at;
      final by = (seconds / _seconds(makeUpOver)).clamp(-furthest, furthest);
      await _setRate(
        off.abs() < closeEnough && (_trim - 1).abs() < leastChange
            ? 1
            : (_trim - by).clamp(1 - furthest, 1 + furthest),
      );
    }
    return off;
  }

  /// Starts playing from paused where the other will be as the sound
  /// begins.
  Future<void> start(Duration Function(DateTime at) other) async {
    await _setRate(1);
    final now = _clock();
    final to = _nonNegative(other(now.add(startTakes)));
    _aimed = _Aim.start;
    _moved();
    await _seek(to);
    await _play();
  }

  /// Seeks to where the other will be once the seek is heard; [again] as
  /// it lands just after another move, which is the last of them.
  Future<void> _seekTo(
    Duration Function(DateTime at) other, {
    bool again = false,
  }) async {
    await _setRate(1);
    final now = _clock();
    final to = _nonNegative(other(now.add(seekTakes)));
    _sought.add(now);
    _aimed = _Aim.seek;
    _moved();
    if (again) _mayReaim = false;
    await _seek(to);
  }

  /// Something else moved the music, as a jump to another track: what it
  /// was heard to be is forgotten, and it is heard afresh once settled.
  void changed() {
    _aimed = null;
    _moved();
  }

  /// The other's word on where it is moved, as from rough to exact: it may
  /// land where it now is with a seek, as after a move of its own.
  void wordMoved() => _mayReaim = true;

  void _moved() {
    _offs.clear();
    _quietUntil = _clock().add(settles);
    _mayReaim = true;
  }

  /// Learns how long the seek or start just made took, by how far out it
  /// is heard to be after it: aimed too far ahead, it was quicker.
  void _learn(Duration off) {
    final aimed = _aimed;
    _aimed = null;
    if (aimed == null || off.abs() > const Duration(seconds: 1)) return;
    Duration learned(Duration took) {
      final guess = took - off;
      final next = took + (guess - took) * 0.6;
      return next.isNegative
          ? Duration.zero
          : next > const Duration(seconds: 2)
          ? const Duration(seconds: 2)
          : next;
    }

    switch (aimed) {
      case _Aim.seek:
        seekTakes = learned(seekTakes);
      case _Aim.start:
        startTakes = learned(startTakes);
    }
  }

  Future<void> _setRate(double rate) async {
    // A change too small to matter is not worth making.
    if ((rate - _rate).abs() < leastChange && (rate != 1 || _rate == 1)) {
      return;
    }
    _changes.add((by: rate - _rate, at: _clock()));
    _rate = rate;
    await _engine.setRate(rate);
  }

  /// Plays at its own pace again, as when it no longer keeps in step.
  Future<void> stop() async {
    _offs.clear();
    _aimed = null;
    _mayReaim = false;
    _quietUntil = null;
    _trimmedAt = null;
    if (_rate != 1) await _setRate(1);
  }

  static Duration _nonNegative(Duration at) =>
      at.isNegative ? Duration.zero : at;

  static double _seconds(Duration span) => span.inMicroseconds / 1e6;
}

enum _Aim { seek, start }
