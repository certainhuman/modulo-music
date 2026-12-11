import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:modulo/auth/device_name.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/offline_owner.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/playback/playback_controller.dart' show clockProvider;
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Being signed in to the server: who as, and the token that proves it.
class Session {
  const Session({required this.user, this.token});

  final User user;

  /// `null` in a web browser, which proves it with a cookie that the app
  /// itself cannot read.
  final String? token;

  /// Tells one sign-in from another: it differs when someone else signs
  /// in, and between signing out and in again, since being signed out has
  /// none.
  Object get identity => token ?? 'cookie:${user.id}';
}

/// Whether the server signs this app in with a cookie of its own, as it
/// does a web browser, rather than with a token the app keeps.
final cookieSessionProvider = Provider<bool>((ref) => false);

/// What the server shows for this device in a list of where an account is
/// signed in. A phone has to be asked, so the app does that when it starts
/// and sets this then.
final deviceNameProvider = Provider<String>((ref) => deviceName());

/// Whether the server still has no accounts and wants its first one made.
final needsSetupProvider = FutureProvider<bool>(
  (ref) => ref.watch(anonymousApiProvider).needsSetup(),
);

/// Whether the last sign-in ended because the server stopped accepting it,
/// rather than by signing out, so that the sign-in page can say so. Until
/// someone signs in again.
class SessionEnded extends Notifier<bool> {
  @override
  bool build() => false;

  void set({required bool ended}) {
    if (state != ended) state = ended;
  }
}

final sessionEndedProvider = NotifierProvider<SessionEnded, bool>(
  SessionEnded.new,
);

/// The current sign-in: `null` when signed out.
///
/// At start-up it restores the saved sign-in for the current server at
/// once, as whoever was signed in, and asks the server behind it whether it
/// still accepts it. If the server cannot be reached, the app carries on
/// offline; if it no longer accepts it, the app is signed out. Only a
/// device that has never completed a sign-in to remember waits for the
/// server, and is in error when it cannot be reached.
///
/// The music downloaded to the device outlasts a sign-out, for the same
/// account to find again: see [OfflineOwner]. So do plays and favorite
/// changes the server has not been told of: see [Outbox].
final sessionProvider = AsyncNotifierProvider<SessionController, Session?>(
  SessionController.new,
);

/// What the controller works with. Each operation collects these before its
/// first `await`: the provider can be rebuilt while an operation waits, and
/// from then on its `ref` may no longer be used.
typedef _Tools = ({
  Uri server,
  TokenStore tokens,
  SharedPreferences preferences,
  OfflineStore offline,
  Online online,
  SessionEnded ended,
  http.Client client,
  String deviceName,
  bool cookie,
  bool keepsDownloads,
  DateTime Function() now,
});

class SessionController extends AsyncNotifier<Session?> {
  @override
  Future<Session?> build() async {
    ref.watch(serverUrlProvider);
    ref.watch(tokenStoreProvider);
    final tools = _tools();
    // A browser's cookie, if it has one, goes with the request by itself,
    // so only the server can say whether it is signed in.
    final token = tools.cookie ? null : await tools.tokens.read(tools.server);
    if (token == null && !tools.cookie) {
      await _dropWhatWasLeftLongAgo(tools);
      return null;
    }

    // Who it was is remembered: the app opens as them straight away, and
    // the server is asked behind it whether it still accepts them.
    if (_rememberedUser(tools) case final user?) {
      await _claimSaved(tools, user);
      final session = Session(user: user, token: token);
      unawaited(_confirm(tools, session));
      return session;
    }

    try {
      final user = await _api(tools, token).me();
      await _claimSaved(tools, user);
      await _rememberUser(tools, user);
      tools.online.set(online: true);
      return Session(user: user, token: token);
    } on SignedOutException {
      // The server has forgotten this sign-in, so the token is useless.
      // The account's downloads wait for it, as after signing out.
      await _leave(tools);
      tools.ended.set(ended: true);
      return null;
    }
  }

