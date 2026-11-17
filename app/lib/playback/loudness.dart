import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// How loud tracks are evened out to, in LUFS.
enum LevelingTarget {
  /// About what streaming services aim for.
  louder(-14),

  /// The ReplayGain 2.0 reference, which leaves headroom for loud peaks.
  standard(-18),

  /// The EBU R 128 broadcast level.
  quieter(-23);

  const LevelingTarget(this.lufs);

  final double lufs;
}

/// Whether, and to what loudness, playback evens out tracks.
class Leveling {
  const Leveling({this.enabled = true, this.target = LevelingTarget.standard});

  final bool enabled;
  final LevelingTarget target;

  /// Never louder than this, however quiet a track is: more would bring
  /// up hiss and room noise, and outrun most players' headroom.
  static const maxBoostDb = 12.0;

  /// Never quieter than this.
  static const maxCutDb = -12.0;

  /// The loudest a true peak may become, in dBTP. A little below full scale
  /// so that decoding and resampling cannot clip.
  static const peakCeilingDbtp = -1.0;

  /// The loudness assumed for a track that has not been measured yet: about
  /// that of a typical modern master, so that it does not stand out much
  /// from measured tracks around it.
  static const assumedLufs = -12.0;

  /// The gain, in dB, to play [rendition] with. Zero when leveling is off.
  ///
  /// A rendition the server has not measured is treated as being
  /// [assumedLufs], with no peak limit.
  double gainFor(Rendition? rendition) {
    if (!enabled) return 0;
    final measured = rendition?.loudnessLufs;
    var gain = target.lufs - (measured ?? assumedLufs);
    final peak = rendition?.truePeakDbtp;
    if (measured != null && peak != null) {
      gain = math.min(gain, peakCeilingDbtp - peak);
    }
    return gain.clamp(maxCutDb, maxBoostDb);
  }

  Leveling copyWith({bool? enabled, LevelingTarget? target}) =>
      Leveling(enabled: enabled ?? this.enabled, target: target ?? this.target);
}

/// The leveling the person chose, remembered between runs.
class LevelingSetting extends Notifier<Leveling> {
  static const _enabledKey = 'leveling_enabled';
  static const _targetKey = 'leveling_target';

  @override
  Leveling build() {
    final preferences = ref.watch(sharedPreferencesProvider);
    final target = preferences.getString(_targetKey);
    return Leveling(
      enabled: preferences.getBool(_enabledKey) ?? true,
      target: LevelingTarget.values.firstWhere(
        (value) => value.name == target,
        orElse: () => LevelingTarget.standard,
      ),
    );
  }

  Future<void> setEnabled(bool enabled) async {
    state = state.copyWith(enabled: enabled);
    await ref.read(sharedPreferencesProvider).setBool(_enabledKey, enabled);
  }

  Future<void> setTarget(LevelingTarget target) async {
    state = state.copyWith(target: target);
    await ref
        .read(sharedPreferencesProvider)
        .setString(_targetKey, target.name);
  }
}

final levelingProvider = NotifierProvider<LevelingSetting, Leveling>(
  LevelingSetting.new,
);
