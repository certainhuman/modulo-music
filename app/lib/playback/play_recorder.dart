import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/system/precise_clock.dart';

/// Tells the server, through the [outboxProvider], what this device's own
/// playback has been listened to: a play once enough of a song is heard,
/// more of it as it goes on, how it ended, and a song left before it
/// counted.
///
/// Only time that played through counts, not jumps made by seeking. The
/// player says what is heard ([heard]), and when a song begins ([begin]),
/// pauses ([paused]) or stops ([end]).
class PlayRecorder {
  PlayRecorder(this._ref);

  final Ref _ref;

  /// Plays shorter than this are not recorded.
  static const shortestCounted = Duration(seconds: 30);

  /// A play is recorded after half the track, or this much of it, has been
  /// heard, whichever comes first.
  static const enoughToCount = Duration(minutes: 4);

  /// A song left after less than this of it was heard is not told of: it
  /// was passed over, not listened to.
  static const leastSkipped = Duration(seconds: 2);

  /// How much more of a play must have been heard for the server to be
  /// told again while it may yet play on.
  static const _worthTelling = Duration(seconds: 10);

  /// A song heard to within this of its end ran to its end.
  static const _nearlyAll = Duration(seconds: 3);

  /// How long the current track has been listened to, counting only time
  /// that played through, not jumps made by seeking.
  Duration _listened = Duration.zero;

  /// When the current track was first heard: `null` until it sounds, so
  /// one waiting paused is not dated from when it was queued.
  DateTime? _startedAt;

  /// Whether the current track's play has been recorded.
  bool _counted = false;

  /// The song being listened to, its length as last known, and how far
  /// into it was last heard: what is told of it once it is left, when the
  /// queue has already moved on.
  QueueItem? _heardItem;
  Duration? _heardLength;
  Duration _reached = Duration.zero;

  /// How much of the play the server has been told of, and whether it has
  /// been told how it ended.
  Duration _told = Duration.zero;
  bool _toldEnded = false;

  /// Begins a listen to the current song, telling what became of the one
  /// before.
  void begin() {
    end();
    _listened = Duration.zero;
    _startedAt = null;
    _counted = false;
    _reached = Duration.zero;
    _told = Duration.zero;
    _toldEnded = false;
  }

  /// Whether what was heard reached the song's end.
  bool get _ranOut {
    final length = _heardLength;
    return length != null && _reached >= length - _nearlyAll;
  }

  /// Whether going from [from] to [to] was the song starting over from its
  /// end, as one on repeat does, and not a seek back to its start, which
  /// it is while [seeking].
  bool startedOver({
    required Duration from,
    required Duration to,
    required bool seeking,
  }) {
    final length = _heardLength;
    return !seeking &&
        length != null &&
        length > _nearlyAll * 2 &&
        to < _nearlyAll &&
        from >= length - _nearlyAll;
  }

  /// Tells the server what became of the song that was being listened to:
  /// of its play, how it ended and how much was heard in all, or, of one
  /// left before it counted, that it was.
  void end({bool stopped = false}) {
    final item = _heardItem;
    final startedAt = _startedAt;
    _heardItem = null;
    // Never heard, or not in the catalog yet to count it against.
    if (item == null || startedAt == null || item.isUpcoming) return;
    final finished = _ranOut;
    if (_counted) {
      if (_toldEnded) return;
      _tell(
        item,
        startedAt,
        again: true,
        ended: finished
            ? PlayReport.finished
            : stopped
            ? PlayReport.stopped
            : PlayReport.skipped,
      );
      return;
    }
    final length = _heardLength;
    if (finished || _listened < leastSkipped) return;
    if (length != null && length < shortestCounted) return;
    unawaited(
      _ref
          .read(outboxProvider.notifier)
          .add(
            SkipReport(
              trackId: item.track.id,
              startedAt: startedAt.toUtc(),
              listened: _listened,
              heard: _heardOf(item, startedAt),
            ),
          ),
    );
  }

  /// Tells the server more of a play it knows of, when enough more has
  /// been heard: as playing pauses, since it may never go on.
  void paused() {
    final item = _heardItem;
    final startedAt = _startedAt;
    if (item == null || startedAt == null || !_counted || _toldEnded) return;
    if (_listened - _told < _worthTelling) return;
    _tell(
      item,
      startedAt,
      again: true,
      ended: _ranOut ? PlayReport.finished : null,
    );
  }

  /// Counts [step] more of [current] as heard, up to [position], the song
  /// being [length] long as far as is known, and records its play once
  /// enough of it has been.
  void heard(
    QueueItem current, {
    required Duration step,
    required Duration position,
    required Duration? length,
  }) {
    _startedAt ??= _ref.read(clockProvider)();
    _listened += step;
    _reached = position;
    _heardItem = current;
    _heardLength = length;
    _countIfHeardEnough(current, length);
  }

  /// Puts the play of [item] as it stands in the outbox.
  void _tell(
    QueueItem item,
    DateTime startedAt, {
    required bool again,
    String? ended,
  }) {
    _told = _listened;
    _toldEnded = ended != null;
    final party = _ref.read(partyProvider);
    unawaited(
      _ref
          .read(outboxProvider.notifier)
          .add(
            PlayReport(
              trackId: item.track.id,
              playedAt: startedAt.toUtc(),
              listened: _listened,
              heard: _heardOf(item, startedAt),
              ended: ended,
              albumId: item.albumId,
              party: party.party == null
                  ? null
                  : party.hosting
                  ? 'host'
                  : 'member',
              again: again,
            ),
          ),
    );
  }

  /// Where and from what [item] was heard, begun at [startedAt].
  static Heard _heardOf(QueueItem item, DateTime startedAt) {
    final from = item.fromRadio ? 'radio' : item.playedFrom;
    final cut = from?.indexOf(':') ?? -1;
    return Heard(
      utcOffset: startedAt.timeZoneOffset,
      source: cut < 0 ? from : from!.substring(0, cut),
      sourceId: cut < 0 ? null : from!.substring(cut + 1),
    );
  }

  void _countIfHeardEnough(QueueItem current, Duration? length) {
    final startedAt = _startedAt;
    if (_counted || startedAt == null) return;
    // Not added yet, so there is nothing to count it against; it will be
    // in a moment.
    if (current.isUpcoming) return;
    if (length != null && length < shortestCounted) return;
    final enough = length == null || length ~/ 2 > enoughToCount
        ? enoughToCount
        : length ~/ 2;
    if (_listened < enough) return;
    _counted = true;
    _tell(current, startedAt, again: false);
  }
}
