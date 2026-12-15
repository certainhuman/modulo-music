import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/loudness.dart';
import 'package:modulo/playback/play_recorder.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/player.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/silences.dart';
import 'package:modulo/playback/stream_quality.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/system/system_media_session.dart';

/// This device's own playback, whichever device the app controls.
final localPlayerProvider = NotifierProvider<LocalPlayer, PlaybackState>(
  LocalPlayer.new,
);

/// What this device's own playback did that its state does not show, for
/// what keeps the system's media controls told (see [LocalPlayer.happened]).
enum PlayedHere {
  /// The engine says it plays.
  playing,

  /// A new queue was opened here, to play or to wait.
  opened,

  /// Playing here was asked for: a queue opened to play, or played on.
  toPlay,

  /// It was sought.
  sought,
}

/// This device's own playback: its queue, and the engine that plays it.
/// What another device asks of this one, what keeps its music going, and
/// what the person does here while the app controls no other device all
/// end up here (see [PlaybackController], which picks).
class LocalPlayer extends Notifier<PlaybackState> implements Player {
  /// Pressing "previous" this far into a track restarts it instead of going
  /// to the track before, as music players conventionally do.
  static const restartThreshold = Duration(seconds: 3);

  late PlaybackEngine _engine;
  Duration _position = Duration.zero;

  /// What happened here that the state does not show, as it happens.
  final _happened = StreamController<PlayedHere>.broadcast(sync: true);

  /// What this device's own playback did that its state does not show,
  /// told at once, before the state changes with it.
  Stream<PlayedHere> get happened => _happened.stream;

  /// The gain last given to the engine, in dB.
  double? _gain;

  /// What is listened to here, told to the server.
  late final _recorder = PlayRecorder(ref);

  /// Whether the engine is being asked to seek: where it says it is may
  /// already be where it was sent.
  bool _seeking = false;

  /// The failures that are over as soon as it plays.
  static const _overOnPlaying = {
    PlaybackBlocked.message,
    Refused.message,
    NoAudioOutput.message,
  };

  /// The place in the queue of the track the failure shown is about.
  int? _errorIndex;

  @override
  PlaybackState build() {
    _engine = ref.watch(playbackEngineProvider);
    final subscriptions = <StreamSubscription<void>>[
      _engine.playing.listen((playing) {
        // Whatever started it, it plays on alongside another device the
        // app controls, with the system's controls to keep it going in the
        // background.
        if (playing) _happened.add(PlayedHere.playing);
        // Playing, the browser or the system lets it now.
        _local = _local.copyWith(
          playing: playing,
          clearError: playing && _overOnPlaying.contains(_local.error),
        );
        // In case it never plays on.
        if (!playing) _recorder.paused();
      }),
      _engine.duration.listen((duration) {
        _local = _local.copyWith(duration: duration);
      }),
      _engine.index.listen((index) {
        // While it waits for the server, the engine may pass over what it
        // cannot open by itself: where playback goes on is decided here.
        if (_heldAt != null) return;
        final local = _local;
        final steered = _steered;
        _steered = false;
        if (index != local.index && index >= 0 && index < local.queue.length) {
          // A song from the server that ended well short of its end, by
          // itself, was most likely cut off with the server.
          final left = local.current;
          final length = local.duration > Duration.zero
              ? local.duration
              : left?.track.duration;
          final cut =
              !steered &&
              left != null &&
              _fromServer(left) &&
              length != null &&
              _position > Duration.zero &&
              length - _position > _cutShortBy;
          final cutAt = _position;
          final lostTouch = _lostTouch;
          if (cut) _cut = (index: local.index, at: cutAt);
          _position = Duration.zero;
          _local = local.copyWith(index: index, duration: Duration.zero);
          _startListening();
          unawaited(_level());
          unawaited(_settleUpcoming(index));
          _keepGoing();
          // Offline, the engine passes over what it cannot play only by
          // failing to: one that needs the server is passed over here.
          if (!_playableNow(local.queue[index])) {
            unawaited(
              _carryOn(index: index, at: Duration.zero, play: local.playing),
            );
          } else if (cut && lostTouch && ref.read(onlineProvider)) {
            // Cut off by the server going for longer than the engine waits,
            // and back by now: it goes on from where it was cut.
            unawaited(_reopen(local.index, cutAt, play: local.playing));
          } else if (_outOfDate(local.queue[index])) {
            // Come to by the engine itself, as back to the start of the
            // queue, from where its audio was when it was queued.
            unawaited(_reopen(index, Duration.zero, play: local.playing));
          }
        }
      }),
      _engine.position.listen(_heard),
      _engine.buffering.listen(_onBuffering),
      _engine.errors.listen((error) {
        // Trying to open what it cannot have while it waits for the server.
        if (_heldAt != null) return;
        // The sound lost its way out, and the engine paused where it was:
        // no failure of the track's, which stays.
        if (error == NoAudioOutput.message) {
          _heldBackBy(error);
          return;
        }
        // A song kept on the device whose file cannot be opened, as one
        // removed from the disk meanwhile, streams again instead.
        if (_keptNamedIn(error) case final trackId?) {
          unawaited(_unkeep(trackId));
          return;
        }
        // The engine opens the next track a little early. If that fails it
        // says so then, about a track that is not playing, and tries again
        // when the track is reached, saying so again if it still fails.
        if (_aboutAnotherTrack(error)) {
          log(
            'Could not open a track ahead of time: $error',
            name: 'modulo.playback',
          );
          return;
        }
        // When the engine could not open the server's address, it only names
        // the address; the server says why.
        final local = _local;
        final current = local.current;
        final address = current == null ? null : _addressOf(current);
        final unopened =
            address != null &&
            (address.isScheme('http') || address.isScheme('https')) &&
            error.contains(address.toString());
        if (!unopened) {
          _local = local.copyWith(error: error);
          _errorIndex = local.index;
          return;
        }
        if (!ref.read(onlineProvider)) {
          // Not the track's doing: it carries on without the server.
          unawaited(_carryOn(index: local.index, at: _position));
          return;
        }
        _troubled = local.index;
        unawaited(_explain(local.index));
      }),
    ];
    listenSelf((before, now) {
      if (!identical(before?.queue, now.queue) || before?.index != now.index) {
        _keepAhead(now);
      }
    });
    ref.listen(onlineProvider, (was, online) {
      if (was == online) return;
      online ? unawaited(_serverBack()) : _serverGone();
    });
    // Songs downloaded or kept as they come play from the device, and
    // those no longer there from the server.
    ref.listen(
      audioOnDeviceProvider,
      (_, _) => unawaited(_useWhereAudioIsNow()),
    );
    ref.listen(levelingProvider, (_, _) => unawaited(_level()));
    final silences = SongSilences(ref.read(levelsLibraryProvider));
    _silences = silences;
    ref.onDispose(silences.close);
    ref.listen(
      streamQualityProvider,
      (_, quality) => unawaited(_engine.setQuality(quality)),
      fireImmediately: true,
    );
    ref.onDispose(() {
      unawaited(_happened.close());
      _starving?.cancel();
      for (final subscription in subscriptions) {
        subscription.cancel();
      }
    });
    return const PlaybackState();
  }

