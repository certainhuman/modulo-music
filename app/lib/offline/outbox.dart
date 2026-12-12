import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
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
    'library' => LibraryChange(
      album: albumFromJson(json['album'] as Json),
      inLibrary: json['in_library'] as bool,
      at: DateTime.fromMillisecondsSinceEpoch(json['at'] as int, isUtc: true),
    ),
    'playlist_add' => PlaylistAdd(
      id: json['id'] as String,
      playlistId: json['playlist_id'] as String,
      playlistName: json['playlist_name'] as String,
      trackId: json['track_id'] as String,
      listed: switch (json['track']) {
        final Json track => ListedTrack.fromJson(track),
        _ => null,
      },
      before: (json['before'] as List<dynamic>?)?.cast<String>(),
    ),
    'playlist_removal' => PlaylistRemoval(
      playlistId: json['playlist_id'] as String,
      playlistName: json['playlist_name'] as String,
      entryId: json['entry_id'] as String,
      title: json['title'] as String,
    ),
    'pins' => PinsChange([
      for (final item in json['items'] as List<dynamic>) item as Json,
    ]),
    _ => null,
  };

  /// The album as it is kept here: as the server lists one.
  static Json albumToJson(Album album) => {
    'id': album.id,
    'title': album.title,
    'kind': ?album.kind,
    'first_release_date': ?album.firstReleaseDate,
    'artists': [for (final credit in album.artists) credit.toJson()],
    'musicbrainz_id': ?album.musicbrainzId,
    if (album.addedAt case final added?)
      'added_at': added.millisecondsSinceEpoch ~/ 1000,
    'track_count': ?album.trackCount,
    'tracks_with_audio': ?album.tracksWithAudio,
  };

  static Album albumFromJson(Json json) => Album.fromJson(json);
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

/// A change to the library, a playlist or the pins, made where the server
/// could not be told: shown as made at once, and sent when it can be. One
/// the server then refuses is undone, and said so where it shows.
sealed class Edit extends Pending {
  const Edit();

  /// What it does, for saying it could not be done: "add "Airbag" to
  /// "Mix"".
  String get action;
}

/// An album put into the library, or taken out of it. Doing either twice
/// is the same as once, so it is safe to send again.
final class LibraryChange extends Edit {
  const LibraryChange({
    required this.album,
    required this.inLibrary,
    required this.at,
  });

  /// The album, so it can be listed in the library before the server has
  /// heard of it.
  final Album album;
  final bool inLibrary;

  /// When it was made: when the album counts as added.
  final DateTime at;

  String get albumId => album.id;

  @override
  String get action => inLibrary
      ? 'add "${album.title}" to your library'
      : 'remove "${album.title}" from your library';

  @override
  Json toJson() => {
    'kind': 'library',
    'album': Pending.albumToJson(album),
    'in_library': inLibrary,
    'at': at.millisecondsSinceEpoch,
  };
}

/// A track put at the end of a playlist.
///
/// The server adds a track again each time it is asked to, so one sent
/// whose answer was lost is not simply sent again: [before] says which of
/// the playlist's places held the track when it was first sent, and if the
/// playlist has one more since, it got there.
final class PlaylistAdd extends Edit {
  const PlaylistAdd({
    required this.id,
    required this.playlistId,
    required this.playlistName,
    required this.trackId,
    this.listed,
    this.before,
  });

  /// Tells it apart from another adding the same track.
  final String id;
  final String playlistId;
  final String playlistName;
  final String trackId;

  /// The track, as the playlist shows it, where it was known.
  final ListedTrack? listed;

  /// The places in the playlist that held the track just before it was
  /// first sent; `null` until it has been.
  final List<String>? before;

  /// The entry it is shown as until the server has it.
  String get entryId => '${Outbox.pendingEntry}$id';

