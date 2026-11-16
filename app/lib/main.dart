import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/src/rust/frb_generated.dart';
import 'package:modulo/system/start_system_media_session.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await RustLib.init();
  final preferences = await SharedPreferences.getInstance();
  final systemMedia = await startSystemMediaSession();
  // The app's own data folder, which the system does not clear on a whim the
  // way it may clear a cache folder: downloads are meant to stay.
  final dataFolder = await getApplicationSupportDirectory();

  runApp(
    ProviderScope(
      // A failed request shows its error with a "Try again" button instead
      // of being retried behind the person's back.
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        systemMediaSessionProvider.overrideWithValue(systemMedia),
        tokenStoreProvider.overrideWithValue(createTokenStore(preferences)),
        offlineStoreProvider.overrideWithValue(
          FileOfflineStore(Directory('${dataFolder.path}/offline')),
        ),
      ],
      child: const ModuloApp(),
    ),
  );
}