  final _random = math.Random();

  /// Whether a track can be played now.
  bool Function(QueueItem) canPlay() {
    final onDevice = ref.read(audioOnDeviceProvider);
    final online = ref.read(onlineProvider);
    // Without audio of its own, a track can still be streamed from a
    // source, while the server is there and can.
    final streaming = ref.read(canStreamProvider);
    return (item) =>
        onDevice.has(item.track.id) ||
        (online && (item.track.isPlayable || streaming));
  }

  /// Whether [item] plays without the server: downloaded, or kept to play
  /// next (see [SongCache]).
  bool _onDevice(QueueItem item) =>
      ref.read(audioOnDeviceProvider).has(item.track.id);

  /// Whether [item], in the queue, can play now: from this device, or from
  /// the server while it can be reached.
  bool _playableNow(QueueItem item) =>
      _onDevice(item) || ref.read(onlineProvider);

  /// Plays [items] in order, starting with the one at [startAt].
  ///
  /// Not all of them need be playable. Tracks on this device play from
  /// there. The rest are streamed: tracks the server has no audio for are
  /// never queued, and if the one at [startAt] cannot be played, nothing
  /// is. Without the server, those it has audio for are queued all the
  /// same, to play once it is back, and it starts at the first at or after
  /// [startAt] that this device has; with none, nothing plays. Asked only
  /// to wait there ([play] false), it queues every one and waits at
  /// [startAt].
  ///
  /// A radio station playing stops, unless [radio] is the one to play on.
  ///
  /// It starts [at] that far into the first track, and paused unless
  /// [play]. Another device that asked for it is [startedBy].
  @override
  Future<void> playList(
    List<QueueItem> items, {
    required int startAt,
    RadioStation? radio,
    Duration at = Duration.zero,
    bool play = true,
    String? startedBy,
  }) async {
    if (startAt < 0 || startAt >= items.length) return;
    final List<QueueItem> queue;
    var waits = false;
    if (ref.read(onlineProvider)) {
      final playable = canPlay();
      if (!playable(items[startAt])) return;
      queue = items.where(playable).toList();
      // By place in the list, not by track: a playlist can hold a track
      // twice.
      startAt = items.take(startAt).where(playable).length;
    } else {
      // Nothing is left out for needing the server: it plays once back.
      // Only what has no audio there either, and as far as is known cannot
      // stream, is, as it would be with the server; and nothing of a queue
      // put back as it was.
      final mayStream =
          ref.read(capabilitiesProvider).value?.streaming ?? false;
      bool keeps(QueueItem item) =>
          !play ||
          _onDevice(item) ||
          item.track.isPlayable ||
          item.isUpcoming ||
          mayStream;
      if (!keeps(items[startAt])) return;
      queue = items.where(keeps).toList();
      startAt = items.take(startAt).where(keeps).length;
      if (!_onDevice(queue[startAt])) {
        if (play) {
          final first = _onDeviceFrom(queue, startAt);
          if (first == null) return;
          startAt = first;
          at = Duration.zero;
        } else {
          waits = true;
        }
      }
    }

    final server = ref.read(serverApiProvider);
    _position = at;
    _happened.add(PlayedHere.opened);
    _unshuffled = null;
    _keptGoingFor = null;
    _stopWaiting();
    _steered = false;
    if (waits) _heldAt = at;
    if (play) _happened.add(PlayedHere.toPlay);
    _local = PlaybackState(
      queue: queue,
      index: startAt,
      repeat: _local.repeat,
      radio: radio,
      startedBy: startedBy,
      waiting: waits,
    );
    _startListening();
    // Before opening, so the first track starts at its own level.
    await _level();
    await _orHeldBack(
      () => _engine.open(
        [for (final item in queue) _give(item)],
        startAt: startAt,
        // Only the streamed items use these; local files need no sign-in.
        headers: server.authHeaders,
        stored: _storedOf(queue),
        at: at,
        play: play,
      ),
    );
    // Opening a new queue may set the engine's own back.
    final repeat = _local.repeat;
    if (repeat != Repeat.off) await _engine.setRepeat(repeat);
    // A song not yet added that it starts with is added as it starts, as
    // the rest are as they come.
    if (_local.current?.isUpcoming ?? false) {
      unawaited(_settleUpcoming(_local.index));
    }
  }

  /// Does [start], which starts sound, saying so if the browser holds the
  /// sound back, or the sound has nowhere to go.
  Future<void> _orHeldBack(Future<void> Function() start) async {
    try {
      await start();
    } on PlaybackBlocked {
      _heldBackBy(PlaybackBlocked.message);
    } on NoAudioOutput {
      _heldBackBy(NoAudioOutput.message);
    }
  }

  /// Shows [why] sound did not start, until it does.
  void _heldBackBy(String why) {
    if (!ref.mounted) return;
    _errorIndex = _local.index;
    _local = _local.copyWith(error: why);
  }

  // --- The queue -------------------------------------------------------------

  /// What was up next before it was shuffled, to put it back in that order.
  List<QueueItem>? _unshuffled;

  /// Puts [items] into the queue: right after what is playing if [next],
  /// and otherwise at the end. With nothing playing, they start playing.
  /// Those that cannot be played now are left out. Returns how many went
  /// in.
  ///
  /// [at] puts them at that place in the queue instead, as where they were
  /// dropped in it. [fromElsewhere], they were put in by another device, or
  /// for this one while the app controls another.
  @override
  Future<int> enqueue(
    List<QueueItem> items, {
    required bool next,
    int? at,
    bool fromElsewhere = false,
  }) async {
    if (items.isEmpty) return 0;
    // What another device queues may stream, which may not be known yet.
    if (fromElsewhere && !items.every(canPlay())) {
      await _learnWhetherTheServerStreams();
    }
    final playable = items.where(canPlay()).toList();
    if (playable.isEmpty) return 0;
    final local = _local;
    if (local.queue.isEmpty) {
      await playList(playable, startAt: 0);
      return playable.length;
    }
    final place =
        at?.clamp(0, local.queue.length) ??
        (next ? local.index + 1 : _endOfWhatWasChosen());
    // What plays keeps playing: anything put in before it moves it along.
    final index = place <= local.index ? local.index + playable.length : null;
    _local = local.copyWith(
      queue: [
        ...local.queue.take(place),
        ...playable,
        ...local.queue.skip(place),
      ],
      index: index,
    );
    _unshuffled?.addAll(playable);
    final headers = ref.read(serverApiProvider).authHeaders;
    for (final (offset, item) in playable.indexed) {
      await _engine.insert(
        place + offset,
        _give(item),
        headers: headers,
        stored: _storedOnServer(item),
      );
    }
    return playable.length;
  }

  /// Where songs added to the end of the queue go: before radio's, if a
  /// station is playing, so they are not kept waiting behind it.
  int _endOfWhatWasChosen() {
    final local = _local;
    if (local.radio == null) return local.queue.length;
    final firstFromRadio = local.queue.indexWhere(
      (item) => item.fromRadio,
      local.index + 1,
    );
    return firstFromRadio < 0 ? local.queue.length : firstFromRadio;
  }