  /// Asks the server whether it still accepts [session], restored from
  /// what was remembered: if not, it ends, and the sign-in page says so.
  /// Who it is may have changed meanwhile, as an administrator can make an
  /// account one, or no longer one. Without the server it stays as it is,
  /// and the app is offline.
  Future<void> _confirm(_Tools tools, Session session) async {
    User? user;
    ServerException? failure;
    try {
      user = await _api(tools, session.token).me();
    } on ServerException catch (error) {
      failure = error;
    }
    // Asked as the restored sign-in was being put in place: it is by now,
    // unless something else has happened since.
    if (!ref.mounted) return;
    try {
      await future;
    } on Object {
      return;
    }
    if (failure is SignedOutException) {
      if (_stillIs(session)) await expire();
      return;
    }
    if (failure is ServerUnreachableException) {
      await tools.online.unreachable(failure);
      return;
    }
    if (user == null) return;
    tools.online.set(online: true);
    if (!_stillIs(session)) return;
    await _claimSaved(tools, user);
    await _rememberUser(tools, user);
    if (!_stillIs(session)) return;
    if (session.user.isAdmin != user.isAdmin ||
        session.user.username != user.username) {
      state = AsyncData(Session(user: user, token: session.token));
    }
  }

  /// Whether [session] is still the one the app is signed in with.
  bool _stillIs(Session session) =>
      ref.mounted && state.value?.identity == session.identity;

  _Tools _tools() => (
    server: ref.read(serverUrlProvider),
    tokens: ref.read(tokenStoreProvider),
    preferences: ref.read(sharedPreferencesProvider),
    offline: ref.read(offlineStoreProvider),
    online: ref.read(onlineProvider.notifier),
    ended: ref.read(sessionEndedProvider.notifier),
    client: ref.read(httpClientProvider),
    deviceName: ref.read(deviceNameProvider),
    cookie: ref.read(cookieSessionProvider),
    keepsDownloads: ref.read(downloadsAvailableProvider),
    now: ref.read(clockProvider),
  );

  static ServerApi _api(_Tools tools, String? token) =>
      ServerApi(baseUrl: tools.server, client: tools.client, token: token);

  /// Who was signed in is kept in ordinary preferences: unlike the token it
  /// is no secret, and it is what lets the app open without the server.
  static String _userKey(Uri server) => 'user:$server';

  static Future<void> _rememberUser(_Tools tools, User user) => tools
      .preferences
      .setString(_userKey(tools.server), jsonEncode(user.toJson()));

  static User? _rememberedUser(_Tools tools) =>
      rememberedUser(tools.preferences, tools.server);

  /// Who was last signed in to [server] on this device, if anyone is
  /// remembered: known before the app has started, and without the server.
  static User? rememberedUser(SharedPreferences preferences, Uri server) {
    final saved = preferences.getString(_userKey(server));
    if (saved == null) return null;
    try {
      return User.fromJson(jsonDecode(saved) as Json);
    } on Object {
      return null;
    }
  }

  Future<void> signIn({
    required String username,
    required String password,
  }) async {
    final tools = _tools();
    final signedIn = await _api(tools, null).signIn(
      username: username,
      password: password,
      deviceName: tools.deviceName,
      cookie: tools.cookie,
    );
    await _begin(tools, signedIn);
  }

  /// Creates the server's first account and signs in as it.
  Future<void> setUp({
    required String username,
    required String password,
  }) async {
    final tools = _tools();
    final signedIn = await _api(tools, null).setUp(
      username: username,
      password: password,
      deviceName: tools.deviceName,
      cookie: tools.cookie,
    );
    await _begin(tools, signedIn);
    if (ref.mounted) ref.invalidate(needsSetupProvider);
  }

  Future<void> _begin(_Tools tools, SignedIn signedIn) async {
    if (signedIn.token case final token?) {
      await tools.tokens.write(tools.server, token);
    }
    // Before anything is shown, so nobody sees what another account saved.
    await _claimSaved(tools, signedIn.user);
    await _rememberUser(tools, signedIn.user);
    if (!ref.mounted) return;
    tools.online.set(online: true);
    tools.ended.set(ended: false);
    state = AsyncData(Session(user: signedIn.user, token: signedIn.token));
  }

  /// Asks the server again who is signed in, as an administrator can make
  /// an account one, or no longer one, at any time. Offline, or if that
  /// fails, it stays as it was.
  Future<void> refreshUser() async {
    final session = state.value;
    if (session == null || !ref.read(onlineProvider)) return;
    final tools = _tools();
    final User user;
    try {
      user = await _api(tools, session.token).me();
    } on SignedOutException {
      // Disabled, deleted or given a new password meanwhile.
      if (ref.mounted && state.value?.identity == session.identity) {
        await expire();
      }
      return;
    } on ServerException {
      return;
    }
    // Someone else may have signed in meanwhile.
    if (!ref.mounted) return;
    final now = state.value;
    if (now == null || now.identity != session.identity) return;
    if (now.user.isAdmin == user.isAdmin &&
        now.user.username == user.username) {
      return;
    }
    state = AsyncData(Session(user: user, token: now.token));
    await _rememberUser(tools, user);
  }

