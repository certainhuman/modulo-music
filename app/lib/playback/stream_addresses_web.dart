/// In a web browser, the player fetches straight from the server: the
/// browser keeps a connection open and jumps within a file over it.
class StreamAddresses {
  /// What the player is to open for [url], and the headers it is to send
  /// itself.
  Future<(String, Map<String, String>?)> of(
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) async => (url.toString(), headers);

  /// Nothing is fetched ahead.
  void prefetch(String address) {}

  /// [text] as it is: the player was given the server's own addresses.
  String restore(String text) => text;

  Future<void> close() async {}
}
