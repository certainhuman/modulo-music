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

/// Thrown on being asked to play where the sound has nowhere to go: no
/// audio output could be opened, as on a computer whose Remote Desktop
/// session was disconnected. What was to play waits there, paused, rather
/// than be passed over, and plays once there is an output and Play is
/// pressed. [PlaybackEngine.errors] says [message] when an output goes as
/// it plays.
class NoAudioOutput implements Exception {
  const NoAudioOutput();

  static const message = 'Paused: no sound output to play on.';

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

  /// Messages for failures such as an unreachable or undecodable stream,
  /// and [NoAudioOutput.message] when the sound lost its way out as it
  /// played, and the engine paused where it was.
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
  /// Throws [PlaybackBlocked] or [NoAudioOutput] where it may not play
  /// yet, as [play] does, with the queue opened there, paused.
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

  /// Plays the item at [index] from its start. Where it may not play,
  /// throws as [play] does, and stays where it was.
  Future<void> jump(int index);

  /// What happens at the end of a track, until changed.
  Future<void> setRepeat(Repeat mode);

  /// How good the audio streamed from the server is to be, from the next
  /// song that starts.
  Future<void> setQuality(StreamQuality quality);

  /// Plays on. Throws [PlaybackBlocked] where a web browser holds the
  /// sound back, and [NoAudioOutput] where it has nowhere to go, having
  /// looked for an audio output afresh; it stays paused.
  Future<void> play();

  Future<void> pause();

  Future<void> seek(Duration position);

  /// Where in its track the sound heard just now is, as exactly as the
  /// engine can tell: on a computer or phone to a fraction of a
  /// millisecond, allowing for what the audio output holds yet to play,
  /// and in a web browser to a millisecond or two, where it says when its
  /// output is heard. `null` while it can't tell, as while paused, opening
  /// or seeking. Below zero as the next track is about to be heard, the
  /// end of the one before still sounding.
  ///
  /// Devices playing together line up by it: see `InStep`.
  Future<Duration?> sounding();

  /// Plays [rate] times as fast as it should, pitch and all, until set
  /// back to 1: a little faster or slower brings it in step with another
  /// device without a jump to be heard.
  Future<void> setRate(double rate);

  /// Goes on to the next item. Where it may not play, throws as [play]
  /// does, and stays where it was.
  Future<void> next();

  /// Goes back to the item before. Where it may not play, throws as [play]
  /// does, and stays where it was.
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