  /// Moves the track at [from] in the queue to [to], as
  /// `queue.insert(to, queue.removeAt(from))` would. What is playing keeps
  /// playing.
  @override
  Future<void> moveInQueue(int from, int to) async {
    final local = _local;
    final length = local.queue.length;
    if (from == to || from < 0 || to < 0 || from >= length || to >= length) {
      return;
    }
    final current = local.current;
    final queue = [...local.queue];
    queue.insert(to, queue.removeAt(from));
    final index = queue.indexWhere((item) => identical(item, current));
    _local = local.copyWith(queue: queue, index: index);
    await _engine.move(from, to);
  }

  /// Takes the track at [index] out of the queue. Not the one playing.
  @override
  Future<void> removeFromQueue(int index) async {
    final local = _local;
    if (index == local.index || index < 0 || index >= local.queue.length) {
      return;
    }
    final removed = local.queue[index];
    final queue = [...local.queue]..removeAt(index);
    final playing = index < local.index ? local.index - 1 : local.index;
    _local = local.copyWith(queue: queue, index: playing);
    _unshuffled?.removeWhere((item) => identical(item, removed));
    await _engine.remove(index);
  }

  /// What Clear in Up next does: everything after what is playing goes, and
  /// so does what would fill it again, a station and autoplay alike. Autoplay
  /// stays off until it is turned on again.
  Future<void> clear() async {
    await ref.read(autoplayProvider.notifier).set(false);
    if (!ref.mounted) return;
    await clearUpNext();
  }

  /// Takes everything after what is playing out of the queue, and stops a
  /// station that would fill it again. Autoplay is turned off here by
  /// [clear], not by [autoplayToo], which is for another device.
  @override
  Future<void> clearUpNext({bool autoplayToo = false}) async {
    if (_local.radio != null) _local = _local.copyWith(clearRadio: true);
    final local = _local;
    final last = local.queue.length - 1;
    if (last <= local.index) return;
    final keep = local.index + 1;
    _local = local.copyWith(queue: local.queue.sublist(0, keep));
    _unshuffled = _unshuffled == null ? null : [];
    for (var index = last; index >= keep; index--) {
      await _engine.remove(index);
    }
  }

  /// Takes [queue] as this device's own where it differs only after the
  /// track playing, which is at [index] in it and plays on as it is: what
  /// a listen party's host added, took out or put in another order.
  /// Returns whether it could; nothing changes where it could not.
  Future<bool> adoptUpNext(List<QueueItem> queue, int index) async {
    final local = _local;
    if (local.current == null ||
        index != local.index ||
        queue.length <= index ||
        local.queue.length <= index) {
      return false;
    }
    for (var at = 0; at <= index; at++) {
      if (queue[at].track.id != local.queue[at].track.id) return false;
    }
    final keep = index + 1;
    final upNext = queue.sublist(keep);
    final last = local.queue.length - 1;
    _local = local.copyWith(queue: [...local.queue.take(keep), ...upNext]);
    _unshuffled = null;
    for (var at = last; at >= keep; at--) {
      await _engine.remove(at);
    }
    if (upNext.isNotEmpty) {
      await _engine.append(
        [for (final item in upNext) _give(item)],
        headers: ref.read(serverApiProvider).authHeaders,
        stored: _storedOf(upNext),
      );
    }
    return true;
  }

  /// Plays the track at [index] in the queue from its start. Unless
  /// [askedElsewhere], by another device or for a party's host, the person
  /// here chose it: no other device started what plays.
  @override
  Future<void> jumpTo(int index, {bool askedElsewhere = false}) async {
    if (index < 0 || index >= _local.queue.length) return;
    if (!askedElsewhere) _local = _local.copyWith(clearStartedBy: true);
    // Without the server, one that needs it cannot be played.
    if (!_playableNow(_local.queue[index])) return;
    if (index == _local.index && _heldAt == null) {
      await seek(Duration.zero);
      await _orHeldBack(_engine.play);
      return;
    }
    await _steer(index);
  }

  /// Puts what is up next in a random order, or back in the order it was.
  @override
  Future<void> toggleShuffle() async {
    final local = _local;
    final upNext = local.upNext;
    final List<QueueItem> order;
    if (local.shuffled) {
      // As it was, with whatever has been added since after it.
      final before = _unshuffled ?? const [];
      order = [
        for (final item in before)
          if (upNext.any((next) => identical(next, item))) item,
        for (final item in upNext)
          if (!before.any((was) => identical(was, item))) item,
      ];
      _unshuffled = null;
    } else {
      _unshuffled = [...upNext];
      order = [...upNext]..shuffle(_random);
    }
    _local = local.copyWith(shuffled: !local.shuffled);
    await _reorderUpNext(order);
  }

  /// Puts what is up next in [order], one move at a time, as the engine
  /// takes them.
  Future<void> _reorderUpNext(List<QueueItem> order) async {
    final start = _local.index + 1;
    for (final (offset, item) in order.indexed) {
      final to = start + offset;
      final from = _local.queue.indexWhere((queued) => identical(queued, item));
      if (from < 0 || from == to) continue;
      await moveInQueue(from, to);
    }
  }

  /// What happens at the end of a track, from now on.
  @override
  Future<void> setRepeat(Repeat repeat) async {
    _local = _local.copyWith(repeat: repeat);
    await _engine.setRepeat(repeat);
  }

  /// Whether [item] plays from the server, rather than from this device.
  bool _fromServer(QueueItem item) => !_onDevice(item);

  /// Whether [item] plays from a file the server keeps, rather than one it
  /// streams from a source as it goes, or this device's own copy.
  bool _storedOnServer(QueueItem item) =>
      item.recording == null && item.track.isPlayable && _fromServer(item);

  /// Where the items in [items] that the server keeps files of play from.
  Set<Uri> _storedOf(Iterable<QueueItem> items) => {
    for (final item in items)
      if (_storedOnServer(item)) _urlOf(item),
  };

  /// Asks the server why it would not send the track at [index], and says
  /// so, if it is still the one that failed. If the server could not be
  /// asked, that is no failure of the track: playback carries on without
  /// the server (see [_serverGone]).
  Future<void> _explain(int index) async {
    final item = _local.queue.elementAtOrNull(index);
    if (item == null) return;
    final reason = await ref
        .read(serverApiProvider)
        .whyNotSent(_addressOf(item));
    if (!ref.mounted || _troubled != index) return;
    _troubled = null;
    if (!ref.read(onlineProvider)) return;
    _errorIndex = index;
    _local = _local.copyWith(error: reason ?? 'The server could not send it.');
  }

  /// Whether the engine's [error] names the address of a track in the queue
  /// other than the one playing.
  bool _aboutAnotherTrack(String error) {
    final current = _local.current;
    if (current == null || _names(error, _addressOf(current))) return false;
    return _local.queue.any((item) => _names(error, _addressOf(item)));
  }

  /// Whether the engine's [error] names [address]: as it is, or, for a
  /// file, by its path, as libmpv names files.
  static bool _names(String error, Uri address) {
    if (error.contains(address.toString())) return true;
    if (!address.isScheme('file')) return false;
    try {
      return error.contains(address.toFilePath());
    } on UnsupportedError {
      return false;
    }
  }

