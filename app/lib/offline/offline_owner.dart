import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How long the music downloaded to this device stays after its account
/// signs out, waiting for it to sign in again.
const keptAfterSigningOut = Duration(days: 30);

/// Whose the things saved on this device are.
///
/// Everything the app keeps for use without the server belongs to one
/// account on one server: the last to sign in here. Signing out removes
/// all of it but the downloads (see `Downloads.keepOnlyDownloads`), which
/// stay, noting when, so that the same account signing in again finds them
/// as they were. Before any other account signs in they are removed, and
/// they are also removed once [keptAfterSigningOut] has passed with nobody
/// signed in. Nothing of them is shown while signed out, beyond the sign-in
/// page saying that they are kept.
class OfflineOwner {
  const OfflineOwner({
    required this.server,
    required this.userId,
    required this.username,
    this.leftAt,
    this.tracks = 0,
  });

  factory OfflineOwner.of(Uri server, User user) =>
      OfflineOwner(server: '$server', userId: user.id, username: user.username);

  factory OfflineOwner.fromJson(Json json) => OfflineOwner(
    server: json['server'] as String,
    userId: json['user_id'] as String,
    username: json['username'] as String,
    leftAt: switch (json['left_at']) {
      final int at => DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
      _ => null,
    },
    tracks: json['tracks'] as int? ?? 0,
  );

  /// The server's address.
  final String server;
  final String userId;
  final String username;

  /// When the account signed out: `null` while it is signed in.
  final DateTime? leftAt;

  /// How many tracks were downloaded when it signed out.
  final int tracks;

  /// Until when what it left is kept, once it has signed out.
  DateTime? get keptUntil => leftAt?.add(keptAfterSigningOut);

  bool isOf(Uri server, User user) =>
      this.server == '$server' && userId == user.id;

  OfflineOwner signedOut(DateTime at, {required int tracks}) => OfflineOwner(
    server: server,
    userId: userId,
    username: username,
    leftAt: at.toUtc(),
    tracks: tracks,
  );

  Json toJson() => {
    'server': server,
    'user_id': userId,
    'username': username,
    if (leftAt case final at?) 'left_at': at.millisecondsSinceEpoch,
    'tracks': tracks,
  };

  /// Kept in ordinary preferences, beside who was signed in: no secret, and
  /// apart from the saved things themselves, which can be removed at once.
  static const _key = 'offline_owner';

  /// Whose the saved things are, or `null` if nobody's: on a new device,
  /// once they were removed, and on one that last saved things before the
  /// app noted whose they were.
  static OfflineOwner? read(SharedPreferences preferences) {
    final saved = preferences.getString(_key);
    if (saved == null) return null;
    try {
      return OfflineOwner.fromJson(jsonDecode(saved) as Json);
    } on Object {
      return null;
    }
  }

  Future<void> write(SharedPreferences preferences) =>
      preferences.setString(_key, jsonEncode(toJson()));

  static Future<void> forget(SharedPreferences preferences) =>
      preferences.remove(_key);
}

/// What an account that signed out left downloaded on this device, for the
/// sign-in page to say: `null` while signed in, or if nothing was.
class KeptDownloads extends Notifier<OfflineOwner?> {
  @override
  OfflineOwner? build() {
    // Read again whenever someone signs in or out.
    ref.watch(sessionProvider);
    final owner = OfflineOwner.read(ref.watch(sharedPreferencesProvider));
    if (owner == null || owner.leftAt == null || owner.tracks == 0) {
      return null;
    }
    return owner;
  }

  /// Removes them now, rather than waiting for the account to sign in again
  /// or for their time to run out. Only while signed out.
  Future<void> remove() async {
    if (ref.read(sessionProvider).value != null) return;
    final store = ref.read(offlineStoreProvider);
    final preferences = ref.read(sharedPreferencesProvider);
    state = null;
    // What waits to be sent is no download.
    await Outbox.keptThrough(store, store.clear);
    await OfflineOwner.forget(preferences);
  }
}

final keptDownloadsProvider = NotifierProvider<KeptDownloads, OfflineOwner?>(
  KeptDownloads.new,
);
