import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/queue_window.dart';
import 'package:modulo/devices/remote_link.dart';
import 'package:modulo/playback/local_player.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/player.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/server/models.dart';

/// The player while this device listens to a listen party: what is done to
/// it is asked of the party's host, as far as the host lets those listening,
/// and otherwise done here, as play and pause are (see
/// [RemoteLink.toParty]).
class PartyPlayer implements Player {
  PartyPlayer(this._ref);

  final Ref _ref;

  LocalPlayer get _local => _ref.read(localPlayerProvider.notifier);

  PlaybackState get _here => _ref.read(localPlayerProvider);

  /// Asks the host to do [action]; `null` while this device listens to no
  /// party, or where it is to be done here all the same.
  bool? _toParty(String action, [Json arguments = const {}]) =>
      _ref.read(remoteLinkProvider).toParty?.call(action, arguments);

  bool get _following => _ref.read(remoteLinkProvider).toParty != null;

  /// For commands that name a place in the host's queue: the track that is
  /// there. The host's count of changes to it is put in on the way.
  static Json _place(QueueItem item) => {
    'queue_version': 0,
    'track': item.track.id,
  };

  @override
  Future<void> playList(
    List<QueueItem> items, {
    required int startAt,
    RadioStation? radio,
    Duration at = Duration.zero,
    bool play = true,
  }) async {
    if (startAt < 0 || startAt >= items.length) return;
    if (!_following) {
      return _local.playList(
        items,
        startAt: startAt,
        radio: radio,
        at: at,
        play: play,
      );
    }
    // The party's host plays it, if it lets those listening.
    _toParty(
      'play',
      QueueWindow.fit(
        PlayerSnapshot(
          queue: items,
          index: startAt,
          position: at,
          playing: play,
          repeat: _here.repeat,
          radio: radio,
        ),
      ).toJson(),
    );
  }

  @override
  Future<int> enqueue(
    List<QueueItem> items, {
    required bool next,
    int? at,
  }) async {
    if (items.isEmpty) return 0;
    final asked = _toParty('enqueue', {
      'items': [for (final item in items) queueItemToJson(item)],
      'next': next,
    });
    if (asked != null) return asked ? items.length : 0;
    return _local.enqueue(items, next: next, at: at);
  }

  @override
  Future<void> append(List<QueueItem> items) async {
    if (items.isEmpty || _here.queue.isEmpty) return;
    final asked = _toParty('enqueue', {
      'items': [for (final item in items) queueItemToJson(item)],
      'next': false,
    });
    if (asked != null) return;
    await _local.append(items);
  }

  // A change to the queue that the host was asked to make is made here
  // too, at once, as the host makes it, rather than show the queue as it
  // was until the host says so (see [PartyFollower.asked]).

  @override
  Future<void> moveInQueue(int from, int to) async {
    final shown = _here;
    final length = shown.queue.length;
    if (from == to || from < 0 || to < 0 || from >= length || to >= length) {
      return;
    }
    final moved = shown.queue[from];
    final asked = _toParty('move', {
      'from_index': from,
      'to_index': to,
      ..._place(moved),
    });
    if (asked == false) return;
    await _local.moveInQueue(from, to);
  }

  @override
  Future<void> removeFromQueue(int index) async {
    final shown = _here;
    if (index == shown.index || index < 0 || index >= shown.queue.length) {
      return;
    }
    final asked = _toParty('remove', {
      'index': index,
      ..._place(shown.queue[index]),
    });
    if (asked == false) return;
    await _local.removeFromQueue(index);
  }

  @override
  Future<void> clearUpNext({bool autoplayToo = false}) async {
    final asked = _toParty('clear_up_next', {
      if (autoplayToo) 'autoplay': false,
    });
    if (asked == false) return;
    await _local.clearUpNext();
  }

  @override
  Future<void> jumpTo(int index) async {
    final shown = _here;
    if (index < 0 || index >= shown.queue.length) return;
    if (_toParty('jump', {'index': index, ..._place(shown.queue[index])}) !=
        null) {
      return;
    }
    await _local.jumpTo(index);
  }

  @override
  Future<void> toggleShuffle() async {
    if (_toParty('shuffle', {'on': !_here.shuffled}) != null) return;
    await _local.toggleShuffle();
  }

  @override
  Future<void> setRepeat(Repeat repeat) async {
    if (_toParty('repeat', {'mode': repeat.name}) != null) return;
    await _local.setRepeat(repeat);
  }

  @override
  Future<void> startRadio(
    RadioSeed seed, {
    required String title,
    QueueItem? first,
  }) async {
    final station = RadioStation(seed: seed, title: title);
    if (_toParty('start_radio', {
          'station': station.toJson(),
          if (first != null) 'first': queueItemToJson(first),
        }) !=
        null) {
      return;
    }
    await _local.startRadio(seed, title: title, first: first);
  }

  @override
  Future<void> stopRadio({bool dropSongs = false}) async {
    if (_toParty('stop_radio', {if (dropSongs) 'drop': true}) != null) return;
    await _local.stopRadio(dropSongs: dropSongs);
  }

  @override
  Future<void> pause() async {
    if (_toParty('pause') != null) return;
    await _local.pause();
  }

  @override
  Future<void> resume() async {
    if (_toParty('resume') != null) return;
    await _local.resume();
  }

  @override
  Future<void> next() async {
    if (_toParty('next') != null) return;
    await _local.next();
  }

  @override
  Future<void> previous() async {
    if (!_following) return _local.previous();
    _toParty('previous');
  }

  @override
  Future<void> stepBack() async {
    final shown = _here;
    if (!shown.hasPrevious) return;
    final index = shown.index - 1;
    if (_toParty('jump', {'index': index, ..._place(shown.queue[index])}) !=
        null) {
      return;
    }
    await _local.stepBack();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_toParty('seek', {'position_ms': position.inMilliseconds}) != null) {
      return;
    }
    await _local.seek(position);
  }
}