  /// The track whose song kept on the device the engine's [error] names,
  /// if any.
  String? _keptNamedIn(String error) {
    final cache = ref.read(songCacheProvider);
    for (final item in _local.queue) {
      final kept = cache.locationOf(item.track.id);
      if (kept != null && _given[item] == kept && _names(error, kept)) {
        return item.track.id;
      }
    }
    return null;
  }

  /// Lets go of the song kept of [trackId], which the engine could not
  /// open, and has the engine stream it where it is in the queue: the
  /// track playing from where it was, the rest when they come.
  Future<void> _unkeep(String trackId) async {
    await ref.read(songCacheProvider.notifier).letGo(trackId);
    if (!ref.mounted) return;
    final local = _local;
    final headers = ref.read(serverApiProvider).authHeaders;
    for (final (index, item) in local.queue.indexed) {
      if (item.track.id != trackId || _given[item] == _urlOf(item)) continue;
      if (index == local.index) {
        if (ref.read(onlineProvider)) {
          await _reopen(index, _position, play: local.playing);
        } else {
          await _carryOn(index: index, at: _position, play: local.playing);
        }
        return;
      }
      if (!identical(_local.queue, local.queue)) return;
      await _engine.replace(
        index,
        _give(item),
        headers: headers,
        stored: _storedOnServer(item),
      );
    }
  }

  /// What the engine was given for each item in the queue: see [_give].
  final _given = Expando<Uri>('address given');

  /// Where [item] plays from, as the engine is given it, noted.
  Uri _give(QueueItem item) => _given[item] = _urlOf(item);

  /// Where the engine was given [item] to play from.
  Uri _addressOf(QueueItem item) => _given[item] ?? _urlOf(item);

  /// Where [item] plays from: the device, the server, or for a song not
  /// yet added, the server's stream of the recording.
  Uri _urlOf(QueueItem item) {
    final server = ref.read(serverApiProvider);
    final recording = item.recording;
    final (page, source) = (item.page, item.songSource);
    return ref.read(audioOnDeviceProvider).locationOf(item.track.id) ??
        (recording != null
            ? server.listenUrl(recording, radio: item.fromRadio)
            : item.isUpcoming && page != null && source != null
            ? server.listenLinkUrl(page, source, radio: item.fromRadio)
            : server.streamUrl(item.track.id, radio: item.fromRadio));
  }

  /// Adds [items] to the end of the queue.
  @override
  Future<void> append(List<QueueItem> items) async {
    if (items.isEmpty || _local.queue.isEmpty) return;
    _local = _local.copyWith(queue: [..._local.queue, ...items]);
    await _engine.append(
      [for (final item in items) _give(item)],
      headers: ref.read(serverApiProvider).authHeaders,
      stored: _storedOf(items),
    );
  }

  /// Tries again to add what plays, where it is a song not yet added, as
  /// resuming it or seeking in it does; once, at a time.
  Future<void> addPlaying() => _settleUpcoming(_local.index);

  /// The songs not yet added that are being added just now.
  final _settling = Set<QueueItem>.identity();

  /// When a song not yet added starts, the server adds it as it streams.
  /// The real track is swapped in, so it can be made a favorite, put in
  /// a playlist and counted as played. Where that fails it is marked (see
  /// [unaddedProvider]), to be tried again.
  Future<void> _settleUpcoming(int index) async {
    final item = _local.queue.elementAtOrNull(index);
    if (item == null || !item.isUpcoming || !_settling.add(item)) return;
    final unadded = ref.read(unaddedProvider.notifier)
      ..unmark(unaddedKey(item));
    final api = ref.read(serverApiProvider);
    final (recording, page, source) = (
      item.recording,
      item.page,
      item.songSource,
    );
    try {
      final track = recording != null
          ? await api.listen(recording)
          : await api.listenLink(page!, source!);
      if (!ref.mounted) return;
      final queue = [..._local.queue];
      final at = queue.indexWhere((queued) => identical(queued, item));
      if (at < 0) return;
      final settled = QueueItem(
        track: track,
        albumTitle: item.albumTitle,
        albumMusicbrainzId: item.albumMusicbrainzId,
        fromRadio: item.fromRadio,
        playedFrom: item.playedFrom,
        page: item.page,
        songSource: item.songSource,
        picture: item.picture,
      );
      queue[at] = settled;
      // The engine still has it where it was given.
      _given[settled] = _given[item];
      final unshuffled = _unshuffled;
      if (unshuffled != null) {
        final at = unshuffled.indexWhere((was) => identical(was, item));
        if (at >= 0) unshuffled[at] = settled;
      }
      _local = _local.copyWith(queue: queue);
    } on ServerException catch (error) {
      log(
        'Could not add a song as it played',
        name: 'modulo.playback',
        error: error,
      );
      if (ref.mounted) unadded.mark(unaddedKey(item));
    } finally {
      _settling.remove(item);
    }
  }

  // --- Radio -----------------------------------------------------------------

  /// Fewer songs than this up next, and radio asks for more.
  static const _refillBelow = 4;

  /// Songs asked of a station at once.
  static const _batch = 25;

  /// Songs played that stay in the queue, to go back to; older ones go as
  /// radio adds more.
  static const _keptBehind = 50;

  /// Songs whose IDs are sent as already heard or queued, at most.
  static const _excludedAtMost = 200;

  /// How near its end a song is when radio makes sure something follows,
  /// in case the queue was only that song.
  static const _nearTheEnd = Duration(seconds: 45);

  /// The station being asked for more just now, if any.
  RadioStation? _refilling;

  /// The song near whose end [_keepGoing] last ran, so it runs once each.
  QueueItem? _keptGoingFor;

  /// Plays a station built around [seed], named [title]: [first], if
  /// given, then songs like it, more coming as the queue runs low. With
  /// [first] already playing, it plays on and the station follows it.
  ///
  /// Throws, saying why, if nothing like it could be found.
  @override
  Future<void> startRadio(
    RadioSeed seed, {
    required String title,
    QueueItem? first,
    String? startedBy,
  }) async {
    final station = RadioStation(seed: seed, title: title);
    final server = ref.read(serverApiProvider);
    final recording = first?.recording;
    final starting = ref.read(startingProvider.notifier);
    if (recording != null) starting.start(recording);
    try {
      final items = await server.radio(
        seed.toJson(),
        exclude: [if (first != null) ..._idsOf(first)],
        count: _batch,
      );
      await _learnWhetherTheServerStreams();
      if (!ref.mounted) return;
      final playable = canPlay();
      final queued = [for (final item in items) _queueItemOf(item)]
          .where(playable)
          .toList();
      final current = _local.current;
      if (first != null && current != null && _same(current, first)) {
        // Playing already: what follows becomes the station.
        await clearUpNext();
        _local = _local.copyWith(radio: station, startedBy: startedBy);
        await append(queued);
        return;
      }
      if (queued.isEmpty && first == null) {
        throw const ServerException("Radio couldn't find similar songs.");
      }
      if (recording != null) await server.ready(recording);
      await playList(
        [?first, ...queued],
        startAt: 0,
        radio: station,
        startedBy: startedBy,
      );
    } finally {
      if (recording != null) starting.done(recording);
    }
  }

