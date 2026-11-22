import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:modulo/auth/device_name.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/offline_store.dart';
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

/// The current sign-in: `null` when signed out.
///
/// At start-up it restores the saved sign-in for the current server and
/// checks that the server still accepts it. If the server cannot be reached,
/// the saved sign-in is taken on trust, so the app opens offline. It is in
/// error only when that is not possible because this device has never
/// completed a sign-in to remember.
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
  http.Client client,
  String deviceName,
  bool cookie,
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
    if (token == null && !tools.cookie) return null;

    try {
      final user = await _api(tools, token).me();
      await _rememberUser(tools, user);
      tools.online.set(online: true);
      return Session(user: user, token: token);
    } on SignedOutException {
      // The server has forgotten this sign-in, so the token is useless, and
      // so is everything saved for the account it belonged to.
      await _forgetEverything(tools);
      return null;
    } on ServerUnreachableException {
      final user = _rememberedUser(tools);
      if (user == null) rethrow;
      tools.online.set(online: false);
      return Session(user: user, token: token);
    }
  }

  _Tools _tools() => (
    server: ref.read(serverUrlProvider),
    tokens: ref.read(tokenStoreProvider),
    preferences: ref.read(sharedPreferencesProvider),
    offline: ref.read(offlineStoreProvider),
    online: ref.read(onlineProvider.notifier),
    client: ref.read(httpClientProvider),
    deviceName: ref.read(deviceNameProvider),
    cookie: ref.read(cookieSessionProvider),
  );

  static ServerApi _api(_Tools tools, String? token) =>
      ServerApi(baseUrl: tools.server, client: tools.client, token: token);

  /// Who was signed in is kept in ordinary preferences: unlike the token it
  /// is no secret, and it is what lets the app open without the server.
  static String _userKey(Uri server) => 'user:$server';

  static Future<void> _rememberUser(_Tools tools, User user) => tools
      .preferences
      .setString(_userKey(tools.server), jsonEncode(user.toJson()));

  static User? _rememberedUser(_Tools tools) {
    final saved = tools.preferences.getString(_userKey(tools.server));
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
    await _rememberUser(tools, signedIn.user);
    if (!ref.mounted) return;
    tools.online.set(online: true);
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

  /// Signs out here and tells the server to forget this sign-in. Everything
  /// saved on this device for the account goes with it.
  Future<void> signOut() async {
    final tools = _tools();
    final session = state.value;
    await _forgetEverything(tools);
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
  /// sign out of, only a dead token and its saved data to drop.
  Future<void> expire() async {
    final tools = _tools();
    await _forgetEverything(tools);
    // The app may have been closed, or the server changed, in the meantime.
    if (ref.mounted) state = const AsyncData(null);
  }

  /// Drops the token, the remembered user, and the saved library and audio,
  /// so the next person to sign in on this device starts clean.
  static Future<void> _forgetEverything(_Tools tools) async {
    await tools.tokens.delete(tools.server);
    await tools.preferences.remove(_userKey(tools.server));
    await tools.offline.clear();
  }
}
