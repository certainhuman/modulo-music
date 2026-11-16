import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await RustLib.init();
  final preferences = await SharedPreferences.getInstance();

  runApp(
    ProviderScope(
      // A failed request shows its error with a "Try again" button instead
      // of being retried behind the person's back.
      retry: (_, _) => null,
      overrides: [sharedPreferencesProvider.overrideWithValue(preferences)],
      child: const ModuloApp(),
    ),
  );
}
