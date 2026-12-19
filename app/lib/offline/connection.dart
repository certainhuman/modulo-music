import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/network_changes.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/app_shown.dart';

/// Whether the server answered the last time the app asked it for something
/// it could otherwise serve from what is saved. While this is `false` the
/// app is offline: it shows saved data and plays saved audio.
class Online extends Notifier<bool> {
  @override
  bool build() => true;

  void set({required bool online}) {
    if (state != online) state = online;
  }

  /// How long the server's health check is given when it is asked only to
  /// learn whether the server is there.
  static const quickCheck = Duration(seconds: 4);

  /// The health check under way, after a request took too long.
  Future<void>? _checking;

  /// Takes in that a request could not reach the server, as [error] says.
  ///
  /// A server plainly not there (the connection refused, a proxy's page in
  /// its place) means being offline at once. One that only took too long
  /// may just have been slow to answer that request, as some take a while,
  /// so its health check is asked first, and the app goes offline only if
  /// that is not answered within [quickCheck] either. Completes once it is
  /// decided.
  Future<void> unreachable(ServerUnreachableException error) {
    if (!state) return Future.value();
    if (!error.timedOut) {
      set(online: false);
      return Future.value();
    }
    return _checking ??= _check().whenComplete(() => _checking = null);
  }

  Future<void> _check() async {
    final api = ref.read(anonymousApiProvider);
    try {
      await api.health(timeout: quickCheck);
    } on ServerException {
      if (ref.mounted) set(online: false);
    }
  }
}

final onlineProvider = NotifierProvider<Online, bool>(Online.new);

/// Finds the server again after losing it, and catches up when it does.
///
/// While offline it asks the server's health check after 2 seconds, then 5,
/// 10, 30, and every 60 seconds from then on, and at once whenever the app
/// comes back to the foreground, [checkNow] is called or, while the app is
/// in sight, the device's network changes: what tells of that reads the
/// network's addresses every few seconds, not worth doing out of sight.
/// However the app comes back online, it then refreshes everything shown
/// from the server and sends whatever waited in the [Outbox].
class ConnectionMonitor {
  ConnectionMonitor(this._ref) {
    _ref
      ..listen<bool>(onlineProvider, (was, online) {
        if (was == online) return;
        online ? _cameBack() : _startLooking();
      })
      ..listen<bool>(appShownProvider, (_, _) => _followNetwork());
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
  bool _disposed = false;

  /// What says the device's network changed, listened to while offline
  /// and in sight.
  StreamSubscription<void>? _network;

  /// The look under way, whoever asked for it.
  Future<bool>? _looking;

  void _resumed() {
    unawaited(checkNow());
    // Who this is may have changed while the app was away: made an
    // administrator, say, or disabled.
    unawaited(_ref.read(sessionProvider.notifier).refreshUser());
  }

  void _startLooking() {
    _looks = 0;
    _schedule();
    _followNetwork();
  }

  void _followNetwork() {
    if (_disposed ||
        _ref.read(onlineProvider) ||
        !_ref.read(appShownProvider)) {
      unawaited(_network?.cancel());
      _network = null;
      return;
    }
    _network ??= _ref.read(networkChangesProvider)().listen((_) {
      // A network the device has just joined may well reach the server:
      // look now, and from then on as often as when first offline.
      _looks = 0;
      unawaited(checkNow());
    });
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(waits[_looks.clamp(0, waits.length - 1)], () {
      unawaited(checkNow());
    });
  }

  /// Asks the server now, if the app is offline, and says whether it
  /// answered.
  ///
  /// A [manual] look, as "Try again" makes, leaves the next one the app
  /// makes by itself where it was, rather than putting it off.
  Future<bool> checkNow({bool manual = false}) async {
    if (_disposed) return false;
    if (_ref.read(onlineProvider)) return true;
    if (!manual) _timer?.cancel();
    final found = await (_looking ??= _look().whenComplete(
      () => _looking = null,
    ));
    if (!found && !manual && !_disposed) {
      _looks++;
      _schedule();
    }
    return found;
  }

  Future<bool> _look() async {
    try {
      await _ref.read(anonymousApiProvider).health(timeout: Online.quickCheck);
    } on ServerException {
      return false;
    }
    if (_disposed) return false;
    _ref.read(onlineProvider.notifier).set(online: true);
    return true;
  }

  void _cameBack() {
    _timer?.cancel();
    _followNetwork();
    // The session first: if the server no longer accepts this device, that
    // is what finds out, and signs it out.
    _ref
      ..invalidate(sessionProvider)
      // Everything shown from the library is built on the repository, so
      // this has all of it asked for again as it is next shown: albums,
      // songs, artists, pages, favorites, playlists, collections, pins,
      // recommendations, lyrics, and what the server can do, which reads
      // as nothing while it cannot be asked.
      ..invalidate(libraryRepositoryProvider);
    unawaited(_ref.read(outboxProvider.notifier).send());
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    unawaited(_network?.cancel());
    _lifecycle.dispose();
  }
}

/// Created while signed in, by the app's shell.
final connectionMonitorProvider = Provider<ConnectionMonitor>((ref) {
  final monitor = ConnectionMonitor(ref);
  ref.onDispose(monitor.dispose);
  return monitor;
});
