import 'dart:async';
import 'dart:io';

import 'package:modulo/devices/sync_channel.dart';

/// Opens the channel with dart:io, which can send the sign-in header.
Future<SyncChannel> connectSyncChannel(
  Uri url,
  Map<String, String> headers,
) async {
  try {
    final socket = await WebSocket.connect(
      url.toString(),
      headers: headers,
    ).timeout(const Duration(seconds: 15));
    // Notices a server that has gone without closing, as when a phone
    // changes networks.
    socket.pingInterval = const Duration(seconds: 30);
    return _IoChannel(socket);
  } on WebSocketException catch (error) {
    final status = RegExp(r'status code: (\d+)').firstMatch(error.message);
    throw SyncRefused(
      error.message,
      status: status == null ? null : int.tryParse(status.group(1)!),
    );
  } on TimeoutException {
    throw const SyncRefused('The server did not answer.');
  } on SocketException catch (error) {
    throw SyncRefused(error.message);
  } on HttpException catch (error) {
    throw SyncRefused(error.message);
  }
}

class _IoChannel implements SyncChannel {
  _IoChannel(this._socket);

  final WebSocket _socket;

  @override
  late final Stream<String> messages = _socket
      .where((message) => message is String)
      .cast<String>()
      .handleError((Object _) {});

  @override
  void send(String frame) {
    if (_socket.readyState == WebSocket.open) _socket.add(frame);
  }

  @override
  int? get closeCode => _socket.closeCode;

  @override
  Future<void> close() => _socket.close();
}