  /// Stops adding songs from the station. What it queued stays, unless
  /// [dropSongs]: then the songs it added that have not played go too.
  @override
  Future<void> stopRadio({bool dropSongs = false}) async {
    if (_local.radio == null) return;
    _local = _local.copyWith(clearRadio: true);
    if (!dropSongs) return;
    // From the end, so that each place is still where it was.
    for (var at = _local.queue.length - 1; at > _local.index; at--) {
      final item = _local.queue[at];
      if (!item.fromRadio) continue;
      _local = _local.copyWith(queue: [..._local.queue]..removeAt(at));
      _unshuffled?.removeWhere((other) => identical(other, item));
      await _engine.remove(at);
    }
  }

  /// Makes sure music goes on, as autoplay just turned on wants: see
  /// [_keepGoing].
  void keepGoing() => _keepGoing();

  /// Makes sure music goes on: a station playing is asked for more as its
  /// songs ahead run low; and with none, if autoplay is on, songs like the
  /// last of those chosen follow them as soon as something plays, under
  /// the line in Up next. Autoplay's songs are picked again as the songs
  /// chosen change, and go while everything repeats. [autoplayOnly], as
  /// the queue changes, a station is not asked for more: that waits for
  /// its songs to play.
  void _keepGoing({bool autoplayOnly = false}) {
    if (!ref.mounted) return;
    final local = _local;
    final station = local.radio;
    final current = local.current;
    final autoplayOn = ref.read(autoplayProvider);
    if (station != null) {
      // Not once its own songs play: they are what was chosen to follow.
      if (station.autoplay && current != null && !current.fromRadio) {
        if (local.repeat != Repeat.off || !autoplayOn) {
          unawaited(stopRadio(dropSongs: true));
          return;
        }
        final like = _autoplaySeed(local);
        if (!_seededBy(station, like)) {
          final again = _autoplayStation(like);
          _local = local.copyWith(radio: again);
          unawaited(_refill(again, replacing: true));
          return;
        }
      }
      if (!autoplayOnly && _radioAhead(local) < _refillBelow) {
        unawaited(_refill(station));
      }
      return;
    }
    if (current == null ||
        local.repeat != Repeat.off ||
        !autoplayOn ||
        !ref.read(onlineProvider)) {
      return;
    }
    final autoplay = _autoplayStation(_autoplaySeed(local));
    _local = local.copyWith(radio: autoplay);
    if (_radioAhead(local) < _refillBelow) unawaited(_refill(autoplay));
  }

  /// Autoplay, built around the songs with the IDs [like].
  static RadioStation _autoplayStation(List<String> like) => RadioStation(
    seed: RecentSeed(like),
    title: 'What you just played',
    autoplay: true,
  );

  /// The songs autoplay picks songs like: the last five of those chosen,
  /// wherever they are among its own, so that moving one past its songs
  /// does not have them picked again.
  static List<String> _autoplaySeed(PlaybackState local) {
    final chosen = [
      for (final item in local.queue)
        if (!item.fromRadio) item.recording ?? item.track.id,
    ];
    return chosen.sublist(math.max(0, chosen.length - 5));
  }

  static bool _seededBy(RadioStation station, List<String> like) =>
      switch (station.seed) {
        RecentSeed(:final ids) =>
          ids.length == like.length &&
              [for (var at = 0; at < ids.length; at++) ids[at] == like[at]]
                  .every((same) => same),
        _ => false,
      };

  /// How many songs a station added are still to play.
  static int _radioAhead(PlaybackState local) =>
      local.queue.skip(local.index + 1).where((item) => item.fromRadio).length;

  /// Adds the next songs of [station] to the end of the queue, unless
  /// something else is playing by the time they come. [replacing], they
  /// take the place of the songs a station added still to play.
  Future<void> _refill(RadioStation station, {bool replacing = false}) async {
    if (identical(_refilling, station) || !ref.read(onlineProvider)) return;
    _refilling = station;
    try {
      final items = await ref
          .read(serverApiProvider)
          .radio(
            station.seed.toJson(),
            exclude: _excluded(butRadioAhead: replacing),
            count: _batch,
          );
      await _learnWhetherTheServerStreams();
      if (!ref.mounted ||
          !identical(_local.radio, station) ||
          !ref.read(onlineProvider)) {
        return;
      }
      final queued = [for (final item in items) _queueItemOf(item)]
          .where(canPlay())
          .toList();
      if (queued.isEmpty) return;
      // The queue may have run out meanwhile, as without the server: what
      // comes now plays on from its end.
      final ranOut =
          !_local.playing &&
          _heldAt == null &&
          _reachedEnd &&
          _local.index == _local.queue.length - 1;
      if (replacing) await _dropRadioAhead();
      await _trimPlayed();
      final first = _local.queue.length;
      await append(queued);
      if (ranOut && _local.queue.length > first) {
        await _orHeldBack(() => _engine.jump(first));
      }
    } on ServerException catch (error) {
      log(
        'Could not get more songs for the radio',
        name: 'modulo.playback',
        error: error,
      );
    } finally {
      if (identical(_refilling, station)) _refilling = null;
    }
  }

  /// Takes the songs a station added that are still to play out of the
  /// queue, from the end, so that each place is still where it was.
  Future<void> _dropRadioAhead() async {
    for (var at = _local.queue.length - 1; at > _local.index; at--) {
      final item = _local.queue[at];
      if (!item.fromRadio) continue;
      _local = _local.copyWith(queue: [..._local.queue]..removeAt(at));
      _unshuffled?.removeWhere((other) => identical(other, item));
      await _engine.remove(at);
    }
  }

  /// Radio's songs mostly stream: whether the server can stream is asked
  /// once, by whatever needs it first, and radio may be first.
  Future<void> _learnWhetherTheServerStreams() async {
    try {
      await ref.read(capabilitiesProvider.future);
    } on Object catch (error) {
      log(
        'Could not ask what the server can do',
        name: 'modulo.playback',
        error: error,
      );
    }
  }

  /// Lets go of songs played long ago, so the queue does not grow forever.
  Future<void> _trimPlayed() async {
    final excess = _local.index - _keptBehind;
    for (var removed = 0; removed < excess; removed++) {
      await removeFromQueue(0);
    }
  }

  /// What a station should not play again: the queue's songs, the latest
  /// first.
  List<String> _excluded({bool butRadioAhead = false}) {
    final ids = <String>{};
    final queue = _local.queue;
    for (var at = queue.length - 1; at >= 0; at--) {
      final item = queue[at];
      if (butRadioAhead && at > _local.index && item.fromRadio) continue;
      ids.addAll(_idsOf(item));
      if (ids.length >= _excludedAtMost) break;
    }
    return ids.take(_excludedAtMost).toList();
  }

  /// What the server knows [item] by: its catalog track and recording.
  static Iterable<String> _idsOf(QueueItem item) => {
    if (!item.isUpcoming) item.track.id,
    ?item.recording,
    ?item.track.musicbrainzId,
  };

  static bool _same(QueueItem a, QueueItem b) =>
      identical(a, b) ||
      (!a.isUpcoming && !b.isUpcoming && a.track.id == b.track.id) ||
      (a.recording != null && a.recording == b.recording);

