import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Used until the person enters their server's address. Matches the
/// server's default bind address when both run on one machine.
const defaultServerUrl = 'http://127.0.0.1:4650';

/// Loaded before the app starts and supplied through an override in `main`.
final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw StateError('sharedPreferencesProvider was not overridden'),
);

/// The server's address when the app has no say in it: in a web browser,
/// the address the app itself was loaded from. `null` where the person
/// chooses.
final fixedServerUrlProvider = Provider<Uri?>((ref) => null);

/// The address of the server the app talks to, remembered between runs.
class ServerUrl extends Notifier<Uri> {
  static const _key = 'server_url';

  @override
  Uri build() {
    if (ref.watch(fixedServerUrlProvider) case final fixed?) return fixed;
    final saved = ref.watch(sharedPreferencesProvider).getString(_key);
    return ServerApi.parseBaseUrl(saved ?? '') ?? Uri.parse(defaultServerUrl);
  }

  Future<void> set(Uri url) async {
    state = url;
    await ref.read(sharedPreferencesProvider).setString(_key, url.toString());
  }
}

final serverUrlProvider = NotifierProvider<ServerUrl, Uri>(ServerUrl.new);

final httpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

/// The server as seen before signing in: only what needs no account.
final anonymousApiProvider = Provider<ServerApi>(
  (ref) => ServerApi(
    baseUrl: ref.watch(serverUrlProvider),
    client: ref.watch(httpClientProvider),
  ),
);

/// The server as seen by whoever is signed in. If the server stops accepting
/// the sign-in, the app is signed out and returns to the sign-in page.
/// Counts the times the server was asked to change something, and the
/// times it answered or failed to. What was read from the server while the
/// count moved may be from before a change: see `LibraryRepository`.
class ServerWrites {
  int count = 0;
}

final serverWritesProvider = Provider<ServerWrites>((ref) => ServerWrites());

final serverApiProvider = Provider<ServerApi>(
  (ref) => ServerApi(
    baseUrl: ref.watch(serverUrlProvider),
    client: ref.watch(httpClientProvider),
    // Only the sign-in matters here; watching the whole session would
    // rebuild this, and everything that depends on it, on every refresh.
    token: ref
        .watch(
          sessionProvider.select(
            (session) => (session.value?.identity, session.value?.token),
          ),
        )
        .$2,
    // A request can outlast the sign-in it was made for, as a cover still
    // loading when someone signs out does. What then becomes of it is no
    // business of whoever is signed in now.
    onSignedOut: () {
      if (ref.mounted) ref.read(sessionProvider.notifier).expire();
    },
    onUnreachable: (error) {
      if (ref.mounted) ref.read(onlineProvider.notifier).unreachable(error);
    },
    onWrite: () {
      if (ref.mounted) ref.read(serverWritesProvider).count++;
    },
  ),
);

final serverHealthProvider = FutureProvider<ServerHealth>(
  (ref) => ref.watch(anonymousApiProvider).health(),
);
