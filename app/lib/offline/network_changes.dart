import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/network_changes_io.dart'
    if (dart.library.js_interop) 'package:modulo/offline/network_changes_web.dart'
    as platform;

/// Says, while listened to, each time the device's network may have
/// changed: joined Wi-Fi, left it for mobile data, plugged in a cable. A
/// server that could not be reached may well be reachable from the new
/// one, so it is worth asking again at once.
///
/// In a web browser that is when the browser says it is online again.
/// Elsewhere the device's network addresses are looked at every few
/// seconds, which costs next to nothing and needs nothing of the system
/// beyond what Dart has.
final networkChangesProvider = Provider<Stream<void> Function()>(
  (ref) => platform.networkChanges,
);
