import 'dart:async';
import 'dart:js_interop';

import 'package:modulo/devices/sync_channel.dart';
import 'package:web/web.dart' as web;

/// Opens the channel with the browser's WebSocket. A browser cannot send
/// headers with it, but sends the sign-in cookie by itself.
Future<SyncChannel> connectSyncChannel(Uri url, Map<String, String> headers) {
  final socket = web.WebSocket(url.toString());
  final channel = _WebChannel(socket);
  final opened = Completer<SyncChannel>();
  socket.onopen = ((web.Event _) {
    if (!opened.isCompleted) opened.complete(channel);
  }).toJS;
  socket.onerror = ((web.Event _) {
    if (!opened.isCompleted) {
      opened.completeError(const SyncRefused('Could not connect.'));
    }
  }).toJS;
  socket.onmessage = ((web.MessageEvent event) {
    final data = event.data;
    if (data.isA<JSString>()) channel._messages.add((data as JSString).toDart);
  }).toJS;
  socket.onclose = ((web.CloseEvent event) {
    channel._closeCode = event.code;
    if (!opened.isCompleted) {
      opened.completeError(const SyncRefused('Could not connect.'));
    }
    unawaited(channel._messages.close());
  }).toJS;
  return opened.future.timeout(
    const Duration(seconds: 15),
    onTimeout: () {
      socket.close();
      throw const SyncRefused('The server did not answer.');
    },
  );
}

class _WebChannel implements SyncChannel {
  _WebChannel(this._socket);

  final web.WebSocket _socket;
  final _messages = StreamController<String>();
  int? _closeCode;

  @override
  Stream<String> get messages => _messages.stream;

  @override
  void send(String frame) {
    if (_socket.readyState == web.WebSocket.OPEN) _socket.send(frame.toJS);
  }

  @override
  int? get closeCode => _closeCode;

  @override
  Future<void> close() async => _socket.close();
}
