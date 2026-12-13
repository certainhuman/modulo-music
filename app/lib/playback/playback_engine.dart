import 'package:modulo/playback/stream_quality.dart';

/// What happens at the end of a track.
enum Repeat {
  /// Go on to the next, and stop after the last.
  off,

  /// Go on to the next, and from the last back to the first.
  all,

  /// Play the same track again.
  one,
}

/// Thrown on being asked to play where no sound is let out yet: a web
/// browser holds it back until the person has done something on the page.
/// What was to play is there, paused.
class PlaybackBlocked implements Exception {
  const PlaybackBlocked();

  static const message = 'Press Play: this browser blocks sound until you do.';

  @override
  String toString() => message;
}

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

  /// Whether what plays has stopped to wait for more of it to arrive.
  Stream<bool> get buffering;

  /// Replaces the queue and starts playing at [startAt], [at] that far
  /// into it, or with [play] false, waits there. Every item is fetched with
  /// [headers], which is how the server learns who is asking.
  ///
  /// The items in [stored] are files the server keeps, rather than streams
  /// it relays from a source as they come: any part of them can be fetched
  /// ahead of being played without costing the server a source's time.
  ///
  /// A [pause], or another [open], asked for while this is under way wins.
  /// Throws [PlaybackBlocked] where it may not play yet, as [play] does.
  Future<void> open(
    List<Uri> queue, {
    required int startAt,
    Map<String, String> headers,
    Set<Uri> stored,
    Duration at,
    bool play,
  });

  /// Adds [queue] to the end of what is playing, fetched with [headers].
  /// Those in [stored] are as for [open].
  Future<void> append(
    List<Uri> queue, {
    Map<String, String> headers,
    Set<Uri> stored,
  });

  /// Puts [url] into the queue at [index], fetched with [headers], and
  /// [stored] as for [open]. What is playing carries on.
  Future<void> insert(
    int index,
    Uri url, {
    Map<String, String> headers,
    bool stored,
  });

  /// Has the item at [index] play from [url] instead, fetched with
  /// [headers], and [stored] as for [open]: the same song from where its
  /// audio is now. Not the one playing. What is playing carries on. Once
  /// another queue is opened, what is left of it is not done: it was meant
  /// for the queue before.
  Future<void> replace(
    int index,
    Uri url, {
    Map<String, String> headers,
    bool stored,
  });

  /// Moves the item at [from] so that it is at [to] afterwards, as
  /// `list.insert(to, list.removeAt(from))` would. What is playing carries
  /// on, and [index] says where it is now.
  Future<void> move(int from, int to);

  /// Takes the item at [index] out of the queue. Not the one playing.
  Future<void> remove(int index);

  /// Plays the item at [index] from its start.
  Future<void> jump(int index);

  /// What happens at the end of a track, until changed.
  Future<void> setRepeat(Repeat mode);

  /// How good the audio streamed from the server is to be, from the next
  /// song that starts.
  Future<void> setQuality(StreamQuality quality);

  Future<void> play();

  Future<void> pause();

  Future<void> seek(Duration position);

  Future<void> next();

  Future<void> previous();

  /// Plays everything [decibels] louder (or, below zero, quieter) than it
  /// is, until changed. Used to even out loudness between tracks.
  Future<void> setGain(double decibels);

  /// How loud to play, from 0 for silent to 1 for as loud as it comes, on
  /// top of any gain: the person's own volume.
  Future<void> setVolume(double level);

  /// Stops playing and forgets the queue.
  Future<void> stop();

  Future<void> dispose();
}
