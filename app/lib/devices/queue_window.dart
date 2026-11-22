import 'dart:convert';
import 'dart:math' as math;

import 'package:modulo/devices/device_models.dart';
import 'package:modulo/playback/playback_controller.dart';

/// The part of a queue devices tell each other of: all of it, unless that
/// is more than the server passes on. It takes frames of up to 1 MiB and
/// queues of up to 2000 tracks, and ends the connection for a bigger frame.
///
/// A place in a queue, as devices tell each other of it, is a place in this
/// part. The device whose queue it is knows where the part starts, so a
/// device that knows nothing of parts still names the right track.
class QueueWindow {
  const QueueWindow._(this.start, this.end, this.length);

  /// The part of [queue] to tell of while the track at [index] plays: a
  /// little of what played before it, and as much after it as there is room
  /// for.
  factory QueueWindow.around(List<QueueItem> queue, int index) {
    final length = queue.length;
    if (length == 0) return none;
    final at = index.clamp(0, length - 1);
    var bytes = _bytesOf(queue[at]);
    var start = at;
    var end = at + 1;
    bool fits(int more) {
      final size = _bytesOf(queue[more]);
      if (end - start >= mostTracks || bytes + size > mostBytes) return false;
      bytes += size;
      return true;
    }

    final behind = math.max(0, at - keptBehind);
    while (start > behind && bytes < mostBytes ~/ 4 && fits(start - 1)) {
      start--;
    }
    while (end < length && fits(end)) {
      end++;
    }
    while (start > 0 && fits(start - 1)) {
      start--;
    }
    return QueueWindow._(start, end, length);
  }

  static const none = QueueWindow._(0, 0, 0);

  /// As many tracks as the server takes.
  static const mostTracks = 2000;

  /// As much queue as fits in a frame, with room for the rest of it.
  static const mostBytes = 900 * 1024;

  /// How many tracks before the one playing are told of first.
  static const keptBehind = 100;

  /// How near the edge of the part the playing track gets before another
  /// part is told of.
  static const margin = 20;

  /// Where in the queue the part starts.
  final int start;

  /// Where it ends, not included.
  final int end;

  /// How long the queue is.
  final int length;

  bool get whole => start == 0 && end == length;

  /// Whether the track at [index] is far enough inside to keep telling of
  /// this part as it plays.
  bool holds(int index) {
    if (whole) return true;
    if (index < start || index >= end) return false;
    return (start == 0 || index - start >= margin) &&
        (end == length || end - index > margin);
  }

  bool sameAs(QueueWindow other) =>
      start == other.start && end == other.end && length == other.length;

  /// [queue]'s part, or [queue] itself if that is all of it.
  List<QueueItem> of(List<QueueItem> queue) =>
      whole ? queue : queue.sublist(start, end);

  /// [snapshot] with no more of its queue than can be told.
  static PlayerSnapshot fit(PlayerSnapshot snapshot) {
    final window = QueueWindow.around(snapshot.queue, snapshot.index);
    if (window.whole) return snapshot;
    return snapshot.copyWith(
      queue: window.of(snapshot.queue),
      index: snapshot.index - window.start,
    );
  }

  /// [items] as several lots, each small enough to send at once.
  static List<List<QueueItem>> lots(List<QueueItem> items) {
    final lots = <List<QueueItem>>[];
    var lot = <QueueItem>[];
    var bytes = 0;
    for (final item in items) {
      final size = _bytesOf(item);
      if (lot.isNotEmpty &&
          (lot.length >= mostTracks || bytes + size > mostBytes)) {
        lots.add(lot);
        lot = [];
        bytes = 0;
      }
      lot.add(item);
      bytes += size;
    }
    if (lot.isNotEmpty) lots.add(lot);
    return lots;
  }

  /// How many bytes each entry takes in a frame, worked out once each: a
  /// queue is looked over again whenever it changes.
  static final _sizes = Expando<int>();

  static int _bytesOf(QueueItem item) =>
      // And the comma after it.
      _sizes[item] ??=
          utf8.encode(jsonEncode(queueItemToJson(item))).length + 1;
}
