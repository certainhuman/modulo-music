import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/logging/log.dart';

/// Whether music that the account's other devices send here can start while
/// the app is out of sight, and on Android, what keeps it able to.
///
/// Android freezes an app soon after it leaves the screen, and does not let
/// one out of sight start its playback service. While the app wants to be
/// reachable, it keeps a quiet foreground service of its own whenever it is
/// out of sight and its playback service has no music (ReadyService.kt). A
/// desktop app plays minimized as it does in sight. A phone's browser puts
/// a page out of sight to sleep, and nothing can keep it awake.
abstract interface class BackgroundPresence {
  /// Whether the app wants to stay where its other devices reach it: it is
  /// signed in to a server that keeps devices in touch.
  Future<void> reachable(bool on);

  /// Whether music sent here now, out of sight, can start.
  Future<bool> canPlayHidden();
}

/// For Android: what ReadyService.kt and MainActivity.kt do.
class AndroidPresence implements BackgroundPresence {
  const AndroidPresence();

  static const _channel = MethodChannel('modulo/background');

  @override
  Future<void> reachable(bool on) => _call('reachable', on);

  @override
  Future<bool> canPlayHidden() async =>
      await _call<bool>('canPlay', null) ?? false;

  /// Tells the Android side whether audio_service's playback service has
  /// music, and so keeps the app in the foreground itself. Said after it
  /// starts playing, and before it is told there is no music, so that one
  /// service or the other always holds the app out of sight.
  static Future<void> audio(bool loaded) => _call('audio', loaded);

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
  Future<void> reachable(bool on) async {}

  @override
  Future<bool> canPlayHidden() async => playsHidden;
}

final backgroundPresenceProvider = Provider<BackgroundPresence>(
  (ref) => switch (defaultTargetPlatform) {
    // On the web this is the browser's platform: a phone's sleeps.
    TargetPlatform.android ||
    TargetPlatform.iOS when kIsWeb => const FixedPresence(playsHidden: false),
    TargetPlatform.android => const AndroidPresence(),
    TargetPlatform.iOS => const FixedPresence(playsHidden: false),
    _ => const FixedPresence(playsHidden: true),
  },
);
