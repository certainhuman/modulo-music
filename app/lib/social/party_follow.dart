import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/playback/local_player.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/social/in_step.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/system/precise_clock.dart';

/// Has this device play what a party's host plays, in step: the same queue,
/// the same track, the same moment of it, playing or paused alike.
///
/// It checks whenever the host says what it plays, and every [stepEvery]
/// while it plays. Where the host's word on when it was where it was is
/// exact, and this device's engine can tell where its own sound is, it
/// keeps to within a millisecond or so of the host (see [InStep]), or a
/// few in a web browser; otherwise it seeks when it has drifted further
/// than [drift].
class PartyFollower {
  PartyFollower(this._ref);

  final Ref _ref;

  /// How far from the host this device may drift before it seeks, where it
  /// can't tell exactly where its sound is.
  static const drift = Duration(seconds: 1);

  /// How often it checks while the host plays.
  static const stepEvery = Duration(milliseconds: 250);

  /// How near the end of the host's track this device may already be on
  /// the next one: it got there first.
  static const aheadAtEnd = Duration(seconds: 3);

  /// Near the end of the host's track, it is left to play on to the next
  /// by itself, as the host does, rather than be put in step.
  static const leftAtEnd = Duration(seconds: 1);

  /// How long a change to the queue asked of the host, and made here
  /// already, is waited for before this device's queue is the host's again.
  static const answerWithin = Duration(seconds: 3);

  /// The host's words on where it was agree, one with the next, within
  /// this when they are exact. An app's from before can be a tenth of a
  /// second out either way, and is only roughly kept to.
  static const agreeWithin = Duration(milliseconds: 3);

  Timer? _ticking;
  bool _aligning = false;
  bool _again = false;

  /// The host's count of changes to its queue as this device asked it to
  /// change it, and until when that is waited for; see [asked].
  int? _askedOf;
  DateTime? _askedUntil;
  Timer? _waiting;

  /// The host's last word on where it was, and how many of its words in a
  /// row have agreed with the one before.
  ({int index, Duration position, DateTime at})? _lastWord;
  int _agreeing = 0;

  InStep? _made;

  InStep get _inStep => _made ??= InStep(
    engine: _ref.read(playbackEngineProvider),
    clock: _ref.read(clockProvider),
    seek: (to) => _own.seek(to),
    play: () => _own.resume(),
  );

  /// This device asked the host to change the queue, and made the change
  /// itself: until the host's queue changes, or [answerWithin] passes, its
  /// queue is not put back as the host's was. Should the host not make it,
  /// its queue is then this device's again.
  void asked() {
    final host = _party.party?.host;
    if (host == null) return;
    _askedOf = host.state?.queueVersion;
    _askedUntil = _ref.read(clockProvider)().add(answerWithin);
    _waiting?.cancel();
    _waiting = Timer(answerWithin, check);
  }

  PlaybackController get _controller => _ref.read(playbackProvider.notifier);

  /// This device's own playback, whichever device the app controls.
  LocalPlayer get _own => _ref.read(localPlayerProvider.notifier);

  PartyState get _party => _ref.read(partyProvider);

  /// Whether there is a host to keep in step with: not while sitting out,
  /// nor while out of touch, when what was last heard of the host would
  /// soon be wrong. This device then plays on by itself.
  static bool _keepsUp(PartyState party) =>
      party.following && !party.sittingOut && !party.outOfTouch;

  /// Checks now, and goes on checking while the host plays.
  void check() {
    final party = _party;
    if (!_keepsUp(party)) {
      stop();
      return;
    }
    if (party.party!.host.playing) {
      _ticking ??= Timer.periodic(stepEvery, (_) => check());
    } else {
      _ticking?.cancel();
      _ticking = null;
    }
    unawaited(_align());
  }

  void stop() {
    _ticking?.cancel();
    _ticking = null;
    _waiting?.cancel();
    _waiting = null;
    _askedUntil = null;
    _lastWord = null;
    _agreeing = 0;
    // At its own pace again.
    final inStep = _made;
    if (inStep != null && _ref.mounted) unawaited(inStep.stop());
  }

  /// Where the host is in its track at [now].
  static Duration hostPosition(RemoteDevice host, DateTime now) =>
      host.positionAt(now);

  /// Whether the host's word on where it was is to be kept to exactly: it
  /// says it is, or its words have agreed closely, as an app's that lines
  /// up its sound does when the server passes on less than it says.
  bool _exact(RemoteDevice host) => host.exact || _agreeing >= 2;

  /// Takes in the host's word on where it was, if it is a new one.
  void _judge(RemoteDevice host) {
    final state = host.state;
    if (state == null || !host.playing) {
      _lastWord = null;
      _agreeing = 0;
      return;
    }
    final word = (
      index: state.index,
      position: state.position,
      at: host.heardAt,
    );
    final last = _lastWord;
    if (last == word) return;
    _lastWord = word;
    if (last == null || last.index != word.index) {
      _agreeing = 0;
      return;
    }
    final apart = (word.position - last.position) - word.at.difference(last.at);
    _agreeing = apart.abs() <= agreeWithin ? _agreeing + 1 : 0;
    // As from a rough word to an exact one: landed by the one before, it
    // may land by this one.
    if (apart.abs() > InStep.reaimBeyond) _inStep.wordMoved();
  }

