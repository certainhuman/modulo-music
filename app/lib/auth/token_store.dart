import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/src/rust/api/credentials.dart' as rust;
import 'package:shared_preferences/shared_preferences.dart';

/// Where the app keeps the token that proves it is signed in to a server.
///
/// Only the token is kept. The password is sent once, to sign in, and never
/// stored.
abstract interface class TokenStore {
  Future<String?> read(Uri server);

  Future<void> write(Uri server, String token);

  Future<void> delete(Uri server);
}

/// The right store for the platform the app is running on.
TokenStore createTokenStore(SharedPreferences preferences) {
  if (!rust.credentialStoreAvailable()) {
    return PreferencesTokenStore(preferences);
  }
  // An iPhone's preferences are the app's own, as an Android phone's are,
  // so they can stand in when the Keychain can't be used.
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return CredentialTokenStore(fallback: PreferencesTokenStore(preferences));
  }
  return const CredentialTokenStore();
}

/// The operating system's credential store, as the Rust bridge reaches it.
/// Each call throws [AnyhowException] when the store can't be used.
class SystemCredentials {
  const SystemCredentials();

  Future<String?> read(String account) => rust.credentialRead(account: account);

  Future<void> write(String account, String secret) =>
      rust.credentialWrite(account: account, secret: secret);

  Future<void> delete(String account) =>
      rust.credentialDelete(account: account);
}

/// Keeps tokens in the operating system's credential store, through the
/// Rust bridge: the Credential Manager on Windows, the Keychain on macOS and
/// iOS, and the Secret Service on Linux. Files in a desktop user's profile
/// can be read by any program that user runs, which is what these stores
/// are for; on iOS the Keychain is where Apple has apps keep secrets.
///
/// Given a [fallback], a token the store would not take is kept there
/// instead, so that a store that fails every time, as the Keychain may for
/// an app run inside another (LiveContainer), still keeps the sign-in from
/// one start to the next. A token there is always the newest: saving one in
/// the store removes it. Without one, as on a computer, a token the store
/// would not take lasts only as long as the app runs.
class CredentialTokenStore implements TokenStore {
  const CredentialTokenStore({
    this.fallback,
    this.system = const SystemCredentials(),
  });

  final TokenStore? fallback;
  final SystemCredentials system;

  @override
  Future<String?> read(Uri server) async {
    final aside = await fallback?.read(server);
    if (aside != null) return aside;
    try {
      return await system.read('$server');
    } on AnyhowException catch (error, stackTrace) {
      // An unreadable credential store, say a Linux desktop without a
      // keyring, means signing in again rather than failing to start.
      _log('read', error, stackTrace);
      return null;
    }
  }

  @override
  Future<void> write(Uri server, String token) async {
    try {
      await system.write('$server', token);
    } on AnyhowException catch (error, stackTrace) {
      // The sign-in still holds for this run of the app, and with a
      // fallback, for the next ones.
      _log('save', error, stackTrace);
      await fallback?.write(server, token);
      return;
    }
    await fallback?.delete(server);
  }

  @override
  Future<void> delete(Uri server) async {
    try {
      await system.delete('$server');
    } on AnyhowException catch (error, stackTrace) {
      _log('delete', error, stackTrace);
    }
    await fallback?.delete(server);
  }

  static void _log(String action, Object error, StackTrace stackTrace) {
    log(
      'Could not $action the sign-in token',
      name: 'modulo.auth',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

/// Keeps tokens in the app's own preferences. Used on Android, where every
/// app's storage is private to it and encrypted with the device, and where
/// the manifest keeps it out of backups; and on iOS when the Keychain can't
/// be used, where the storage is private too, but backed up.
class PreferencesTokenStore implements TokenStore {
  const PreferencesTokenStore(this._preferences);

  final SharedPreferences _preferences;

  static String _key(Uri server) => 'token:$server';

  @override
  Future<String?> read(Uri server) async =>
      _preferences.getString(_key(server));

  @override
  Future<void> write(Uri server, String token) =>
      _preferences.setString(_key(server), token);

  @override
  Future<void> delete(Uri server) => _preferences.remove(_key(server));
}

/// Keeps tokens only for as long as the app runs. Used in tests.
class MemoryTokenStore implements TokenStore {
  MemoryTokenStore([Map<Uri, String>? tokens]) : tokens = {...?tokens};

  final Map<Uri, String> tokens;

  @override
  Future<String?> read(Uri server) async => tokens[server];

  @override
  Future<void> write(Uri server, String token) async => tokens[server] = token;

  @override
  Future<void> delete(Uri server) async => tokens.remove(server);
}

/// Replaced in `main` with the store for the platform.
final tokenStoreProvider = Provider<TokenStore>((ref) => MemoryTokenStore());
