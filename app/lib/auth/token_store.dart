import 'dart:developer' as developer;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';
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
TokenStore createTokenStore(SharedPreferences preferences) =>
    rust.credentialStoreAvailable()
    ? const CredentialTokenStore()
    : PreferencesTokenStore(preferences);

/// Keeps tokens in the operating system's credential store, through the
/// Rust bridge: the Credential Manager on Windows, the Keychain on macOS and
/// the Secret Service on Linux. Files in a desktop user's profile can be
/// read by any program that user runs, which is what these stores are for.
class CredentialTokenStore implements TokenStore {
  const CredentialTokenStore();

  @override
  Future<String?> read(Uri server) async {
    try {
      return await rust.credentialRead(account: '$server');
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
      await rust.credentialWrite(account: '$server', secret: token);
    } on AnyhowException catch (error, stackTrace) {
      // The sign-in still holds for this run of the app.
      _log('save', error, stackTrace);
    }
  }

  @override
  Future<void> delete(Uri server) async {
    try {
      await rust.credentialDelete(account: '$server');
    } on AnyhowException catch (error, stackTrace) {
      _log('delete', error, stackTrace);
    }
  }

  static void _log(String action, Object error, StackTrace stackTrace) {
    developer.log(
      'Could not $action the sign-in token',
      name: 'modulo.auth',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

/// Keeps tokens in the app's own preferences. Used on Android, where every
/// app's storage is private to it and encrypted with the device, and where
/// the manifest keeps it out of backups.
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
