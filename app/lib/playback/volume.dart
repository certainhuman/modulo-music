import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/remote_link.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';

/// How loud Modulo plays, from 0 to 1, as the person set it on this device;
/// kept between runs. Phones have their own buttons for this, so only the
/// desktop player bar shows it.
///
/// While the app controls another device, it is that device's volume, and
/// setting it sets that device's.
class Volume extends Notifier<double> {
  static const _key = 'volume';

  /// What muting left, to come back to.
  double _beforeMute = 1;

  @override
  double build() {
    final remote = ref.watch(playbackProvider.select((state) => state.remote));
    if (remote != null) return remote.state?.volume ?? 1;
    final saved = local;
    unawaited(ref.read(playbackEngineProvider).setVolume(saved));
    return saved;
  }

  /// This device's own volume, whichever device the app controls.
  double get local => ref.read(sharedPreferencesProvider).getDouble(_key) ?? 1;

  void set(double level) {
    state = level.clamp(0.0, 1.0);
    final remote = ref.read(playbackProvider).remote;
    if (remote != null) {
      ref.read(remoteLinkProvider).command(remote, 'volume', {'level': state});
      return;
    }
    unawaited(ref.read(playbackEngineProvider).setVolume(state));
    unawaited(ref.read(sharedPreferencesProvider).setDouble(_key, state));
  }

  /// Silent, or back to where it was before.
  void toggleMute() {
    if (state > 0) {
      _beforeMute = state;
      set(0);
    } else {
      set(_beforeMute > 0 ? _beforeMute : 0.5);
    }
  }
}

final volumeProvider = NotifierProvider<Volume, double>(Volume.new);
