import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// Something the server is to be told, kept on the device until it has been.
sealed class Pending {
  const Pending();

  Json toJson();

  static Pending? fromJson(Json json) => switch (json['kind']) {
    'favorite' => FavoriteChange(
      listed: ListedTrack.fromJson(json['track'] as Json),
      favorite: json['favorite'] as bool,
    ),
    'play' => PlayReport(
      trackId: json['track_id'] as String,
      playedAt: DateTime.fromMillisecondsSinceEpoch(
        json['played_at'] as int,
        isUtc: true,
      ),
      listened: Duration(milliseconds: json['listened_ms'] as int),
      heard: Heard.fromJson(json),
      ended: json['ended'] as String?,
      albumId: json['album_id'] as String?,
      party: json['party'] as String?,
      again: json['again'] as bool? ?? false,
    ),
    'skip' => SkipReport(
      trackId: json['track_id'] as String,
      startedAt: DateTime.fromMillisecondsSinceEpoch(
        json['started_at'] as int,
        isUtc: true,
      ),
      listened: Duration(milliseconds: json['listened_ms'] as int),
      heard: Heard.fromJson(json),
    ),
    _ => null,
  };
}

/// A track made a favorite, or no longer one.
final class FavoriteChange extends Pending {
  const FavoriteChange({required this.listed, required this.favorite});

  /// The whole track, so it can be shown among the favorites before the
  /// server has heard of the change.
  final ListedTrack listed;
  final bool favorite;

  String get trackId => listed.track.id;

  @override
  Json toJson() => {
    'kind': 'favorite',
    'track': listed.toJson(),
    'favorite': favorite,
  };
}

/// Where and from what a song was heard: said of a play and of a song left
/// early alike.
final class Heard {
  const Heard({this.utcOffset, this.source, this.sourceId});

  factory Heard.fromJson(Json json) => Heard(
    utcOffset: switch (json['utc_offset_min']) {
      final int minutes => Duration(minutes: minutes),
      _ => null,
    },
    source: json['source'] as String?,
    sourceId: json['source_id'] as String?,
  );

  /// How far the device's clock was from UTC then, so the server can tell
  /// the hour and the day it was for the listener.
  final Duration? utcOffset;

  /// The kind of list it was played from (`album`, `playlist`, `radio`…):
  /// `null` for a song put in the queue by itself.
  final String? source;

  /// Which list of that kind, where there are several.
  final String? sourceId;

  Json toJson() => {
    'utc_offset_min': ?utcOffset?.inMinutes,
    'source': ?source,
    'source_id': ?sourceId,
  };
}

/// A track that was listened to.
///
/// A play is told once it counts, and told again, as the same play, when
/// more of it has been heard or it is over: the server keeps the most it
/// was told.
final class PlayReport extends Pending {
  const PlayReport({
    required this.trackId,
    required this.playedAt,
    required this.listened,
    this.heard = const Heard(),
    this.ended,
    this.albumId,
    this.party,
    this.again = false,
  });

  /// How a play ended: the song ran to its end, another song was chosen
  /// before it had, or playing stopped with nothing after it.
  static const finished = 'finished';
  static const skipped = 'skipped';
  static const stopped = 'stopped';

  final String trackId;

  /// When listening began. With the track, what tells one play from
  /// another.
  final DateTime playedAt;
  final Duration listened;
  final Heard heard;

  /// One of [finished], [skipped] and [stopped]: `null` while it plays on.
  final String? ended;

  /// The album it was played as a song of.
  final String? albumId;

  /// `host` or `member` when it was heard in a listen party.
  final String? party;

  /// Whether the server has been told of this play before: this says more
  /// of it. A server that keeps no more than the play is not told again.
  final bool again;

  /// Whether [other] tells of the same play.
  bool isSamePlayAs(Pending other) =>
      other is PlayReport &&
      other.trackId == trackId &&
      other.playedAt.isAtSameMomentAs(playedAt);

  /// This, as the first the server hears of the play.
  PlayReport asFirst() => PlayReport(
    trackId: trackId,
    playedAt: playedAt,
    listened: listened,
    heard: heard,
    ended: ended,
    albumId: albumId,
    party: party,
  );

  /// As the server takes it.
  Json toServer() => {
    'track_id': trackId,
    'played_at': playedAt.millisecondsSinceEpoch,
    'listened_ms': listened.inMilliseconds,
    ...heard.toJson(),
    'ended': ?ended,
    'album_id': ?albumId,
    'party': ?party,
  };

