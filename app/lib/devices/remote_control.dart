import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_commands.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/queue_window.dart';
import 'package:modulo/playback/local_player.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/player.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/system/precise_clock.dart';

/// The other device the app controls, if it controls one, as it is shown:
/// as it last said it was, with what was asked of it since as it will most
/// likely turn out. `null` while the app controls this device.
final remoteControlProvider = NotifierProvider<RemoteControl, RemoteDevice?>(
  RemoteControl.new,
);

/// Controls another device: what is done to the player is asked of it, and
/// shown at once as it will most likely turn out, until its own word
/// replaces that. What is meant for it is never done here instead, even
/// while it is out of touch.
class RemoteControl extends Notifier<RemoteDevice?> implements Player {
  @override
  RemoteDevice? build() {
    // A command refused there, or that could not reach it, undoes what was
    // shown of it; one that went unanswered, only its own device's.
    final failures = ref.read(deviceCommandsProvider).failures.listen((
      failure,
    ) {
      if (!failure.unanswered || state?.id == failure.device) undoGuess();
    });
    ref.onDispose(() {
      _guessing?.cancel();
      unawaited(failures.cancel());
    });
    return null;
  }

  /// What the device controlled last said of itself.
  RemoteDevice? _reported;

  /// What was asked of it since, shown as it will most likely turn out.
  _Guess? _guessed;
  Timer? _guessing;

  /// How long a guess stands in for the device's own word. What it says
  /// meanwhile may be from before it was asked: shown, it would flick the
  /// controls back.
  static const guessHolds = Duration(seconds: 2);

  /// What the device controlled plays, as it is shown.
  PlaybackState get _shown => mirrorOf(state!);

  /// [device]'s playback as the player shows it, [here] being this
  /// device's own.
  static PlaybackState mirrorOf(RemoteDevice device, [PlaybackState? here]) {
    final played = device.state ?? const PlayerSnapshot();
    return PlaybackState(
      queue: played.queue,
      index: played.index,
      playing: device.playing,
      duration: played.length,
      error: played.error,
      repeat: played.repeat,
      shuffled: played.shuffled,
      radio: played.radio,
      remote: device,
      here: here,
    );
  }

  /// Controls [device] from now on, as it last said it was.
  void control(RemoteDevice device) {
    _forgetGuess();
    _reported = device;
    state = device;
  }

  /// Takes in what the device controlled now says it plays.
  void mirror(RemoteDevice device) {
    if (state?.id != device.id) return;
    _reported = device;
    _showRemote();
  }

  /// Shows the device controlled as it last said it was, what was asked of
  /// it since having come to nothing.
  void undoGuess() {
    if (_guessed == null) return;
    _forgetGuess();
    _showRemote();
  }

  /// Shows the volume asked of the device controlled at once.
  void guessVolume(double level) => _guess(volume: level);

  /// Controls no other device from now on.
  void release() {
    if (state == null) return;
    _forgetGuess();
    _reported = null;
    state = null;
  }

  void _showRemote() {
    final reported = _reported;
    if (reported == null || state == null) return;
    state = _guessed?.appliedTo(reported) ?? reported;
  }

  /// Sends [action] to the device controlled.
  void _ask(String action, [Json arguments = const {}]) =>
      ref.read(deviceCommandsProvider).askIfInTouch(state!, action, arguments);

  /// For commands that name a place in the other device's queue: its count
  /// of changes to it, and the track that is there, by which it can still
  /// tell the place once the count has moved on.
  Json _place(QueueItem item) => {
    'queue_version': state?.state?.queueVersion ?? 0,
    'track': item.track.id,
  };

  /// Shows a change asked of the other device at once, as it most likely
  /// turns out, until its own word replaces it. [sameTrack] is that the
  /// track playing only changed its place.
  void _guess({
    List<QueueItem>? queue,
    int? index,
    Duration? position,
    bool? playing,
    Repeat? repeat,
    bool? shuffled,
    double? volume,
    bool sameTrack = false,
  }) {
    final remote = state;
    if (remote == null || !remote.online) return;
    final now = ref.read(clockProvider)();
    // Playing or not changes how it moves on from where it is.
    final moved = position ?? (playing == null ? null : remote.positionAt(now));
    _guessed = (_guessed ?? const _Guess()).and(
      _Guess(
        queue: queue,
        index: index,
        position: moved,
        at: moved == null ? null : now,
        playing: playing,
        repeat: repeat,
        shuffled: shuffled,
        volume: volume,
        otherTrack:
            !sameTrack &&
            (queue != null && index != null ||
                index != null && index != _shown.index),
      ),
    );
    _guessing?.cancel();
    _guessing = Timer(guessHolds, undoGuess);
    _showRemote();
  }

  void _forgetGuess() {
    _guessing?.cancel();
    _guessing = null;
    _guessed = null;
  }

  // --- What the player asks of it ---------------------------------------------

  @override
  Future<void> playList(
    List<QueueItem> items, {
    required int startAt,
    RadioStation? radio,
    Duration at = Duration.zero,
    bool play = true,
  }) async {
    if (startAt < 0 || startAt >= items.length) return;
    final asked = QueueWindow.fit(
      PlayerSnapshot(
        queue: items,
        index: startAt,
        position: at,
        playing: play,
        repeat: _shown.repeat,
        radio: radio,
      ),
    );
    _ask('play', asked.toJson());
    _guess(
      queue: asked.queue,
      index: asked.index,
      position: at,
      playing: play,
      shuffled: false,
    );
  }

  @override
  Future<int> enqueue(
    List<QueueItem> items, {
    required bool next,
    int? at,
  }) async {
    if (items.isEmpty) return 0;
    final asked = ref.read(deviceCommandsProvider).askIfInTouch(
      state!,
      'enqueue',
      {
        'items': [for (final item in items) queueItemToJson(item)],
        'next': next,
        'at': ?at,
      },
    );
    return asked ? items.length : 0;
  }

