import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// Whether the server answered the last time the app asked it for something
/// it could otherwise serve from what is saved. While this is `false` the
/// app is offline: it shows saved data and plays saved audio.
class Online extends Notifier<bool> {
  @override
  bool build() => true;

  void set({required bool online}) {
    if (state != online) state = online;
  }
}

final onlineProvider = NotifierProvider<Online, bool>(Online.new);

/// Finds the server again after losing it, and catches up when it does.
///
/// While offline it asks the server's health check after 2 seconds, then 5,
/// 10, 30, and every 60 seconds from then on, and at once whenever the app
/// comes back to the foreground or [checkNow] is called. However the app
/// comes back online, it then refreshes everything shown from the server
/// and sends whatever waited in the [Outbox].
class ConnectionMonitor {
  ConnectionMonitor(this._ref) {
    _ref.listen<bool>(onlineProvider, (was, online) {
      if (was == online) return;
      online ? _cameBack() : _startLooking();
    });
    _lifecycle = AppLifecycleListener(onResume: _resumed);
    if (_ref.read(onlineProvider)) {
      unawaited(_ref.read(outboxProvider.notifier).send());
    } else {
      _startLooking();
    }
  }

  /// The waits between looks, the last repeated for as long as it takes.
  static const waits = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  final Ref _ref;
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  int _looks = 0;

  void _resumed() {
    unawaited(checkNow());
    // Who this is may have changed while the app was away: made an
    // administrator, say, or disabled.
    unawaited(_ref.read(sessionProvider.notifier).refreshUser());
  }

  void _startLooking() {
    _looks = 0;
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(waits[_looks.clamp(0, waits.length - 1)], () {
      unawaited(checkNow());
    });
  }

  /// Asks the server now, if the app is offline.
  Future<void> checkNow() async {
    if (_ref.read(onlineProvider)) return;
    _timer?.cancel();
    try {
      await _ref.read(anonymousApiProvider).health();
    } on ServerException {
      _looks++;
      _schedule();
      return;
    }
    _ref.read(onlineProvider.notifier).set(online: true);
  }

  void _cameBack() {
    _timer?.cancel();
    // The session first: if the server no longer accepts this device, that
    // is what finds out, and signs it out.
    _ref
      ..invalidate(sessionProvider)
      ..invalidate(albumsProvider)
      ..invalidate(songsProvider)
      ..invalidate(songPagesProvider)
      ..invalidate(libraryArtistsProvider)
      ..invalidate(albumProvider)
      ..invalidate(favouritesProvider)
      ..invalidate(playlistsProvider)
      ..invalidate(playlistProvider);
    unawaited(_ref.read(outboxProvider.notifier).send());
  }

  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
  }
}

/// Created while signed in, by the app's shell.
final connectionMonitorProvider = Provider<ConnectionMonitor>((ref) {
  final monitor = ConnectionMonitor(ref);
  ref.onDispose(monitor.dispose);
  return monitor;
});
