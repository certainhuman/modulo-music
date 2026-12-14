import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// A stretch of a song with nothing to hear in it.
typedef Silence = ({Duration start, Duration end});

/// A silence shorter than this, before a song's first note or after its
/// last, is how the song was cut, and is left alone.
const leastSilence = Duration(seconds: 3);

/// How much of a silence is left before what follows it, so that it comes
/// in as it was recorded and not on the heels of what went before.
const silenceLead = Duration(milliseconds: 300);

/// Nearer the end of a silence than this, there is nothing to gain by
/// going to it.
const _worthSkipping = Duration(seconds: 1);

/// A band no higher than this, of 255, is as good as at its floor: half a
/// decibel over it, in levels scaled to the song.
const _quiet = 3;

/// The same in the richer kind, in its steps over [Levels.floors].
const _quietSteps = 2;

/// The silences a song starts and ends with, from its [levels]: a stretch
/// at least [least] long, from its first moment or to its last, through
/// which no band rises off its floor.
///
/// Only those: a silence in the middle of a song is left as it is. It may
/// be meant, and a passage too quiet for the levels to tell from silence
/// is no loss at either end and a hole in the music anywhere else.
///
/// A band's floor is 40 dB under how loud that band gets in the song, so
/// this is silence as the song has it: digital nothing, the hiss before a
/// record's first note, the tail of a fade. Levels of the richer kind are
/// not scaled to the song, so each band's floor is worked out here
/// ([Levels.floors]), the same way.
List<Silence> silencesIn(Levels levels, {Duration least = leastSilence}) {
  final needed = (least.inMilliseconds / levels.frameMs).ceil();
  Duration at(int frame) => Duration(milliseconds: frame * levels.frameMs);
  final floors = levels.rich ? levels.floors : null;
  bool quiet(int frame) {
    for (var band = 0; band < levels.bands; band++) {
      final most = floors == null ? _quiet : floors[band] + _quietSteps;
      if (levels.at(frame, band) > most) return false;
    }
    return true;
  }

  // How far the silence it starts with runs, and where the one it ends
  // with begins.
  var first = 0;
  while (first < levels.frames && quiet(first)) {
    first++;
  }
  var last = levels.frames;
  while (last > first && quiet(last - 1)) {
    last--;
  }
  return [
    if (first >= needed) (start: Duration.zero, end: at(first)),
    if (levels.frames - last >= needed)
      (start: at(last), end: at(levels.frames)),
  ];
}

/// Where playback that is at [position] goes on from instead, with
/// [silences] skipped: a little short of the end of the one it is in, so
/// that what follows comes in whole. Where the song ends in that silence,
/// that is a little short of the song's end, which it then comes to.
///
/// `null` where it is in none, or too near the end of one to gain by it.
Duration? pastSilence(List<Silence> silences, Duration position) {
  for (final silence in silences) {
    if (position < silence.start) return null;
    if (position >= silence.end) continue;
    final to = silence.end - silenceLead;
    return to - position < _worthSkipping ? null : to;
  }
  return null;
}

/// Whether a long silence at the start or the end of a song is skipped as
/// it plays on this device.
/// Off unless turned on, remembered between runs.
class SkipSilencesSetting extends Notifier<bool> {
  static const _key = 'skip_silences';

  @override
  bool build() => ref.watch(sharedPreferencesProvider).getBool(_key) ?? false;

  Future<void> set(bool on) async {
    state = on;
    await ref.read(sharedPreferencesProvider).setBool(_key, on);
  }
}

final skipSilencesProvider = NotifierProvider<SkipSilencesSetting, bool>(
  SkipSilencesSetting.new,
);

/// The silences of the songs that play, for the player to skip: fetched
/// with each song's levels as it comes up, and kept for the few songs
/// around what plays.
class SongSilences {
  SongSilences(this._library);

  final LevelsLibrary _library;

  /// By song, the latest asked for last.
  final _known = <LevelsKey, List<Silence>>{};
  final _asking = <LevelsKey>{};
  final _again = <LevelsKey, Timer>{};
  var _wanted = const <LevelsKey>[];
  bool _closed = false;

  /// How many songs' silences are kept: what plays, what is next, and a
  /// few gone back to.
  static const _kept = 8;

  /// How often the server is asked again while it works levels out, and
  /// how long it is left after it could not be reached.
  static const _retry = Duration(seconds: 3);
  static const _retryUnreachable = Duration(seconds: 20);

  /// The silences of [key], once they are known.
  List<Silence>? of(LevelsKey key) => _known[key];

  /// Has the silences of [keys] fetched, those not known yet: what plays
  /// and what plays next. Nothing else is waited for any longer.
  void want(List<LevelsKey> keys) {
    _wanted = keys;
    for (final key in [..._again.keys]) {
      if (!keys.contains(key)) _again.remove(key)?.cancel();
    }
    for (final key in keys) {
      // Asked again when its time comes, and not before.
      if (!_again.containsKey(key)) unawaited(_ask(key));
    }
  }

  Future<void> _ask(LevelsKey key) async {
    if (_closed || _known.containsKey(key) || !_asking.add(key)) return;
    try {
      final levels = await _library.load(key);
      if (_closed) return;
      _known[key] = levels == null ? const [] : silencesIn(levels);
      while (_known.length > _kept) {
        _known.remove(_known.keys.first);
      }
    } on LevelsPendingException {
      // The server is working them out: asked again while it still plays.
      _askAgain(key, _retry);
    } on ServerUnreachableException {
      _askAgain(key, _retryUnreachable);
    } on ServerException catch (error) {
      log(
        'Could not get the levels of a track, to skip its silences',
        name: 'modulo.playback',
        error: error,
      );
      // Not asked for again: nothing of it is skipped.
      _known[key] = const [];
    } on FormatException catch (error) {
      log(
        'The server sent levels that cannot be read',
        name: 'modulo.playback',
        error: error,
      );
      _known[key] = const [];
    } finally {
      _asking.remove(key);
    }
  }

  void _askAgain(LevelsKey key, Duration after) {
    if (_closed || !_wanted.contains(key)) return;
    _again[key] = Timer(after, () {
      _again.remove(key);
      unawaited(_ask(key));
    });
  }

  void close() {
    _closed = true;
    for (final timer in _again.values) {
      timer.cancel();
    }
    _again.clear();
  }
}