  @override
  Json toJson() => {'kind': 'play', ...toServer(), if (again) 'again': true};
}

/// A track left before enough of it was heard to count as a play.
final class SkipReport extends Pending {
  const SkipReport({
    required this.trackId,
    required this.startedAt,
    required this.listened,
    this.heard = const Heard(),
  });

  final String trackId;
  final DateTime startedAt;
  final Duration listened;
  final Heard heard;

  /// As the server takes it.
  Json toServer() => {
    'track_id': trackId,
    'started_at': startedAt.millisecondsSinceEpoch,
    'listened_ms': listened.inMilliseconds,
    ...heard.toJson(),
  };

  @override
  Json toJson() => {'kind': 'skip', ...toServer()};
}

/// What the server has not been told yet, oldest first.
///
/// Changes go here when they cannot reach the server, and plays always do,
/// so none is lost to a dropped connection or a closed app. Everything is
/// sent, in order, whenever the server can be reached: at once if it can be
/// now, and otherwise when the app finds it again. If the server fails in a
/// way that may pass, as it does while it restarts behind a proxy, what is
/// waiting is sent again a while later, after longer each time.
///
/// It belongs to the account on the server it was made for, and outlasts
/// signing out (see [keptThrough]): the same account signing in again
/// sends it then, while another account signing in drops it. Signed out,
/// nothing waits and nothing is sent.
class Outbox extends AsyncNotifier<List<Pending>> {
  /// The document what waits is kept in, with whose it is.
  static const document = 'outbox';

  /// How long signing out waits for a last try at sending what waits.
  static const lastSend = Duration(seconds: 3);

  /// Does [removal], which removes what is saved in [store], keeping what
  /// waits to be sent, as when signing out.
  static Future<void> keptThrough(
    OfflineStore store,
    Future<void> Function() removal,
  ) async {
    final waiting = await store.readDocument(document);
    await removal();
    if (waiting != null) await store.writeDocument(document, waiting);
  }

  /// The account what waits is for: `null` while signed out.
  _Account? _account;

  /// Plays, and songs left early, the server takes in one request.
  static const _playsPerRequest = 500;

  /// Whether the server keeps more of a play than that it happened, as it
  /// said when it last took some: `null` until it has.
  bool? _keepsDetails;

  /// How long after the server failed what is waiting is sent again: the
  /// first wait, then the next if it fails again, the last repeating.
  static const retryAfter = [
    Duration(seconds: 5),
    Duration(seconds: 30),
    Duration(minutes: 2),
    Duration(minutes: 10),
  ];

  /// The changes to what is waiting, one after another, so that each
  /// starts from what the last left.
  Future<void> _changes = Future.value();

  /// The send under way, if one is.
  Future<void>? _sending;

  /// Whether more was asked to be sent while sending.
  bool _sendAgain = false;

  Timer? _retry;
  int _failedInARow = 0;

  @override
  Future<List<Pending>> build() async {
    // Signing in again, as the same account or another, starts afresh.
    ref.watch(serverApiProvider);
    final user = ref.watch(
      sessionProvider.select((session) => session.value?.user.id),
    );
    final server = '${ref.watch(serverUrlProvider)}';
    ref.onDispose(() => _retry?.cancel());
    _retry?.cancel();
    final account = _account = user == null
        ? null
        : (server: server, user: user);
    _keepsDetails = null;
    if (account == null) return const [];
    final store = ref.watch(offlineStoreProvider);
    final saved = await store.readDocument(document);
    if (saved != null && !_isFor(saved, account)) {
      // Left by an account that signed out, for it alone to send.
      await store.removeDocument(document);
      return const [];
    }
    final items = saved?['items'] as List<dynamic>? ?? const [];
    // Kinds this version does not know, from a newer one, are dropped.
    final waiting = [for (final item in items) ?Pending.fromJson(item as Json)];
    if (waiting.isNotEmpty) {
      // Left from before signing out, or from when the app last ran: sent
      // once built, if the server is there.
      Timer.run(() {
        if (ref.mounted && _account == account && ref.read(onlineProvider)) {
          unawaited(send());
        }
      });
    }
    return waiting;
  }

