import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_commands.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';

/// How loud Modulo plays, from 0 to 1, as the person set it on this device;
/// kept between runs. A phone has its own buttons for this, so its player
/// shows it only while it is not full, as when another device has turned
/// it down.
///
/// While the app controls another device, it is that device's volume, and
/// setting it sets that device's.
class Volume extends Notifier<double> {
  static const _key = 'volume';

  /// What muting left to come back to, by the device muted: this one's is
  /// under `null`.
  final _beforeMute = <String?, double>{};

  @override
  double build() {
    final (remote, level) = ref.watch(
      playbackProvider.select(
        (state) => (state.remote?.id, state.remote?.state?.volume),
      ),
    );
    if (remote != null) return level ?? 1;
    final saved = local;
    unawaited(ref.read(playbackEngineProvider).setVolume(saved));
    return saved;
  }

  /// This device's own volume, whichever device the app controls.
  double get local => ref.read(sharedPreferencesProvider).getDouble(_key) ?? 1;

  void set(double level) {
    final clamped = level.clamp(0.0, 1.0);
    final remote = ref.read(playbackProvider).remote;
    if (remote == null) return setHere(clamped);
    final asked = ref.read(deviceCommandsProvider).askIfInTouch(
      remote,
      'volume',
      {'level': clamped},
    );
    if (!asked) return;
    state = clamped;
    ref.read(playbackProvider.notifier).guessVolume(clamped);
  }

  /// Sets this device's own, whichever device the app controls.
  void setHere(double level) {
    final clamped = level.clamp(0.0, 1.0);
    unawaited(ref.read(playbackEngineProvider).setVolume(clamped));
    unawaited(ref.read(sharedPreferencesProvider).setDouble(_key, clamped));
    if (ref.read(playbackProvider).remote == null) state = clamped;
  }

  /// Silent, or back to where it was before.
  void toggleMute() {
    final device = ref.read(playbackProvider).remote?.id;
    if (state > 0) {
      _beforeMute[device] = state;
      set(0);
    } else {
      final before = _beforeMute[device] ?? 0;
      set(before > 0 ? before : 0.5);
    }
  }
}

final volumeProvider = NotifierProvider<Volume, double>(Volume.new);