  Future<void> _align() async {
    if (_aligning) {
      _again = true;
      return;
    }
    _aligning = true;
    try {
      do {
        _again = false;
        await _alignOnce();
      } while (_again && _ref.mounted);
    } finally {
      _aligning = false;
    }
  }

  Future<void> _alignOnce() async {
    final party = _party;
    final host = party.party?.host;
    if (!_keepsUp(party) || host == null) return;
    final controller = _controller;
    final own = _own;
    final snapshot = host.state;
    final wanted = snapshot?.current;
    final local = controller.localState;
    if (snapshot == null || wanted == null) {
      await _inStep.stop();
      if (local.playing) await own.pause();
      return;
    }
    _judge(host);
    final clock = _ref.read(clockProvider);
    final now = clock();
    var at = hostPosition(host, now);
    Duration hostAt(DateTime when) => hostPosition(host, when);

    final until = _askedUntil;
    final waiting =
        until != null &&
        now.isBefore(until) &&
        snapshot.queueVersion == _askedOf &&
        local.current?.track.id == wanted.track.id;
    if (!waiting) _askedUntil = null;
    final sameQueue = _sameTracks(local.queue, snapshot.queue);
    if (waiting) {
      // Changed here already, and asked of the host, which has yet to say.
    } else if (sameQueue && local.index == snapshot.index) {
      // As it should be.
    } else if (sameQueue &&
        local.index == snapshot.index + 1 &&
        host.playing &&
        snapshot.length > Duration.zero &&
        snapshot.length - at < aheadAtEnd) {
      // On to the next track a moment before the host said it was.
      return;
    } else if (sameQueue &&
        local.index + 1 == snapshot.index &&
        host.playing &&
        local.playing &&
        local.duration > Duration.zero &&
        local.duration - controller.localPosition < leftAtEnd &&
        at < aheadAtEnd) {
      // The host has gone on to the next track a moment before this one:
      // it does too, by itself, in a moment.
      return;
    } else if (sameQueue) {
      _inStep.changed();
      await own.jumpTo(snapshot.index, askedElsewhere: true);
    } else if (local.index == snapshot.index &&
        local.current?.track.id == wanted.track.id &&
        await controller.adoptUpNext(snapshot.queue, snapshot.index)) {
      // What comes next changed; what plays plays on.
    } else {
      _inStep.changed();
      // Not the radio: what it adds comes from the host. Opened paused
      // where the host is, it starts in step below, once it is ready.
      final played = await controller.playSnapshot(
        PlayerSnapshot(
          queue: snapshot.queue,
          index: snapshot.index,
          position: at > Duration.zero ? at : const Duration(milliseconds: 1),
          repeat: snapshot.repeat,
        ),
      );
      if (!played) return;
      at = hostPosition(host, clock());
    }
    if (!_ref.mounted) return;
    if (controller.localState.repeat != snapshot.repeat) {
      await own.setRepeat(snapshot.repeat);
    }
    final playing = controller.localState.playing;
    if (host.playing && !playing) {
      await _inStep.start(hostAt);
      return;
    }
    if (!host.playing) {
      await _inStep.stop();
      if (playing) await own.pause();
      final off = controller.localPosition - at;
      if (off.abs() > drift) await own.seek(at);
      return;
    }
    // Both play. Near the end of its track, each goes on to the next by
    // itself; on another track meanwhile, the next check puts it right.
    if (controller.localState.index != snapshot.index ||
        snapshot.length > Duration.zero && snapshot.length - at < leftAtEnd) {
      return;
    }
    final off = await _inStep.step(hostAt, exact: _exact(host));
    if (off != null || !_ref.mounted) return;
    // It can't tell exactly where its sound is, or not yet: by where the
    // engine last said it was.
    at = hostPosition(host, clock());
    if ((controller.localPosition - at).abs() > drift) {
      await own.seek(at);
    }
  }

  /// Whether [a] and [b] are the same tracks in the same order.
  static bool _sameTracks(List<QueueItem> a, List<QueueItem> b) {
    if (a.length != b.length) return false;
    for (var index = 0; index < a.length; index++) {
      if (a[index].track.id != b[index].track.id) return false;
    }
    return true;
  }
}

/// Keeps this device in step with a party's host while it listens: checked
/// as the party changes (see [PlaybackSync]), and told by
/// [PartyNotifier.askHost] of changes to the queue asked of the host.
final partyFollowerProvider = Provider<PartyFollower>((ref) {
  final follower = PartyFollower(ref);
  ref.onDispose(follower.stop);
  return follower;
});
