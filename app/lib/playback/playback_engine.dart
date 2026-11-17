/// What the app needs from an audio backend.
///
/// The rest of the app only talks to this interface, so the backend
/// (media_kit today) can be replaced without touching the UI, and tests can
/// run without native audio.
abstract interface class PlaybackEngine {
  Stream<bool> get playing;

  Stream<Duration> get position;

  /// Length of the current item, once the backend knows it.
  Stream<Duration> get duration;

  /// Index of the current item in the queue passed to [open].
  Stream<int> get index;

  /// Messages for failures such as an unreachable or undecodable stream.
  Stream<String> get errors;

  /// Replaces the queue and starts playing at [startAt]. Every item is
  /// fetched with [headers], which is how the server learns who is asking.
  Future<void> open(
    List<Uri> queue, {
    required int startAt,
    Map<String, String> headers,
  });

  /// Adds [queue] to the end of what is playing, fetched with [headers].
  Future<void> append(List<Uri> queue, {Map<String, String> headers});

  Future<void> play();

  Future<void> pause();

  Future<void> seek(Duration position);

  Future<void> next();

  Future<void> previous();

  /// Plays everything [decibels] louder (or, below zero, quieter) than it
  /// is, until changed. Used to even out loudness between tracks.
  Future<void> setGain(double decibels);

  /// Stops playing and forgets the queue.
  Future<void> stop();

  Future<void> dispose();
}
