import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/logging/log.dart';

/// Whether music that the account's other devices send here can start while
/// the app is out of sight.
///
/// Android freezes an app soon after it leaves the screen, and does not let
/// one out of sight start its playback service: out of sight, it can play
/// only while its playback service holds it in the foreground, as it does
/// while it has music, paused or playing (Presence.kt). Nothing else keeps
/// it awake: that would take a notification of its own, always there. A
/// desktop app plays minimized as it does in sight. A phone's browser puts
/// a page out of sight to sleep, and nothing can keep it awake.
abstract interface class BackgroundPresence {
  /// Whether music sent here now, out of sight, can start.
  Future<bool> canPlayHidden();

  /// Whether the screen is on, now and as it changes, where the app lets
  /// go of the server while it is off and nothing plays here, so that a
  /// phone can sleep (see `atRestProvider`); `null` elsewhere.
  Stream<bool>? screenOn();
}

/// For Android: what Presence.kt says.
class AndroidPresence implements BackgroundPresence {
  AndroidPresence();

  static const _channel = MethodChannel('modulo/background');

  @override
  Future<bool> canPlayHidden() async =>
      await _call<bool>('canPlay', null) ?? false;

  @override
  Stream<bool> screenOn() async* {
    final changes = StreamController<bool>();
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'screen' && call.arguments is bool) {
        changes.add(call.arguments as bool);
      }
    });
    try {
      // On until it says otherwise, as the app starts on screen.
      yield await _call<bool>('screenOn', null) ?? true;
      yield* changes.stream;
    } finally {
      _channel.setMethodCallHandler(null);
      await changes.close();
    }
  }

  static Future<T?> _call<T>(String method, Object? argument) async {
    try {
      return await _channel.invokeMethod<T>(method, argument);
    } on MissingPluginException {
      // An engine without the activity's channels, such as a test's.
      return null;
    } on PlatformException catch (error) {
      log('Background presence: $error', name: 'modulo.devices');
      return null;
    }
  }
}

/// Where what the app can do out of sight never changes.
class FixedPresence implements BackgroundPresence {
  const FixedPresence({required this.playsHidden});

  final bool playsHidden;

  @override
  Future<bool> canPlayHidden() async => playsHidden;

  @override
  Stream<bool>? screenOn() => null;
}

final backgroundPresenceProvider = Provider<BackgroundPresence>(
  (ref) => switch (defaultTargetPlatform) {
    // On the web this is the browser's platform: a phone's sleeps.
    TargetPlatform.android ||
    TargetPlatform.iOS when kIsWeb => const FixedPresence(playsHidden: false),
    TargetPlatform.android => AndroidPresence(),
    TargetPlatform.iOS => const FixedPresence(playsHidden: false),
    _ => const FixedPresence(playsHidden: true),
  },
);
