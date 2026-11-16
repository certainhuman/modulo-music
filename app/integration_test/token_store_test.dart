// Checks that the platform's real token store keeps, returns and forgets a
// sign-in token: the system credential store on desktop, the app's private
// storage on Android. Run it on each platform:
//
//   flutter test integration_test/token_store_test.dart -d windows

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/src/rust/api/credentials.dart';
import 'package:modulo/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Servers that cannot exist, so the test never touches a real sign-in.
  final server = Uri.parse('http://token-store-test.invalid:1');
  final other = Uri.parse('http://token-store-test.invalid:2');
  late TokenStore store;

  setUpAll(() async {
    await RustLib.init();
    store = createTokenStore(await SharedPreferences.getInstance());
  });

  tearDown(() async {
    await store.delete(server);
    await store.delete(other);
  });

  testWidgets('desktop platforms use the system credential store', (
    tester,
  ) async {
    expect(
      store,
      credentialStoreAvailable()
          ? isA<CredentialTokenStore>()
          : isA<PreferencesTokenStore>(),
    );
  });

  testWidgets('saves, returns and forgets a token per server', (tester) async {
    await store.delete(server);
    expect(await store.read(server), isNull);

    await store.write(server, 'first-token');
    expect(await store.read(server), 'first-token');

    await store.write(server, 'second-token');
    expect(await store.read(server), 'second-token');

    // Tokens belong to the server they were issued by.
    expect(await store.read(other), isNull);
    await store.write(other, 'other-token');
    expect(await store.read(server), 'second-token');

    await store.delete(server);
    expect(await store.read(server), isNull);
    expect(await store.read(other), 'other-token');

    // Forgetting a token that was never saved is fine.
    await store.delete(server);
  });
}
