import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// Something the server is to be told, kept on the device until it has been.
sealed class Pending {
  const Pending();

  Json toJson();

  static Pending? fromJson(Json json) => switch (json['kind']) {
    'favourite' => FavouriteChange(
      listed: ListedTrack.fromJson(json['track'] as Json),
      favourite: json['favourite'] as bool,
    ),
    'play' => PlayReport(
      trackId: json['track_id'] as String,
      playedAt: DateTime.fromMillisecondsSinceEpoch(
        json['played_at'] as int,
        isUtc: true,
      ),
      listened: Duration(milliseconds: json['listened_ms'] as int),
    ),
    _ => null,
  };
}

/// A track made a favourite, or no longer one.
final class FavouriteChange extends Pending {
  const FavouriteChange({required this.listed, required this.favourite});

  /// The whole track, so it can be shown among the favourites before the
  /// server has heard of the change.
  final ListedTrack listed;
  final bool favourite;

  String get trackId => listed.track.id;

  @override
  Json toJson() => {
    'kind': 'favourite',
    'track': listed.toJson(),
    'favourite': favourite,
  };
}

/// A track that was listened to.
final class PlayReport extends Pending {
  const PlayReport({
    required this.trackId,
    required this.playedAt,
    required this.listened,
  });

  final String trackId;

  /// When listening began.
  final DateTime playedAt;
  final Duration listened;

  /// As the server takes it.
  Json toServer() => {
    'track_id': trackId,
    'played_at': playedAt.millisecondsSinceEpoch,
    'listened_ms': listened.inMilliseconds,
  };

  @override
  Json toJson() => {'kind': 'play', ...toServer()};
}

/// What the server has not been told yet, oldest first.
///
/// Changes go here when they cannot reach the server, and plays always do,
/// so none is lost to a dropped connection or a closed app. Everything is
/// sent, in order, whenever the server can be reached: at once if it can be
/// now, and otherwise when the app finds it again.
///
/// It is kept with the rest of what is saved for the account, so signing
/// out drops it.
class Outbox extends AsyncNotifier<List<Pending>> {
  static const _document = 'outbox';

  /// Plays the server takes in one request.
  static const _playsPerRequest = 500;

  bool _sending = false;

  @override
  Future<List<Pending>> build() async {
    // A different account has its own outbox.
    ref.watch(serverApiProvider);
    final saved = await ref.watch(offlineStoreProvider).readDocument(_document);
    final items = saved?['items'] as List<dynamic>? ?? const [];
    // Kinds this version does not know, from a newer one, are dropped.
    return [for (final item in items) ?Pending.fromJson(item as Json)];
  }

  /// The favourite changes waiting, by track.
  Map<String, FavouriteChange> get favouriteChanges => {
    for (final pending in state.value ?? const <Pending>[])
      if (pending is FavouriteChange) pending.trackId: pending,
  };

  /// Keeps [pending] until the server has it, and sends it now if the
  /// server can be reached.
  ///
  /// A favourite change replaces any change to the same track still
  /// waiting: only the last one matters.
  Future<void> add(Pending pending) async {
    final now = await future;
    await _save([
      for (final other in now)
        if (!(pending is FavouriteChange &&
            other is FavouriteChange &&
            other.trackId == pending.trackId))
          other,
      pending,
    ]);
    if (ref.read(onlineProvider)) unawaited(send());
  }

  /// Drops any change to [trackId]'s favourite that is waiting, because a
  /// newer one reached the server directly.
  Future<void> forgetFavourite(String trackId) async {
    final now = await future;
    if (!now.any((p) => p is FavouriteChange && p.trackId == trackId)) return;
    await _save([
      for (final other in now)
        if (!(other is FavouriteChange && other.trackId == trackId)) other,
    ]);
  }

  /// Sends everything waiting. Stops at the first sign that the server
  /// cannot be reached, keeping the rest. Something the server refuses for
  /// good, such as a favourite of a track it no longer has, is dropped.
  Future<void> send() async {
    if (_sending) return;
    _sending = true;
    final api = ref.read(serverApiProvider);
    var favouritesChanged = false;
    try {
      final waiting = await future;
      final done = <Pending>{};
      for (final change in waiting.whereType<FavouriteChange>()) {
        try {
          change.favourite
              ? await api.addFavourite(change.trackId)
              : await api.removeFavourite(change.trackId);
          favouritesChanged = true;
        } on ServerUnreachableException {
          return;
        } on SignedOutException {
          return;
        } on ServerException catch (error) {
          _log('Dropped a favourite change the server refused', error);
        }
        done.add(change);
      }
      final plays = waiting.whereType<PlayReport>().toList();
      for (var start = 0; start < plays.length; start += _playsPerRequest) {
        final batch = plays.skip(start).take(_playsPerRequest).toList();
        try {
          await api.recordPlays([for (final play in batch) play.toServer()]);
        } on ServerUnreachableException {
          return;
        } on SignedOutException {
          return;
        } on ServerException catch (error) {
          _log('Dropped plays the server refused', error);
        }
        done.addAll(batch);
      }
      if (done.isNotEmpty && ref.mounted) {
        // Anything added while sending stays.
        final now = state.value ?? const <Pending>[];
        await _save([
          for (final pending in now)
            if (!done.contains(pending)) pending,
        ]);
      }
    } finally {
      _sending = false;
      if (favouritesChanged && ref.mounted) {
        ref.invalidate(favouritesProvider);
      }
    }
  }

  Future<void> _save(List<Pending> items) async {
    if (!ref.mounted) return;
    state = AsyncData(items);
    await ref.read(offlineStoreProvider).writeDocument(_document, {
      'items': [for (final item in items) item.toJson()],
    });
  }

  static void _log(String message, Object error) =>
      developer.log(message, name: 'modulo.outbox', error: error);
}

final outboxProvider = AsyncNotifierProvider<Outbox, List<Pending>>(Outbox.new);
