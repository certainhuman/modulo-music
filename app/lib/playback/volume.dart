import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';

/// How loud Modulo plays, from 0 to 1, as the person set it on this device;
/// kept between runs. Phones have their own buttons for this, so only the
/// desktop player bar shows it.
class Volume extends Notifier<double> {
  static const _key = 'volume';

  /// What muting left, to come back to.
  double _beforeMute = 1;

  @override
  double build() {
    final saved = ref.read(sharedPreferencesProvider).getDouble(_key) ?? 1;
    unawaited(ref.read(playbackEngineProvider).setVolume(saved));
    return saved;
  }

  void set(double level) {
    state = level.clamp(0.0, 1.0);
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
