// Where the sign-in token is kept, and what happens when the system's
// credential store can't be used, as the Keychain may not be for an app run
// inside another on iOS (LiveContainer).

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A credential store in memory, which can be made to fail.
class _Credentials implements SystemCredentials {
  final saved = <String, String>{};
  bool failing = false;

  void _check() {
    if (failing) throw AnyhowException('the Keychain is unavailable');
  }

  @override
  Future<String?> read(String account) async {
    _check();
    return saved[account];
  }

  @override
  Future<void> write(String account, String secret) async {
    _check();
    saved[account] = secret;
  }

  @override
  Future<void> delete(String account) async {
    _check();
    saved.remove(account);
  }
}

void main() {
  final server = Uri.parse('http://192.168.1.20:4650');
  late _Credentials credentials;
  late PreferencesTokenStore preferences;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    credentials = _Credentials();
    preferences = PreferencesTokenStore(await SharedPreferences.getInstance());
  });

  group('with a fallback, as on iOS', () {
    CredentialTokenStore store() =>
        CredentialTokenStore(fallback: preferences, system: credentials);

    test('a working store keeps the token, and nothing goes aside', () async {
      await store().write(server, 'token-1');

      expect(credentials.saved, {'$server': 'token-1'});
      expect(await preferences.read(server), isNull);
      expect(await store().read(server), 'token-1');
    });

    test('a store that always fails still keeps the sign-in from one start '
        'to the next', () async {
      credentials.failing = true;
      await store().write(server, 'token-1');

      // The app starting again: a new store over the same preferences.
      expect(await store().read(server), 'token-1');

      await store().delete(server);
      expect(await store().read(server), isNull);
    });

    test('a token put aside wins over an older one in the store', () async {
      await store().write(server, 'token-1');
      credentials.failing = true;
      await store().write(server, 'token-2');
      credentials.failing = false;

      expect(await store().read(server), 'token-2');

      // Once the store takes a token again, the one aside goes.
      await store().write(server, 'token-3');
      expect(await preferences.read(server), isNull);
      expect(await store().read(server), 'token-3');
    });

    test('signing out clears both', () async {
      await store().write(server, 'token-1');
      credentials.failing = true;
      await store().write(server, 'token-2');
      credentials.failing = false;

      await store().delete(server);

      expect(credentials.saved, isEmpty);
      expect(await store().read(server), isNull);
    });
  });

  group('without a fallback, as on a computer', () {
    CredentialTokenStore store() => CredentialTokenStore(system: credentials);

    test('a store that fails means signing in again, not failing', () async {
      credentials.failing = true;
      await store().write(server, 'token-1');

      expect(await store().read(server), isNull);
      await store().delete(server);
      expect(await preferences.read(server), isNull);
    });
  });
}