  /// Whether [saved] waits for [account]. What was saved before it said
  /// whose it is was saved while that account was signed in, and was
  /// dropped on signing out.
  static bool _isFor(Json saved, _Account account) =>
      !saved.containsKey('server') ||
      (saved['server'] == account.server && saved['user_id'] == account.user);

  /// The favorite changes waiting, by track.
  Map<String, FavoriteChange> get favoriteChanges => {
    for (final pending in state.value ?? const <Pending>[])
      if (pending is FavoriteChange) pending.trackId: pending,
  };

  /// Keeps [pending] until the server has it, and sends it now if the
  /// server can be reached.
  ///
  /// A favorite change replaces any change to the same track still
  /// waiting: only the last one matters. So does more told of a play that
  /// is still waiting itself.
  Future<void> add(Pending pending) async {
    await _change((now) {
      var added = pending;
      if (added is PlayReport) {
        final earlier = now.where(added.isSamePlayAs).cast<PlayReport>();
        // Standing in for the first the server would have heard of it.
        if (earlier.any((play) => !play.again)) added = added.asFirst();
      }
      return [
        for (final other in now)
          if (!(pending is FavoriteChange &&
                  other is FavoriteChange &&
                  other.trackId == pending.trackId) &&
              !(pending is PlayReport && pending.isSamePlayAs(other)))
            other,
        added,
      ];
    });
    if (ref.mounted && ref.read(onlineProvider)) unawaited(send());
  }

  /// Drops any change to [trackId]'s favorite that is waiting, because a
  /// newer one reached the server directly.
  Future<void> forgetFavorite(String trackId) => _change((now) {
    if (!now.any((p) => p is FavoriteChange && p.trackId == trackId)) {
      return null;
    }
    return [
      for (final other in now)
        if (!(other is FavoriteChange && other.trackId == trackId)) other,
    ];
  });

  /// Sends everything waiting, and whatever is added meanwhile. Stops at
  /// the first sign that the server cannot be reached or has failed,
  /// keeping the rest. Something the server refuses for good, such as a
  /// favorite of a track it no longer has, is dropped.
  ///
  /// Called while sending, it has the send under way go on to what was
  /// added, and completes with it.
  Future<void> send() {
    if (_sending case final sending?) {
      _sendAgain = true;
      return sending;
    }
    return _sending = _sendAll().whenComplete(() => _sending = null);
  }

  /// Sends what waits, as [send] does, giving up on waiting for it after
  /// [lastSend]: before signing out. What has not been sent by then waits
  /// for the account to sign in here again.
  Future<void> sendBeforeLeaving() async {
    try {
      await send().timeout(lastSend);
    } on TimeoutException {
      log('Signed out with things still to send', name: 'modulo.outbox');
    }
  }

  Future<void> _sendAll() async {
    _retry?.cancel();
    var favoritesChanged = false;
    try {
      do {
        _sendAgain = false;
        final (:sentAll, :favorites) = await _sendWaiting();
        favoritesChanged |= favorites;
        if (!sentAll) break;
      } while (_sendAgain && ref.mounted);
    } finally {
      if (favoritesChanged && ref.mounted) {
        ref.invalidate(favoritesProvider);
      }
    }
  }

