import 'package:modulo/playback/stream_proxy.dart';
import 'package:modulo/playback/stream_quality.dart';
import 'package:modulo/server/server_api.dart';

/// On a computer or phone, libmpv fetches what the server sends through a
/// [StreamProxy], which keeps its connections to the server open, and asks
/// for each song at the most kbps [quality] says as it starts. That the
/// server could not be reached for a song goes to [onUnreachable].
class StreamAddresses {
  StreamAddresses(
    this.quality, {
    void Function(ServerUnreachableException error)? onUnreachable,
  }) : _proxy = StreamProxy(
         ceiling: () => quality.ceiling,
         onThroughput: quality.measured,
         onUnreachable: onUnreachable,
       );

  final QualityPolicy quality;
  final StreamProxy _proxy;

  /// What libmpv is to open for [url], and the headers it is to send
  /// itself: none for the server's addresses, whose headers the proxy adds.
  ///
  /// A [stored] file is one the server sends from a file of its own, so
  /// any part of it can be fetched ahead.
  Future<(String, Map<String, String>?)> of(
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) async {
    if (url.scheme != 'http' && url.scheme != 'https') {
      return (url.toString(), headers);
    }
    final local = await _proxy.address(url, headers: headers, stored: stored);
    return (local.toString(), null);
  }

  /// Starts fetching what libmpv reads first of the file at [address], one
  /// [of] gave out, before it asks.
  void prefetch(String address) => _proxy.prefetch(Uri.parse(address));

  /// Has the file at [address] asked for at what [quality] says now, ready
  /// to be opened again. Says whether that changed what it is asked for.
  bool requality(String address) => _proxy.requality(Uri.parse(address));

  /// Whether the server has begun sending the file at [address].
  bool begun(String address) => _proxy.begun(Uri.parse(address));

  /// Whether the server could not be reached the last time it was asked.
  bool get outOfReach => _proxy.outOfReach;

  /// [text] with the proxy's addresses put back as the server's own.
  String restore(String text) => _proxy.restore(text);

  Future<void> close() => _proxy.close();
}
