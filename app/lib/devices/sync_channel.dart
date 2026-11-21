import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/sync_channel_io.dart'
    if (dart.library.js_interop) 'package:modulo/devices/sync_channel_web.dart';

/// A WebSocket to the server, as the devices channel uses it: text frames
/// in and out, and an end.
abstract interface class SyncChannel {
  /// The frames the server sends, ending when the connection does.
  Stream<String> get messages;

  /// Sends a frame. Does nothing once the connection has ended.
  void send(String frame);

  /// The code the server closed the connection with, once it has.
  int? get closeCode;

  Future<void> close();
}

/// The connection refused before it became a WebSocket: [status] is the
/// HTTP status, when known. A 404 means a server too old for the channel.
class SyncRefused implements Exception {
  const SyncRefused(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => message;
}

/// Opens a channel to [url], sending [headers] where the platform allows.
typedef SyncConnector = Future<SyncChannel> Function(
  Uri url,
  Map<String, String> headers,
);

/// How the app opens its devices channel. Replaced in tests.
final syncConnectorProvider = Provider<SyncConnector>(
  (ref) => connectSyncChannel,
);

/// The devices channel's address on the server at [baseUrl].
Uri syncUrl(Uri baseUrl) {
  final path = baseUrl.path.endsWith('/')
      ? baseUrl.path.substring(0, baseUrl.path.length - 1)
      : baseUrl.path;
  return baseUrl.replace(
    scheme: baseUrl.scheme == 'https' ? 'wss' : 'ws',
    path: '$path/api/v1/devices/connect',
  );
}
