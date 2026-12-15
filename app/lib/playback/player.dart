import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';

/// What the player's controls do, to whichever device plays: this one
/// (see [LocalPlayer]), another the app controls, or a listen party's host
/// as far as it lets this device. [playerProvider] picks.
abstract interface class Player {
  /// Plays [items] in order, starting with the one at [startAt], [at] that
  /// far into it, and paused unless [play]. A radio station playing stops,
  /// unless [radio] is the one to play on.
  Future<void> playList(
    List<QueueItem> items, {
    required int startAt,
    RadioStation? radio,
    Duration at = Duration.zero,
    bool play = true,
  });

  /// Puts [items] into the queue: right after what is playing if [next],
  /// at the end otherwise, or at [at]. Returns how many went in.
  Future<int> enqueue(List<QueueItem> items, {required bool next, int? at});

  /// Adds [items] to the end of the queue.
  Future<void> append(List<QueueItem> items);

  /// Moves the track at [from] in the queue to [to]. What plays plays on.
  Future<void> moveInQueue(int from, int to);

  /// Takes the track at [index] out of the queue. Not the one playing.
  Future<void> removeFromQueue(int index);

  /// Takes everything after what is playing out of the queue, and stops a
  /// station that would fill it again. With [autoplayToo], the device that
  /// plays turns autoplay off as well.
  Future<void> clearUpNext({bool autoplayToo = false});

  /// Plays the track at [index] in the queue from its start.
  Future<void> jumpTo(int index);

  /// Puts what is up next in a random order, or back in the order it was.
  Future<void> toggleShuffle();

  /// What happens at the end of a track, from now on.
  Future<void> setRepeat(Repeat repeat);

  /// Plays a station built around [seed], named [title]: [first], if
  /// given, then songs like it.
  Future<void> startRadio(
    RadioSeed seed, {
    required String title,
    QueueItem? first,
  });

  /// Stops adding songs from the station, and with [dropSongs], takes out
  /// those it added that have not played.
  Future<void> stopRadio({bool dropSongs = false});

  Future<void> pause();

  Future<void> resume();

  Future<void> next();

  Future<void> previous();

  /// Goes to the track before this one however far into this one it is.
  Future<void> stepBack();

  Future<void> seek(Duration position);
}
