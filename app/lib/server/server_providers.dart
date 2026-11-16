import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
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

/// The address of the server the app talks to, remembered between runs.
class ServerUrl extends Notifier<Uri> {
  static const _key = 'server_url';

  @override
  Uri build() {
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

final serverApiProvider = Provider<ServerApi>(
  (ref) => ServerApi(
    baseUrl: ref.watch(serverUrlProvider),
    client: ref.watch(httpClientProvider),
  ),
);

final serverHealthProvider = FutureProvider<ServerHealth>(
  (ref) => ref.watch(serverApiProvider).health(),
);

final albumsProvider = FutureProvider<List<Album>>(
  (ref) => ref.watch(serverApiProvider).albums(),
);

final albumProvider = FutureProvider.family<AlbumDetail, String>(
  (ref, id) => ref.watch(serverApiProvider).album(id),
);