  @override
  Future<void> append(List<QueueItem> items) async {
    if (items.isEmpty || _shown.queue.isEmpty) return;
    _ask('enqueue', {
      'items': [for (final item in items) queueItemToJson(item)],
      'next': false,
    });
  }

  @override
  Future<void> moveInQueue(int from, int to) async {
    final shown = _shown;
    final length = shown.queue.length;
    if (from == to || from < 0 || to < 0 || from >= length || to >= length) {
      return;
    }
    final current = shown.current;
    final queue = [...shown.queue];
    final moved = queue.removeAt(from);
    queue.insert(to, moved);
    final index = queue.indexWhere((item) => identical(item, current));
    // Not `from` and `to`, which a command already has: the devices it is
    // from and to.
    _ask('move', {'from_index': from, 'to_index': to, ..._place(moved)});
    // The other device's own word follows, and replaces this.
    _guess(queue: queue, index: index, sameTrack: true);
  }

  @override
  Future<void> removeFromQueue(int index) async {
    final shown = _shown;
    if (index == shown.index || index < 0 || index >= shown.queue.length) {
      return;
    }
    final removed = shown.queue[index];
    final queue = [...shown.queue]..removeAt(index);
    final playing = index < shown.index ? shown.index - 1 : shown.index;
    _ask('remove', {'index': index, ..._place(removed)});
    _guess(queue: queue, index: playing, sameTrack: true);
  }

  @override
  Future<void> clearUpNext({bool autoplayToo = false}) async {
    final shown = _shown;
    _ask('clear_up_next', {if (autoplayToo) 'autoplay': false});
    _guess(queue: shown.queue.take(shown.index + 1).toList());
  }

  @override
  Future<void> jumpTo(int index) async {
    final shown = _shown;
    if (index < 0 || index >= shown.queue.length) return;
    _ask('jump', {'index': index, ..._place(shown.queue[index])});
    _guess(index: index, position: Duration.zero, playing: true);
  }

  @override
  Future<void> toggleShuffle() async {
    final shuffled = _shown.shuffled;
    _ask('shuffle', {'on': !shuffled});
    _guess(shuffled: !shuffled);
  }

  @override
  Future<void> setRepeat(Repeat repeat) async {
    _ask('repeat', {'mode': repeat.name});
    _guess(repeat: repeat);
  }

  @override
  Future<void> startRadio(
    RadioSeed seed, {
    required String title,
    QueueItem? first,
  }) async {
    final station = RadioStation(seed: seed, title: title);
    _ask('start_radio', {
      'station': station.toJson(),
      if (first != null) 'first': queueItemToJson(first),
    });
  }

  @override
  Future<void> stopRadio({bool dropSongs = false}) async =>
      _ask('stop_radio', {if (dropSongs) 'drop': true});

  @override
  Future<void> pause() async {
    _ask('pause');
    _guess(playing: false);
  }

  @override
  Future<void> resume() async {
    _ask('resume');
    _guess(playing: true);
  }

  @override
  Future<void> next() async {
    final shown = _shown;
    _ask('next');
    if (shown.hasNext) {
      _guess(
        index: (shown.index + 1) % shown.queue.length,
        position: Duration.zero,
      );
    }
  }

  @override
  Future<void> previous() async {
    final shown = _shown;
    final position = state!.positionAt(ref.read(clockProvider)());
    final restarts =
        position > LocalPlayer.restartThreshold || !shown.hasPrevious;
    _ask('previous');
    _guess(index: restarts ? null : shown.index - 1, position: Duration.zero);
  }

  @override
  Future<void> stepBack() async {
    final shown = _shown;
    if (!shown.hasPrevious) return;
    final index = shown.index - 1;
    _ask('jump', {'index': index, ..._place(shown.queue[index])});
    _guess(index: index, position: Duration.zero, playing: true);
  }

  @override
  Future<void> seek(Duration position) async {
    _ask('seek', {'position_ms': position.inMilliseconds});
    _guess(position: position);
  }
}

/// What was asked of the device controlled, as it most likely turns out.
class _Guess {
  const _Guess({
    this.queue,
    this.index,
    this.position,
    this.at,
    this.playing,
    this.repeat,
    this.shuffled,
    this.volume,
    this.otherTrack = false,
  });

  final List<QueueItem>? queue;
  final int? index;
  final Duration? position;

  /// When it was to be at [position].
  final DateTime? at;
  final bool? playing;
  final Repeat? repeat;
  final bool? shuffled;
  final double? volume;

  /// Whether it goes on to another track, whose length is its own and to
  /// which no failure of the last belongs.
  final bool otherTrack;

  /// This, and then [later].
  _Guess and(_Guess later) => _Guess(
    queue: later.queue ?? queue,
    index: later.index ?? index,
    position: later.position ?? position,
    at: later.at ?? at,
    playing: later.playing ?? playing,
    repeat: later.repeat ?? repeat,
    shuffled: later.shuffled ?? shuffled,
    volume: later.volume ?? volume,
    otherTrack: later.otherTrack || otherTrack,
  );

  RemoteDevice appliedTo(RemoteDevice device) {
    final said = device.state ?? const PlayerSnapshot();
    return device.withState(
      said.copyWith(
        queue: queue,
        index: index,
        position: position,
        duration: otherTrack ? Duration.zero : null,
        playing: playing,
        repeat: repeat,
        shuffled: shuffled,
        volume: volume,
        clearError: otherTrack || (playing ?? false),
      ),
      heardAt: at ?? device.heardAt,
    );
  }
}