  /// Signs out here and tells the server to forget this sign-in.
  ///
  /// What waits to be sent and is not sent first (see `signOutHere`)
  /// stays, for the account to send when it signs in here again. What is
  /// downloaded to this device for the account stays for
  /// [keptAfterSigningOut], in case it signs in here again, unless
  /// [removeDownloads]. Everything else saved for it goes at once, as does
  /// everything in a web browser, which keeps no downloads.
  ///
  /// A web browser is signed in by a cookie that only the server can make
  /// it forget, so there the server is told first. If it cannot be, this
  /// throws a [ServerException] and the browser stays signed in, to try
  /// again: signed out on the page alone, it would be signed in again the
  /// next time the app opened.
  Future<void> signOut({bool removeDownloads = false}) async {
    final tools = _tools();
    tools.ended.set(ended: false);
    final session = state.value;
    if (tools.cookie && session != null) {
      try {
        await _api(tools, session.token).signOut();
      } on SignedOutException {
        // The server had forgotten it already.
      }
      await _leave(tools, removeSaved: removeDownloads);
      if (ref.mounted) state = const AsyncData(null);
      return;
    }
    await _leave(tools, removeSaved: removeDownloads);
    if (ref.mounted) state = const AsyncData(null);
    if (session == null) return;
    try {
      // A browser is told to forget its cookie, too.
      await _api(tools, session.token).signOut();
    } on ServerException {
      // Signed out on this device either way. If the server could not be
      // told, its record of this sign-in lingers until it is told again.
    }
  }

  /// Called when the server rejects the token: there is nothing left to
  /// sign out of, only a dead token to drop. The account's downloads stay
  /// as when signing out, since it is most often the same person who signs
  /// in again, as after changing their password elsewhere.
  Future<void> expire() async {
    final tools = _tools();
    // Not for a request that outlasted signing out, refused for that.
    if (state.value != null) tools.ended.set(ended: true);
    await _leave(tools);
    // The app may have been closed, or the server changed, in the meantime.
    if (ref.mounted) state = const AsyncData(null);
  }

  /// Drops the token, the remembered user, and what is saved for the
  /// account but its downloads, which are noted as left, and what waits to
  /// be sent. The downloads go as well if [removeSaved], if this device
  /// keeps no downloads, or if it is not known whose they are.
  static Future<void> _leave(_Tools tools, {bool removeSaved = false}) async {
    await tools.tokens.delete(tools.server);
    await tools.preferences.remove(_userKey(tools.server));
    final owner = OfflineOwner.read(tools.preferences);
    if (removeSaved || !tools.keepsDownloads || owner == null) {
      await _removeSaved(tools);
      return;
    }
    // A request from before signing out can still come back refused.
    if (owner.leftAt != null) return;
    await Outbox.keptThrough(
      tools.offline,
      () => Downloads.keepOnlyDownloads(tools.offline),
    );
    final tracks = (await tools.offline.savedTracks()).length;
    await owner.signedOut(tools.now(), tracks: tracks).write(tools.preferences);
  }

  /// Makes what is saved on this device [user]'s, removing first whatever
  /// another account left.
  static Future<void> _claimSaved(_Tools tools, User user) async {
    // Nothing outlasts signing out where nothing is downloaded.
    if (!tools.keepsDownloads) return;
    final owner = OfflineOwner.read(tools.preferences);
    final theirs = owner?.isOf(tools.server, user) ?? false;
    // With nobody noted, what is saved dates from before the app noted
    // whose it is, so it can only be the signed-in account's: signing out
    // used to remove everything.
    if (owner != null && !theirs) await tools.offline.clear();
    if (!theirs || owner?.leftAt != null) {
      await OfflineOwner.of(tools.server, user).write(tools.preferences);
    }
  }

  /// Removes what an account left once it has been kept long enough.
  static Future<void> _dropWhatWasLeftLongAgo(_Tools tools) async {
    final until = OfflineOwner.read(tools.preferences)?.keptUntil;
    if (until != null && !tools.now().isBefore(until)) {
      await _removeSaved(tools);
    }
  }

  /// Removes everything saved but what waits to be sent, which is for the
  /// account it was made by to send, whenever it signs in here again.
  static Future<void> _removeSaved(_Tools tools) async {
    await Outbox.keptThrough(tools.offline, tools.offline.clear);
    await OfflineOwner.forget(tools.preferences);
  }
}