  static QueueItem _queueItemOf(RadioItem item) => switch (item) {
    RadioTrack(:final listed) => QueueItem.listed(listed, fromRadio: true),
    RadioUpcoming(:final upcoming, :final album) => QueueItem.upcoming(
      upcoming,
      albumTitle: album?.title ?? '',
      albumMusicbrainzId: album?.musicbrainzId,
      fromRadio: true,
    ),
  };

  /// Stops playing and empties the queue, as when signing out.
  Future<void> stop() async {
    _recorder.end(stopped: true);
    _stopWaiting();
    await _engine.stop();
    _position = Duration.zero;
    _unshuffled = null;
    state = PlaybackState(repeat: state.repeat);
  }

  @override
  Future<void> pause() async {
    // Waiting for the server, it then stays paused.
    _playOnReturn = false;
    await _engine.pause();
  }

  /// Plays on, if there is anything to play. Another device that asked is
  /// [startedBy].
  ///
  /// Without the server, a track that needs it is passed over for the next
  /// that this device has, or with none, waits for the server.
  @override
  Future<void> resume({String? startedBy}) async {
    final current = _local.current;
    if (current == null) return;
    // Played on by the person here, it is no other device's doing. And
    // whether it plays is found out afresh.
    _errorIndex = null;
    _local = _local.copyWith(
      startedBy: startedBy,
      clearStartedBy: startedBy == null,
      clearError: true,
    );
    _happened.add(PlayedHere.toPlay);
    final held = _heldAt;
    if (held != null || !_playableNow(current)) {
      await _carryOn(index: _local.index, at: held ?? _position);
      return;
    }
    await _orHeldBack(_engine.play);
    // A song that could not be added as it started is tried again.
    unawaited(_settleUpcoming(_local.index));
  }

  @override
  Future<void> next() async {
    final local = _local;
    if (!ref.read(onlineProvider)) {
      // On to the next track this device has.
      final to = _onDeviceFrom(
        local.queue,
        local.index + 1,
        wrap: local.repeat == Repeat.all,
      );
      if (to != null && to != local.index) await _steer(to);
      return;
    }
    if (local.hasNext) {
      _steered = true;
      await _orHeldBack(_engine.next);
    }
  }

  @override
  Future<void> previous() async {
    final local = _local;
    if (!ref.read(onlineProvider)) {
      // Back to the track before that this device has, or to the start of
      // this one, if it has this one.
      final current = local.current;
      final restarts =
          current != null &&
          _heldAt == null &&
          _onDevice(current) &&
          _position > restartThreshold;
      final to = restarts
          ? null
          : _onDeviceBefore(local.queue, local.index - 1);
      if (to != null) {
        await _steer(to);
      } else if (current != null && _heldAt == null && _onDevice(current)) {
        await seek(Duration.zero);
      }
      return;
    }
    if (_position > restartThreshold || !local.hasPrevious) {
      await seek(Duration.zero);
    } else {
      _steered = true;
      await _orHeldBack(_engine.previous);
    }
  }

  /// Goes to the track before this one however far into this one it is:
  /// what swiping back to its cover does. [previous], the button, first
  /// starts this one again.
  @override
  Future<void> stepBack() async {
    if (!_local.hasPrevious) return;
    final index = _local.index - 1;
    if (!ref.read(onlineProvider)) {
      final to = _onDeviceBefore(_local.queue, index);
      if (to != null) await _steer(to);
      return;
    }
    _steered = true;
    await _orHeldBack(_engine.previous);
  }

  @override
  Future<void> seek(Duration position) async {
    _reachedEnd = false;
    if (_heldAt != null) {
      // Where it goes on from once the server is back.
      _heldAt = position;
      _position = position;
      ref.invalidate(playbackPositionProvider);
      return;
    }
    _seeking = true;
    try {
      await _engine.seek(position);
    } finally {
      _seeking = false;
    }
    _position = position;
    _happened.add(PlayedHere.sought);
    // A song that could not be added as it started is tried again.
    unawaited(_settleUpcoming(_local.index));
  }

  // --- Without the server -----------------------------------------------------
  //
  // The queue keeps what needs the server while it cannot be reached: it is
  // passed over, for what this device has, and plays again once the server
  // is back. When nothing after it is on this device, playback waits where
  // it stopped, and goes on from there by itself once the server is back.

  /// Where in the track at the queue's [PlaybackState.index] playback
  /// stopped to wait for the server, while it waits. The engine may be
  /// anywhere meanwhile, and what it says is not listened to.
  Duration? _heldAt;

  /// Whether what waits plays once the server is back, rather than waits
  /// there paused, as when paused meanwhile, or put back paused.
  bool _playOnReturn = false;

  /// The place in the queue of a track the engine could not open from the
  /// server, while it is asked why.
  int? _troubled;

  /// The track from the server that ended well short of its end just now,
  /// as when the server went part way through, and where.
  ({int index, Duration at})? _cut;

  /// How far short of its end a track from the server ends for it to be
  /// taken as cut off.
  static const _cutShortBy = Duration(seconds: 5);

  /// Whether the engine was just told to go to another track, which is no
  /// track ending: see [_cut].
  bool _steered = false;

  /// Whether the server could not be reached at some point while the track
  /// playing played.
  bool _lostTouch = false;

  /// Whether the last track in the queue was heard to its end, or nearly.
  bool _reachedEnd = false;

  /// How near its end a track is heard to have reached it.
  static const _endsWithin = Duration(seconds: 2);

  /// Forgets where playback waits, and what led there.
  void _stopWaiting() {
    _heldAt = null;
    _playOnReturn = false;
    _troubled = null;
    _cut = null;
    if (_local.waiting) _local = _local.copyWith(waiting: false);
  }

  /// Has the engine play the track at [index]: from where its audio is
  /// now, opening the queue again there if that changed since the engine
  /// was given it.
  Future<void> _steer(int index) async {
    _stopWaiting();
    _steered = true;
    final item = _local.queue.elementAtOrNull(index);
    if (item != null && _outOfDate(item)) {
      await _openAt(index, play: true);
      return;
    }
    await _orHeldBack(() => _engine.jump(index));
  }

  /// Has the engine play the queue from the track at [index], [at] that far
  /// into it, or wait there unless [play], each track from where its audio
  /// is now.
  Future<void> _openAt(
    int index, {
    Duration at = Duration.zero,
    required bool play,
  }) async {
    final queue = _local.queue;
    await _orHeldBack(
      () => _engine.open(
        [for (final item in queue) _give(item)],
        startAt: index,
        headers: ref.read(serverApiProvider).authHeaders,
        stored: _storedOf(queue),
        at: at,
        play: play,
      ),
    );
    final repeat = _local.repeat;
    if (repeat != Repeat.off) await _engine.setRepeat(repeat);
  }

  /// The place in [queue] of the first track at or after [from] that this
  /// device has, going round to the start if [wrap]; `null` if none.
  int? _onDeviceFrom(List<QueueItem> queue, int from, {bool wrap = false}) {
    for (var step = 0; step < queue.length; step++) {
      final at = from + step;
      if (at >= queue.length && !wrap) return null;
      final index = at % queue.length;
      if (_onDevice(queue[index])) return index;
    }
    return null;
  }