  /// Sends what is waiting now, once. Says whether all of it was dealt
  /// with, and whether any favorite changed.
  Future<({bool sentAll, bool favorites})> _sendWaiting() async {
    if (!ref.mounted) return (sentAll: false, favorites: false);
    final api = ref.read(serverApiProvider);
    final account = _account;
    await future;
    // Signed out or in as someone else meanwhile.
    if (account == null || _account != account) {
      return (sentAll: false, favorites: false);
    }
    final waiting = state.value ?? const <Pending>[];
    final done = <Pending>{};
    var favorites = false;
    try {
      for (final change in waiting.whereType<FavoriteChange>()) {
        final delivery = await _deliver(
          () => change.favorite
              ? api.addFavorite(change.trackId)
              : api.removeFavorite(change.trackId),
          refused: 'Dropped a favorite change the server refused',
        );
        if (delivery == _Delivery.later) {
          return (sentAll: false, favorites: favorites);
        }
        favorites |= delivery == _Delivery.taken;
        done.add(change);
      }
      final heard = <Pending>[];
      for (final pending in waiting) {
        if (pending is! PlayReport && pending is! SkipReport) continue;
        final more = pending is SkipReport || (pending as PlayReport).again;
        // A server that keeps only the play itself is not told the rest.
        // Until it has answered once, it is: it ignores what it does not
        // keep.
        if (more && _keepsDetails == false) {
          done.add(pending);
        } else {
          heard.add(pending);
        }
      }
      for (var start = 0; start < heard.length; start += _playsPerRequest) {
        final batch = heard.skip(start).take(_playsPerRequest).toList();
        var delivery = await _deliver(
          () => _tell(api, batch),
          refused: 'The server refused what was heard',
        );
        if (delivery == _Delivery.refused && batch.length > 1) {
          // One it will not take must not cost the rest: each on its own.
          for (final one in batch) {
            delivery = await _deliver(
              () => _tell(api, [one]),
              refused: 'Dropped a play the server refused',
            );
            if (delivery == _Delivery.later) {
              return (sentAll: false, favorites: favorites);
            }
            if (delivery == _Delivery.taken && one is PlayReport) {
              ref.read(playsHeardProvider.notifier).more();
            }
            done.add(one);
          }
          continue;
        }
        if (delivery == _Delivery.later) {
          return (sentAll: false, favorites: favorites);
        }
        // Songs ordered by plays may be in another order now.
        if (delivery == _Delivery.taken && batch.any((p) => p is PlayReport)) {
          ref.read(playsHeardProvider.notifier).more();
        }
        done.addAll(batch);
      }
      return (sentAll: true, favorites: favorites);
    } finally {
      // Anything added while sending stays.
      if (done.isNotEmpty) {
        await _change(
          (now) => [
            for (final pending in now)
              if (!done.contains(pending)) pending,
          ],
        );
      }
    }
  }

  /// Tells the server what was heard: plays, and songs left early.
  Future<void> _tell(ServerApi api, List<Pending> heard) async {
    _keepsDetails = await api.recordPlays(
      [
        for (final pending in heard)
          if (pending is PlayReport) pending.toServer(),
      ],
      skips: [
        for (final pending in heard)
          if (pending is SkipReport) pending.toServer(),
      ],
    );
  }

  /// Makes one request of the server, and says what became of it.
  Future<_Delivery> _deliver(
    Future<void> Function() request, {
    required String refused,
  }) async {
    try {
      await request();
      _failedInARow = 0;
      return _Delivery.taken;
    } on ServerUnreachableException {
      // Sent when the app finds the server again.
      return _Delivery.later;
    } on SignedOutException {
      return _Delivery.later;
    } on ServerException catch (error) {
      if (error.temporary) {
        _log('The server failed; sending again later', error);
        _retryLater();
        return _Delivery.later;
      }
      _log(refused, error);
      return _Delivery.refused;
    }
  }

  void _retryLater() {
    final wait = retryAfter[math.min(_failedInARow, retryAfter.length - 1)];
    _failedInARow++;
    _retry?.cancel();
    _retry = Timer(wait, () {
      if (ref.mounted) unawaited(send());
    });
  }

  /// Changes what is waiting to what [change] makes of it, once the
  /// changes before have been made. A `null` from [change] changes nothing.
  /// Nothing changes once the account it was asked for has signed out, and
  /// nothing while signed out.
  Future<void> _change(List<Pending>? Function(List<Pending> now) change) {
    final account = _account;
    final changed = _changes.then((_) async {
      if (!ref.mounted || account == null || _account != account) return;
      await future;
      if (!ref.mounted || _account != account) return;
      final next = change(state.value ?? const <Pending>[]);
      if (next != null) await _save(next, account);
    });
    _changes = changed.then<void>((_) {}, onError: (Object _) {});
    return changed;
  }

  Future<void> _save(List<Pending> items, _Account account) async {
    if (!ref.mounted) return;
    state = AsyncData(items);
    await ref.read(offlineStoreProvider).writeDocument(document, {
      'server': account.server,
      'user_id': account.user,
      'items': [for (final item in items) item.toJson()],
    });
  }

  static void _log(String message, Object error) =>
      log(message, name: 'modulo.outbox', error: error);
}

/// An account on a server, by the server's address and the account's ID.
typedef _Account = ({String server, String user});

/// What became of a request to the server.
enum _Delivery {
  /// The server took it.
  taken,

  /// The server refused it for good: it is not sent again.
  refused,

  /// It is to be sent again later.
  later,
}

final outboxProvider = AsyncNotifierProvider<Outbox, List<Pending>>(Outbox.new);