  PlaylistAdd sentFrom(List<String> before) => PlaylistAdd(
    id: id,
    playlistId: playlistId,
    playlistName: playlistName,
    trackId: trackId,
    listed: listed,
    before: before,
  );

  @override
  String get action =>
      'add "${listed?.track.title ?? 'a song'}" to "$playlistName"';

  @override
  Json toJson() => {
    'kind': 'playlist_add',
    'id': id,
    'playlist_id': playlistId,
    'playlist_name': playlistName,
    'track_id': trackId,
    'track': ?listed?.toJson(),
    'before': ?before,
  };
}

/// One place in a playlist taken out. A place is never used again, so
/// sending it twice can do no harm: the second time it is not there.
final class PlaylistRemoval extends Edit {
  const PlaylistRemoval({
    required this.playlistId,
    required this.playlistName,
    required this.entryId,
    required this.title,
  });

  final String playlistId;
  final String playlistName;
  final String entryId;

  /// The track's title, for what is said if it cannot be done.
  final String title;

  @override
  String get action => 'remove "$title" from "$playlistName"';

  @override
  Json toJson() => {
    'kind': 'playlist_removal',
    'playlist_id': playlistId,
    'playlist_name': playlistName,
    'entry_id': entryId,
    'title': title,
  };
}

/// What is pinned to the sidebar, all of it, in order. The server takes
/// the whole list in place of what it had, so the last one wins.
final class PinsChange extends Edit {
  const PinsChange(this.items);

  final List<Json> items;

  @override
  String get action => 'change your pins';

  @override
  Json toJson() => {'kind': 'pins', 'items': items};
}

/// An edit the server refused, and why, until it is dismissed.
class Refusal {
  const Refusal(this.edit, this.reason);

  final Edit edit;
  final String reason;

  /// "Couldn't add "Airbag" to "Mix". It isn't there any more."
  String get words {
    final why = reason.trim();
    if (why.isEmpty) return "Couldn't ${edit.action}.";
    final sentence = why[0].toUpperCase() + why.substring(1);
    return "Couldn't ${edit.action}. "
        '$sentence${sentence.endsWith('.') ? '' : '.'}';
  }
}

/// The edits the server refused lately, for the screens they were made on
/// to say so. Kept until dismissed, or until someone else signs in.
class Refusals extends Notifier<List<Refusal>> {
  @override
  List<Refusal> build() {
    ref.watch(serverApiProvider);
    return const [];
  }

  void add(Refusal refusal) => state = [...state, refusal];

  void dismiss(Refusal refusal) => state = [
    for (final other in state)
      if (!identical(other, refusal)) other,
  ];
}

