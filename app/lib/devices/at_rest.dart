import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/playback/local_player.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/system/background_presence.dart';

/// Whether this device is at rest: a phone with its screen off, nothing
/// played on it for [AtRest.quietFor], and in no listen party.
///
/// At rest, the app lets go of the devices channel. The server pings every
/// connection every 25 seconds, which would wake the phone from its sleep
/// each time, and a paused phone in a pocket has nothing to say. Other
/// devices see it as out of touch, with what it last played, which they
/// can still bring to themselves. It is back as soon as the screen comes
/// on or music plays here, from its notification, say.
///
/// Only where the system says when the screen goes off (see
/// [BackgroundPresence.screenOn]): on Android. Elsewhere a device is never
/// at rest.
final atRestProvider = NotifierProvider<AtRest, bool>(AtRest.new);

class AtRest extends Notifier<bool> {
  /// How long nothing plays here before the device can rest: the moment
  /// between one song and the next, when the engine says it is not
  /// playing, is not rest. Android keeps the phone awake for longer than
  /// this after music stops (SleepWhilePaused.kt), so it is counted.
  static const quietFor = Duration(seconds: 2);

  /// Running while nothing plays here, until it has been [quietFor].
  Timer? _quieting;

  /// Nothing has played here for [quietFor], or more.
  bool _quiet = false;

  @override
  bool build() {
    // As it is worked out again, too: the wait starts again if still quiet.
    ref.onDispose(() {
      _quieting?.cancel();
      _quieting = null;
    });
    final screenOn = ref.watch(_screenOnProvider);
    // Not told, as where the system never says.
    if (!screenOn.hasValue) return false;
    final playing = ref.watch(
      localPlayerProvider.select((local) => local.playing),
    );
    final inParty = ref.watch(
      partyProvider.select((party) => party.party != null),
    );
    if (playing || inParty) {
      _quieting?.cancel();
      _quieting = null;
      _quiet = false;
      return false;
    }
    if (!_quiet) {
      _quieting ??= Timer(quietFor, () {
        _quieting = null;
        _quiet = true;
        ref.invalidateSelf();
      });
      return false;
    }
    return !screenOn.requireValue;
  }
}

final _screenOnProvider = StreamProvider<bool>(
  (ref) =>
      ref.watch(backgroundPresenceProvider).screenOn() ?? const Stream.empty(),
);
