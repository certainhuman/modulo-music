import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/social/party.dart';

/// Has this device play what a party's host plays, in step: the same queue,
/// the same track, as far in, playing or paused alike.
///
/// It checks whenever the host says what it plays, and every [checkEvery]
/// while it plays, and seeks when this device has drifted further than
/// [drift] from where the host is.
class PartyFollower {
  PartyFollower(this._ref);

  final Ref _ref;

  /// How far from the host this device may drift before it seeks.
  static const drift = Duration(seconds: 1);

  /// How often it checks while the host plays.
  static const checkEvery = Duration(seconds: 2);

  /// How near the end of the host's track this device may already be on
  /// the next one: it got there first.
  static const aheadAtEnd = Duration(seconds: 3);

  Timer? _ticking;
  bool _aligning = false;
  bool _again = false;

  PlaybackController get _controller => _ref.read(playbackProvider.notifier);

  PartyState get _party => _ref.read(partyProvider);

  /// Checks now, and goes on checking while the host plays.
  void check() {
    final party = _party;
    if (!party.following || party.sittingOut) {
      stop();
      return;
    }
    if (party.party!.host.playing) {
      _ticking ??= Timer.periodic(checkEvery, (_) => check());
    } else {
      _ticking?.cancel();
      _ticking = null;
    }
    unawaited(_align());
  }

  void stop() {
    _ticking?.cancel();
    _ticking = null;
  }

  /// Where the host is in its track at [now].
  static Duration hostPosition(RemoteDevice host, DateTime now) =>
      host.positionAt(now);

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
    if (!party.following || party.sittingOut || host == null) return;
    final controller = _controller;
    final snapshot = host.state;
    final wanted = snapshot?.current;
    final local = controller.localState;
    if (snapshot == null || wanted == null) {
      if (local.playing) await controller.pause(here: true);
      return;
    }
    final now = _ref.read(clockProvider)();
    var at = hostPosition(host, now);

    final sameQueue = _sameTracks(local.queue, snapshot.queue);
    if (sameQueue && local.index == snapshot.index) {
      // As it should be.
    } else if (sameQueue &&
        local.index == snapshot.index + 1 &&
        host.playing &&
        snapshot.length > Duration.zero &&
        snapshot.length - at < aheadAtEnd) {
      // On to the next track a moment before the host said it was.
      return;
    } else if (sameQueue) {
      await controller.jumpTo(snapshot.index, here: true);
    } else if (local.index == snapshot.index &&
        local.current?.track.id == wanted.track.id &&
        await controller.adoptUpNext(snapshot.queue, snapshot.index)) {
      // What comes next changed; what plays plays on.
    } else {
      // Not the radio: what it adds comes from the host.
      final played = await controller.playSnapshot(
        PlayerSnapshot(
          queue: snapshot.queue,
          index: snapshot.index,
          position: at,
          playing: host.playing,
          repeat: snapshot.repeat,
        ),
      );
      if (!played) return;
      at = hostPosition(host, _ref.read(clockProvider)());
    }
    if (!_ref.mounted) return;
    if (controller.localState.repeat != snapshot.repeat) {
      await controller.setRepeat(snapshot.repeat, here: true);
    }
    final playing = controller.localState.playing;
    if (host.playing && !playing) {
      await controller.seek(at, here: true);
      await controller.resume(here: true);
      return;
    }
    if (!host.playing && playing) await controller.pause(here: true);
    final off = controller.localPosition - at;
    if (off.abs() > drift) await controller.seek(at, here: true);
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
