import 'package:modulo/playback/stream_quality.dart';
import 'package:modulo/server/server_api.dart';
import 'package:web/web.dart' as web;

/// In a web browser, the player fetches straight from the server: the
/// browser keeps a connection open and jumps within a file over it.
///
/// With nothing between to time how fast songs arrive, Auto is High here.
/// A browser that cannot play the Opus the server converts to is sent
/// songs as they are, whatever the quality. Nothing between sees the server
/// go, either: the player's own failures say so.
class StreamAddresses {
  StreamAddresses(
    this.quality, {
    void Function(ServerUnreachableException error)? onUnreachable,
  });

  final QualityPolicy quality;

  static final bool _playsOpus =
      web.HTMLAudioElement().canPlayType('audio/webm; codecs="opus"') != '';

  /// The most kbps to ask for, or `null` for songs as they are.
  int? get _ceiling => !_playsOpus
      ? null
      : switch (quality.quality) {
          StreamQuality.auto => QualityPolicy.highKbps,
          _ => quality.ceiling,
        };

  /// What the player is to open for [url], and the headers it is to send
  /// itself.
  Future<(String, Map<String, String>?)> of(
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) async {
    final ceiling = _ceiling;
    if (ceiling == null || (url.scheme != 'http' && url.scheme != 'https')) {
      return (url.toString(), headers);
    }
    // At the end, so that the address still holds the server's as it was.
    return ('$url${url.hasQuery ? '&' : '?'}max_kbps=$ceiling', headers);
  }

  /// Nothing is fetched ahead.
  void prefetch(String address) {}

  /// Addresses are settled as they are given out.
  bool requality(String address) => false;

  /// Nothing says, so nothing is taken to have stalled.
  bool begun(String address) => false;

  /// Nothing says that either.
  bool get outOfReach => false;

  /// [text] as it is: the player was given the server's own addresses.
  String restore(String text) => text;

  Future<void> close() async {}
}