  /// The place in [queue] of the last track at or before [from] that this
  /// device has; `null` if none.
  int? _onDeviceBefore(List<QueueItem> queue, int from) {
    for (var index = from; index >= 0; index--) {
      if (_onDevice(queue[index])) return index;
    }
    return null;
  }

  /// Goes on without the server from where playback stopped needing it:
  /// the track at [index], [at] that far into it, or where the track before
  /// it was cut off, if that was just now.
  ///
  /// That track plays on from there if it is on this device after all, as
  /// one kept while it streamed, and otherwise the next track that is plays,
  /// if [play]. With none, playback waits where it stopped. Should the
  /// server be back already, it plays on from there.
  Future<void> _carryOn({
    required int index,
    required Duration at,
    bool play = true,
  }) async {
    final queue = _local.queue;
    if (index < 0 || index >= queue.length) return;
    var stop = (index: index, at: at);
    if (_cut case final cut?
        when cut.index == index - 1 && at == Duration.zero) {
      stop = cut;
    }
    _troubled = null;
    _cut = null;
    if (ref.read(onlineProvider) || _onDevice(queue[stop.index])) {
      await _reopen(stop.index, stop.at, play: play);
      return;
    }
    final next = play
        ? _onDeviceFrom(
            queue,
            stop.index + 1,
            wrap: _local.repeat == Repeat.all,
          )
        : null;
    if (next != null && next != stop.index) {
      _local = _local.copyWith(clearError: true);
      await _steer(next);
      return;
    }
    final local = _local;
    _heldAt = stop.at;
    _playOnReturn = play;
    _position = stop.at;
    _local = local.copyWith(
      index: stop.index,
      duration: stop.index == local.index ? null : Duration.zero,
      waiting: true,
      clearError: true,
    );
    await _engine.pause();
  }

  /// Plays the queue again from the track at [index], [at] that far into
  /// it, or waits there unless [play]: where the engine is is not known.
  Future<void> _reopen(int index, Duration at, {required bool play}) async {
    final queue = _local.queue;
    if (index < 0 || index >= queue.length) return;
    _stopWaiting();
    _position = at;
    _local = _local.copyWith(
      index: index,
      duration: index == _local.index ? null : Duration.zero,
      clearError: true,
    );
    await _level();
    await _openAt(index, at: at, play: play);
  }

  /// The server cannot be reached now. A track that failed for want of it
  /// is passed over for what this device has; one still playing plays out
  /// what the engine has of it first.
  void _serverGone() {
    _lostTouch = true;
    if (_buffering) _watchStarving();
    final local = _local;
    final current = local.current;
    if (current == null || _heldAt != null || _onDevice(current)) return;
    if (_troubled == local.index ||
        (local.error != null && _errorIndex == local.index)) {
      unawaited(_carryOn(index: local.index, at: _position));
    }
  }

  /// Whether the engine has stopped to wait for more of what plays.
  bool _buffering = false;

  /// Goes off once what plays has waited [_starvedAfter] without the
  /// server: see [_watchStarving].
  Timer? _starving;

  /// How long a song from the server may wait for more of it, without the
  /// server, before playback goes on without it.
  static const _starvedAfter = Duration(seconds: 2);

  void _onBuffering(bool buffering) {
    _buffering = buffering;
    _starving?.cancel();
    _starving = null;
    if (buffering && !ref.read(onlineProvider)) _watchStarving();
  }

  /// Without the server, a song from it whose every byte the engine had has
  /// played waits for more, which does not come: libmpv asks again and
  /// again, for minutes, rather than end it. A moment on, playback carries
  /// on without the server from where it stopped.
  void _watchStarving() {
    _starving?.cancel();
    _starving = Timer(_starvedAfter, () {
      _starving = null;
      if (!ref.mounted ||
          !_buffering ||
          _heldAt != null ||
          ref.read(onlineProvider)) {
        return;
      }
      final local = _local;
      final current = local.current;
      if (current == null || !local.playing) return;
      final address = _addressOf(current);
      if (!address.isScheme('http') && !address.isScheme('https')) return;
      unawaited(_carryOn(index: local.index, at: _position));
    });
  }

  /// The server is back: what waited for it goes on, and so does what could
  /// not be asked of it, such as a station's next songs.
  Future<void> _serverBack() async {
    final held = _heldAt;
    if (held != null) await _reopen(_local.index, held, play: _playOnReturn);
    if (!ref.mounted) return;
    _keepGoing();
  }

  /// Tells the [SongCache] what [local] plays now and next.
  void _keepAhead(PlaybackState local) {
    final current = local.current;
    ref
        .read(songCacheProvider.notifier)
        .follow(
          playing: current == null || current.isUpcoming ? null : current.track,
          next: [
            for (final item in local.upNext.take(SongCache.ahead))
              if (!item.isUpcoming) item.track,
          ],
        );
  }

  /// Whether [item] was given to the engine to play from somewhere other
  /// than where its audio is now: downloaded or kept on this device since,
  /// replaced there by better audio, or no longer there.
  bool _outOfDate(QueueItem item) {
    final given = _given[item];
    return given != null && given != _urlOf(item);
  }

  /// Whether [_useWhereAudioIsNow] is at work, and whether it is to go
  /// through the queue again once done.
  bool _moving = false;
  bool _moveAgain = false;

  /// Has the engine play what is up next from where its audio is now,
  /// where that changed since it was queued: from this device once
  /// downloaded or kept there, and from the server once no longer there.
  /// The track playing carries on as it is, and those before it are put
  /// right when they are gone back to (see [_steer]): changing the engine's
  /// queue before what plays would move what plays along in it.
  ///
  /// One pass at a time, as each takes turns with the engine.
  Future<void> _useWhereAudioIsNow() async {
    if (_moving) {
      _moveAgain = true;
      return;
    }
    _moving = true;
    try {
      do {
        _moveAgain = false;
        final local = _local;
        final headers = ref.read(serverApiProvider).authHeaders;
        for (var index = local.index + 1; index < local.queue.length; index++) {
          final item = local.queue[index];
          if (!_outOfDate(item)) continue;
          // The queue, or where it is in it, may have changed meanwhile.
          if (!identical(_local.queue, local.queue) ||
              _local.index != local.index) {
            break;
          }
          await _engine.replace(
            index,
            _give(item),
            headers: headers,
            stored: _storedOnServer(item),
          );
        }
      } while (_moveAgain && ref.mounted);
    } finally {
      _moving = false;
    }
  }

  // --- This device's own state --------------------------------------------

  PlaybackState get _local => state;

  set _local(PlaybackState local) {
    final before = _local;
    final now = local.current;
    // When each song began to play here, for what played to say how long
    // ago: kept on the song itself, so a song gone from the queue takes it
    // with it.
    if (now != null && !identical(now, _local.current)) {
      _beganAt[now] = ref.read(clockProvider)();
    }
    state = local;
    if (!identical(before.queue, local.queue) ||
        before.repeat != local.repeat) {
      _keepGoingSoon();
    }
  }

  /// Whether [_keepGoing] is to run once what is changing the queue now is
  /// done.
  bool _keepGoingQueued = false;

  void _keepGoingSoon() {
    if (_keepGoingQueued) return;
    _keepGoingQueued = true;
    scheduleMicrotask(() {
      _keepGoingQueued = false;
      _keepGoing(autoplayOnly: true);
    });
  }