final refusalsProvider = NotifierProvider<Refusals, List<Refusal>>(
  Refusals.new,
);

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

  /// How the place a track added to a playlist is shown at begins, until
  /// the server has it.
  static const pendingEntry = 'pending:';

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

  /// Tells apart what is added within the same moment.
  int _made = 0;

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

  /// A new ID for something added to a playlist.
  String newId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${_made++}';

  /// Keeps [pending] until the server has it, and sends it now if the
  /// server can be reached.
  ///
  /// A favorite change replaces any change to the same track still
  /// waiting, a change to the library any to the same album, and pins any
  /// pins: only the last one matters. So does more told of a play that is
  /// still waiting itself.
  Future<void> add(Pending pending) => addAll([pending]);

  /// Keeps each of [added], in order, as [add] does.
  Future<void> addAll(List<Pending> added) async {
    if (added.isEmpty) return;
    await _change((now) {
      final adding = [
        for (final pending in added)
          // Standing in for the first the server would have heard of it.
          if (pending is PlayReport &&
              now
                  .where(pending.isSamePlayAs)
                  .cast<PlayReport>()
                  .any((play) => !play.again))
            pending.asFirst()
          else
            pending,
      ];
      return [
        for (final other in now)
          if (!adding.any((pending) => _replaces(pending, other))) other,
        ...adding,
      ];
    });
    if (ref.mounted && ref.read(onlineProvider)) unawaited(send());
  }

  static bool _replaces(Pending pending, Pending other) =>
      switch ((pending, other)) {
        (FavoriteChange(trackId: final a), FavoriteChange(trackId: final b)) =>
          a == b,
        (LibraryChange(albumId: final a), LibraryChange(albumId: final b)) =>
          a == b,
        (PinsChange(), PinsChange()) => true,
        // More told of a play still waiting.
        (final PlayReport play, _) => play.isSamePlayAs(other),
        _ => false,
      };

  /// Takes back a track added to a playlist that has not been sent yet, as
  /// when it is removed again. Returns whether it could be: one that may
  /// have reached the server already cannot.
  Future<bool> takeBack(String entryId) async {
    var taken = false;
    await _change((now) {
      final add = now.whereType<PlaylistAdd>().where(
        (add) => add.entryId == entryId && add.before == null,
      );
      if (add.isEmpty) return null;
      taken = true;
      return [
        for (final other in now)
          if (!identical(other, add.first)) other,
      ];
    });
    return taken;
  }

  /// Drops any change to [albumId]'s place in the library that is
  /// waiting, because a newer one reached the server directly.
  Future<void> forgetLibraryChange(String albumId) => _change((now) {
    if (!now.any((p) => p is LibraryChange && p.albumId == albumId)) {
      return null;
    }
    return [
      for (final other in now)
        if (!(other is LibraryChange && other.albumId == albumId)) other,
    ];
  });

  /// Drops any change to the pins that is waiting, because a newer one
  /// reached the server directly.
  Future<void> forgetPins() => _change((now) {
    if (!now.any((p) => p is PinsChange)) return null;
    return [
      for (final other in now)
        if (other is! PinsChange) other,
    ];
  });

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
  /// favorite of a track it no longer has, is dropped; an edit it refuses
  /// is said so in [refusalsProvider].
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
    final playlists = _Playlists(api);
    try {
      for (final change in waiting) {
        final _Delivery delivery;
        switch (change) {
          // Sent after, together: see above.
          case PlayReport() || SkipReport():
            continue;
          case FavoriteChange():
            delivery = await _deliver(
              () => change.favorite
                  ? api.addFavorite(change.trackId)
                  : api.removeFavorite(change.trackId),
              refused: 'Dropped a favorite change the server refused',
            );
            favorites |= delivery == _Delivery.taken;
          case LibraryChange():
            delivery = await _deliverEdit(
              change,
              () => change.inLibrary
                  ? api.saveAlbum(change.albumId)
                  : api.removeAlbum(change.albumId),
              // Not in the library already is as good as taken out.
              done: (error) => !change.inLibrary && error.status == 404,
            );
            if (delivery == _Delivery.taken) {
              // As if made with the server: it counts until the library is
              // next fetched, and agrees with it after.
              if (ref.mounted) {
                ref
                  ..read(libraryChangesProvider.notifier)
                      .mark(change.albumId, inLibrary: change.inLibrary)
                  ..invalidate(songsProvider)
                  ..invalidate(songPagesProvider)
                  ..invalidate(libraryArtistsProvider);
              }
              if (!change.inLibrary) await _dropDownload(change.albumId);
            }
          case PlaylistAdd():
            delivery = await _addToPlaylist(change, playlists, done);
          case PlaylistRemoval():
            delivery = await _deliverEdit(
              change,
              () => api.removeFromPlaylist(change.playlistId, change.entryId),
              // Gone already, perhaps by this very request, its answer
              // lost.
              done: (error) => error.status == 404 && error.code == 'not_found',
            );
          case PinsChange():
            delivery = await _deliverEdit(
              change,
              () => api.setPins(change.items),
            );
            if (delivery == _Delivery.taken) {
              await ref.read(offlineStoreProvider).writeDocument(
                LibraryRepository.pinsDocument,
                {'items': change.items},
              );
            }
        }
        if (delivery == _Delivery.later) {
          return (sentAll: false, favorites: favorites);
        }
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
        if (!await _sendHeard(api, batch, done)) {
          return (sentAll: false, favorites: favorites);
        }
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

  /// Sends [batch] of what was heard, adding it to [done] as the server
  /// deals with it. The server takes a batch whole or not at all, so one it
  /// refuses is sent again in halves, down to what it refuses itself: only
  /// that is dropped. Returns `false` to stop for now.
  Future<bool> _sendHeard(
    ServerApi api,
    List<Pending> batch,
    Set<Pending> done,
  ) async {
    final delivery = await _deliver(
      () => _tell(api, batch),
      refused: batch.length == 1
          ? 'Dropped a play the server refused'
          : 'The server refused plays; sending them in halves',
    );
    switch (delivery) {
      case _Delivery.later:
        return false;
      case _Delivery.taken:
        // Songs ordered by plays may be in another order now.
        if (ref.mounted && batch.any((pending) => pending is PlayReport)) {
          ref.read(playsHeardProvider.notifier).more();
        }
        done.addAll(batch);
        return true;
      case _Delivery.refused when batch.length == 1:
        done.add(batch.single);
        return true;
      case _Delivery.refused:
        final half = batch.length ~/ 2;
        return await _sendHeard(api, batch.sublist(0, half), done) &&
            await _sendHeard(api, batch.sublist(half), done);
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

  /// Sends [add], unless an earlier try got it there. Before it is first
  /// sent, the playlist is asked for which places hold the track, and that
  /// is kept with it: if that try's answer is lost, the next looks at the
  /// playlist again rather than adding the track twice.
  Future<_Delivery> _addToPlaylist(
    PlaylistAdd add,
    _Playlists playlists,
    Set<Pending> done,
  ) async {
    var sending = add;
    ServerException? failure;
    try {
      final now = await playlists.places(add.playlistId, add.trackId);
      final before = add.before;
      if (before != null && now.any((entry) => !before.contains(entry))) {
        // The last try got there.
        _failedInARow = 0;
        playlists.added(add.playlistId, add.trackId);
        return _Delivery.taken;
      }
      if (before == null) {
        sending = add.sentFrom(now);
        await _change(
          (waiting) => [
            for (final other in waiting)
              if (identical(other, add)) sending else other,
          ],
        );
      }
    } on ServerException catch (error) {
      failure = error;
    }
    final failed = failure;
    final delivery = failed != null
        ? await _deliverEdit(add, () => throw failed)
        : await _deliverEdit(
            sending,
            () => ref
                .read(serverApiProvider)
                .addToPlaylist(add.playlistId, add.trackId),
          );
    if (delivery == _Delivery.taken) {
      playlists.added(add.playlistId, add.trackId);
    }
    // What is done is known by what is waiting now.
    if (!identical(sending, add) && delivery != _Delivery.later) {
      done.add(sending);
    }
    return delivery;
  }

  /// Delivers [edit], as [_deliver] does; one the server refuses is said
  /// so. A failure that [done] says means it is done already counts as
  /// taken.
  Future<_Delivery> _deliverEdit(
    Edit edit,
    Future<void> Function() request, {
    bool Function(ServerException error)? done,
  }) => _deliver(
    request,
    refused: 'Dropped an edit the server refused',
    done: done,
    onRefused: (error) {
      if (ref.mounted) {
        ref.read(refusalsProvider.notifier).add(Refusal(edit, error.message));
      }
    },
  );

  /// Takes the album's download off this device, once the server has it
  /// out of the library: it was kept until then.
  Future<void> _dropDownload(String albumId) async {
    if (!ref.mounted) return;
    if (ref.read(downloadsProvider).album(albumId).isWanted) {
      await ref.read(downloadsProvider.notifier).removeAlbum(albumId);
    }
  }

  /// Makes one request of the server, and says what became of it.
  Future<_Delivery> _deliver(
    Future<void> Function() request, {
    required String refused,
    bool Function(ServerException error)? done,
    void Function(ServerException error)? onRefused,
  }) async {
    try {
      await request();
      _failedInARow = 0;
      return _Delivery.taken;
    } on ServerUnreachableException {
      // Sent when the app finds the server again. And in a while if the
      // app is online by then: a server that was only slow may still be
      // there, and an answer lost on its way back may have been the only
      // one, while others got through.
      _retryLater();
      return _Delivery.later;
    } on SignedOutException {
      return _Delivery.later;
    } on ServerException catch (error) {
      if (error.temporary) {
        _log('The server failed; sending again later', error);
        _retryLater();
        return _Delivery.later;
      }
      if (done?.call(error) ?? false) {
        _failedInARow = 0;
        return _Delivery.taken;
      }
      _log(refused, error);
      onRefused?.call(error);
      return _Delivery.refused;
    }
  }

  void _retryLater() {
    final wait = retryAfter[math.min(_failedInARow, retryAfter.length - 1)];
    _failedInARow++;
    _retry?.cancel();
    _retry = Timer(wait, () {
      // Offline, coming back sends it.
      if (ref.mounted && ref.read(onlineProvider)) unawaited(send());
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

/// The playlists asked for while sending, so that each is asked for once
/// in a send for the tracks it is added, unless a track is added to it
/// twice.
class _Playlists {
  _Playlists(this._api);

  final ServerApi _api;
  final _known = <String, PlaylistDetail>{};

  /// The tracks added to each playlist since it was asked for.
  final _addedSince = <String, Set<String>>{};

  /// The places in [playlistId] that hold [trackId] now.
  Future<List<String>> places(String playlistId, String trackId) async {
    var playlist = _known[playlistId];
    if (playlist == null ||
        (_addedSince[playlistId]?.contains(trackId) ?? false)) {
      playlist = _known[playlistId] = PlaylistDetail.fromJson(
        await _api.playlistDocument(playlistId),
      );
      _addedSince.remove(playlistId);
    }
    return [
      for (final entry in playlist.entries)
        if (entry.listed.track.id == trackId) entry.entryId,
    ];
  }

  void added(String playlistId, String trackId) =>
      _addedSince.putIfAbsent(playlistId, () => {}).add(trackId);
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

/// How many of each kind of thing wait to be sent: what the offline banner
/// counts.
final waitingCountsProvider = Provider<WaitingCounts>((ref) {
  final waiting = ref.watch(outboxProvider).value ?? const <Pending>[];
  var plays = 0;
  var favorites = 0;
  var edits = 0;
  for (final pending in waiting) {
    switch (pending) {
      case PlayReport():
        plays++;
      // Not a play to count: that a song was left early.
      case SkipReport():
        break;
      case FavoriteChange():
        favorites++;
      case Edit():
        edits++;
    }
  }
  return (plays: plays, favorites: favorites, edits: edits);
});

typedef WaitingCounts = ({int plays, int favorites, int edits});

/// A key that changes whenever the edits [which] lets through do, and not
/// otherwise: for watching some of what waits without being built again
/// for every play.
String editsKey(List<Pending>? waiting, bool Function(Edit edit) which) => [
  for (final pending in waiting ?? const <Pending>[])
    if (pending is Edit && which(pending)) _keyOf(pending),
].join('|');

String _keyOf(Edit edit) => switch (edit) {
  LibraryChange(:final albumId, :final inLibrary) => 'l:$albumId:$inLibrary',
  PlaylistAdd(:final id) => 'a:$id',
  PlaylistRemoval(:final entryId) => 'r:$entryId',
  PinsChange(:final items) =>
    'p:${[for (final item in items) '${item['kind']}/${item['id']}'].join(',')}',
};
