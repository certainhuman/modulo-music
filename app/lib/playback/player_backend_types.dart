/// libmpv's properties, under media_kit's player on a computer or phone.
abstract interface class Mpv {
  Future<void> setProperty(String name, String value);

  /// The property's value, or an empty string if libmpv has no such
  /// property.
  Future<String> getProperty(String name);

  /// Runs one of libmpv's commands, as `playlist-play-index current`.
  Future<void> command(List<String> words);

  /// Tells [onChange] the property's value each time libmpv says it may
  /// have changed, which can be to the same value; not while it has none.
  Future<void> observe(String name, void Function(String value) onChange);
}

/// How a web browser's media element is heard. The element itself can
/// only be made quieter than the audio is, never louder, so the web app
/// plays it through the Web Audio API instead, which can do both, and
/// which says when what it plays is heard.
abstract interface class WebOutput {
  /// Multiplies the audio by [amplitude]: 1 leaves it as it is.
  void set(double amplitude);

  /// Lets the sound out, and returns whether it is. Browsers hold it back
  /// until the person has done something on the page, so this is called on
  /// the way to playing.
  Future<bool> resume();

  /// Where in the song the sound heard now is, as near as the browser can
  /// say (see `BrowserHearing`); `null` while none is heard, as while
  /// paused, seeking or waiting for more of the song, or held back.
  Duration? heard();

  /// Plays [rate] times as fast, pitch and all: a small change is heard as
  /// none, where a browser keeping the pitch would stretch the sound,
  /// skipping or repeating a little of it now and then.
  void setRate(double rate);
}