  final _beganAt = Expando<DateTime>('began at');

  /// When [item] last began to play on this device, while the app has
  /// run; `null` for a song another device played, or one not played yet.
  DateTime? beganAt(QueueItem item) => _beganAt[item];

  /// How far into its track this device's own playback is.
  Duration get position => _position;

  /// Whether [snapshot]'s queue, what another device hands over, can be
  /// played here, to [play] now or to wait.
  Future<bool> canPlaySnapshot(
    PlayerSnapshot snapshot, {
    required bool play,
  }) async {
    final wanted = snapshot.current;
    if (wanted == null) return false;
    if (!ref.read(onlineProvider)) {
      // All of it goes back as it was, to play once the server is: there
      // need only be something to play now, if it is to play now.
      if (play && _onDeviceFrom(snapshot.queue, snapshot.index) == null) {
        return false;
      }
    } else if (!canPlay()(wanted)) {
      // It may stream, which an app just opened may not know of yet.
      await _learnWhetherTheServerStreams();
      if (!ref.mounted || !canPlay()(wanted)) return false;
    }
    return true;
  }

  /// Plays [snapshot]'s queue here from where it was, or waits there unless
  /// [play]: what another device hands over, [startedBy] it if it asked for
  /// that itself. See [canPlaySnapshot] first.
  Future<void> playSnapshot(
    PlayerSnapshot snapshot, {
    required bool play,
    String? startedBy,
  }) async {
    _local = _local.copyWith(repeat: snapshot.repeat);
    await playList(
      snapshot.queue,
      startAt: snapshot.index,
      radio: snapshot.radio,
      at: snapshot.position,
      play: play,
      startedBy: startedBy,
    );
    if (!ref.mounted) return;
    if (snapshot.shuffled && !_local.shuffled) {
      // Already in its random order; putting it back in order keeps it.
      _unshuffled = [..._local.upNext];
      _local = _local.copyWith(shuffled: true);
    }
  }

  /// Has the engine play the current track at the loudness chosen in
  /// settings, if it is not already.
  ///
  /// The engine moves on to the next track by itself and says so a moment
  /// later, so the first instant of a track can play at the previous track's
  /// level.
  Future<void> _level() async {
    final current = _local.current;
    if (current == null) return;
    final gain = ref
        .read(levelingProvider)
        .gainFor(_renditionOf(current.track));
    if (gain == _gain) return;
    _gain = gain;
    try {
      await _engine.setGain(gain);
    } on Object catch (error, stackTrace) {
      log(
        'Could not set the playback gain',
        name: 'modulo.playback',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Begins a listen to the current song, telling what became of the one
  /// before.
  void _startListening() {
    _recorder.begin();
    _reachedEnd = false;
    _lostTouch = false;
  }

  /// Notes a new position. Time that passed while playing counts as heard;
  /// a jump, from seeking, does not.
  void _heard(Duration position) {
    // Waiting for the server, it is where it stopped, whatever the engine
    // has.
    if (_heldAt != null) return;
    final local = _local;
    final length = local.duration > Duration.zero
        ? local.duration
        : local.current?.track.duration;
    if (local.index == local.queue.length - 1 &&
        length != null &&
        length - position <= _endsWithin) {
      _reachedEnd = true;
    }
    // A failure is over once another track plays.
    if (local.error != null &&
        local.index != _errorIndex &&
        local.playing &&
        position > Duration.zero) {
      _local = local.copyWith(clearError: true);
    }
    final step = position - _position;
    // The same song again from its start is another listen.
    if (local.playing &&
        _recorder.startedOver(
          from: _position,
          to: position,
          seeking: _seeking,
        )) {
      _startListening();
    }
    _position = position;
    _keepGoingNearTheEnd(position);
    _skipSilence(position);
    if (!local.playing || step <= Duration.zero) return;
    if (step > const Duration(seconds: 2)) return;
    final current = local.current;
    if (current == null) return;
    _recorder.heard(
      current,
      step: step,
      position: position,
      length: local.duration > Duration.zero
          ? local.duration
          : current.track.duration,
    );
  }

  // --- Silences ---------------------------------------------------------------

  /// The silences of the songs around what plays here, while they are to
  /// be skipped.
  SongSilences? _silences;

  /// The silence last skipped, and when: not again while the engine is on
  /// its way past it.
  ({QueueItem item, Duration to, DateTime at})? _skipped;

  /// Which levels go with [item] as this device plays it: those of the
  /// audio saved here where it plays from that, and otherwise of what the
  /// server streams.
  LevelsKey _levelsOf(QueueItem item) => (
    track: item.track.id,
    rendition: ref.read(downloadsProvider).renditionFor(item.track.id),
  );

  /// With silences skipped ([skipSilencesProvider]): in the one a song
  /// starts or ends with, this device's playback goes on from the end of it. The silences of what plays, and
  /// of what plays next so that it can start past its own, are found out
  /// as they are needed.
  void _skipSilence(Duration position) {
    final silences = _silences;
    final local = _local;
    final current = local.current;
    if (silences == null || current == null || current.isUpcoming) return;
    if (!local.playing || !ref.read(skipSilencesProvider)) return;
    // Listening to a listen party, it keeps to the host's time, silences
    // and all.
    if (_following) return;
    final key = _levelsOf(current);
    final next = local.index + 1 < local.queue.length
        ? local.queue[local.index + 1]
        : null;
    final nextKey = next == null || next.isUpcoming ? null : _levelsOf(next);
    final known = silences.of(key);
    if (known == null || (nextKey != null && silences.of(nextKey) == null)) {
      silences.want([key, ?nextKey]);
    }
    if (known == null) return;
    final to = pastSilence(known, position);
    if (to == null) return;
    final now = ref.read(clockProvider)();
    if (_skipped case final skipped?
        when identical(skipped.item, current) &&
            skipped.to == to &&
            now.difference(skipped.at) < const Duration(seconds: 2)) {
      return;
    }
    _skipped = (item: current, to: to, at: now);
    unawaited(seek(to));
  }

  /// Once per song, near its end, makes sure something follows it: the
  /// engine says nothing when the last song starts if it was the first.
  void _keepGoingNearTheEnd(Duration position) {
    final current = _local.current;
    if (current == null || identical(_keptGoingFor, current)) return;
    final length = _local.duration > Duration.zero
        ? _local.duration
        : current.track.duration;
    if (length == null || length - position > _nearTheEnd) return;
    // Nothing can be asked for without the server: it is once it is back.
    if (!ref.read(onlineProvider)) return;
    _keptGoingFor = current;
    _keepGoing();
  }

  /// The rendition that plays for [track]: see [renditionPlayedFor].
  Rendition? _renditionOf(Track track) => renditionPlayedFor(ref, track);

  /// The system would not let it play: says so, and pauses.
  Future<void> refused() async {
    // Said first: whoever is waiting to hear that it plays hears why not.
    _errorIndex = _local.index;
    _local = _local.copyWith(error: Refused.message);
    await _engine.pause();
  }

  /// Whether this device listens to a listen party.
  bool get _following => ref.read(partyProvider).following;
}
