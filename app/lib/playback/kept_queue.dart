import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// The queue as this device last had it, kept on the device so that it is
/// there, paused, when the app starts again: what is in it, where, how far
/// into the track, and whether it was shuffled or repeating.
///
/// It is saved a moment after each change, every so often while music
/// plays, and as the app goes out of sight. It belongs to the account it
/// was saved for: signing out removes it with the rest of what is saved for
/// the account (see `Downloads.keepOnlyDownloads`), and one left for
/// another account is never restored.
///
/// Made once signed in, by the app's shell, which restores it then.
class KeptQueue {
  KeptQueue(this._ref) {
    restored = _restore().whenComplete(() {
      _ready = true;
      _changed();
    });
    _ref
      ..listen(playbackProvider, (_, _) => _changed())
      ..listen(sessionProvider.select((session) => session.value?.identity), (
        _,
        _,
      ) {
        // Whoever signs in next has a queue of their own.
        _timer?.cancel();
        _saved = null;
        _mine = false;
      });
    _lifecycle = AppLifecycleListener(onHide: () => unawaited(_saveNow()));
  }

  /// The document it is kept in.
  static const document = 'playback';

  /// How long after a change it is saved, so that a burst of changes is
  /// saved once.
  static const settle = Duration(seconds: 2);

  /// How often it is saved while music plays, for how far into the track.
  static const whilePlaying = Duration(seconds: 30);

  final Ref _ref;
  late final AppLifecycleListener _lifecycle;

  /// Completes once what was kept has been played, paused, or found to be
  /// none that can be: the other devices are told of this one's queue only
  /// after, so an empty one does not take its place.
  late final Future<void> restored;

  /// Whether [restored] is done: nothing is saved before, so that the empty
  /// queue the app starts with is not saved over what was kept.
  bool _ready = false;

  /// Whether this run has had a queue of its own, restored or played: only
  /// then is an empty one saved, by removing what was kept. One that could
  /// not be restored stays for the next start.
  bool _mine = false;

  /// What was last saved, as saved.
  String? _saved;
  Timer? _timer;

  /// The account signed in now, if any.
  ({String server, String user})? _account() {
    final user = _ref.read(sessionProvider).value?.user.id;
    if (user == null) return null;
    return (server: '${_ref.read(serverUrlProvider)}', user: user);
  }

  Future<void> _restore() async {
    try {
      final account = _account();
      if (account == null) return;
      final store = _ref.read(offlineStoreProvider);
      final kept = await store.readDocument(document);
      if (kept == null) return;
      if (kept['server'] != account.server || kept['user_id'] != account.user) {
        await store.removeDocument(document);
        return;
      }
      final controller = _ref.read(playbackProvider.notifier);
      // Which tracks are saved or kept here, to play from the device
      // without the server.
      await _ref.read(downloadsProvider.notifier).ready;
      await _ref.read(songCacheProvider.notifier).ready;
      // Something played meanwhile, or the sign-in changed: that wins.
      if (controller.localState.queue.isNotEmpty || _account() != account) {
        return;
      }
      final snapshot = PlayerSnapshot.fromJson(
        kept['state'] as Json? ?? const {},
      );
      if (snapshot.isEmpty) return;
      _mine = await controller.playSnapshot(snapshot, play: false);
    } on Object catch (error, stackTrace) {
      log(
        'Could not restore the queue',
        name: 'modulo.playback',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _changed() {
    if (!_ready) return;
    _timer?.cancel();
    _timer = Timer(settle, () => unawaited(_saveNow()));
  }

  Future<void> _saveNow() async {
    _timer?.cancel();
    if (!_ready) return;
    final account = _account();
    if (account == null) return;
    final controller = _ref.read(playbackProvider.notifier);
    final local = controller.localState;
    if (local.playing) {
      _timer = Timer(whilePlaying, () => unawaited(_saveNow()));
    }
    final store = _ref.read(offlineStoreProvider);
    if (local.queue.isEmpty) {
      if (!_mine || _saved == '') return;
      _saved = '';
      await store.removeDocument(document);
      return;
    }
    _mine = true;
    final kept = {
      'server': account.server,
      'user_id': account.user,
      'state': PlayerSnapshot(
        queue: local.queue,
        index: local.index,
        position: controller.localPosition,
        repeat: local.repeat,
        shuffled: local.shuffled,
        radio: local.radio,
      ).toJson(),
    };
    final text = jsonEncode(kept);
    if (text == _saved) return;
    _saved = text;
    await store.writeDocument(document, kept);
  }

  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
  }
}

/// Created while signed in, by the app's shell.
final keptQueueProvider = Provider<KeptQueue>((ref) {
  final queue = KeptQueue(ref);
  ref.onDispose(queue.dispose);
  return queue;
});
