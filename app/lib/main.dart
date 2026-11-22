import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/logging/start_logging.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/startup/startup.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  // A log of this run, only when the app is started with --log.
  await startLogging(arguments);
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    await drawBehindSystemBars();
  }
  MediaKit.ensureInitialized();
  final preferences = await SharedPreferences.getInstance();
  // What the app needs from the device, or the browser, it runs on.
  final platform = await platformOverrides(preferences);

  runApp(
    ProviderScope(
      // A failed request shows its error with a "Try again" button instead
      // of being retried behind the person's back.
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        ...platform,
      ],
      child: const ModuloApp(),
    ),
  );
}
