import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/logging/start_logging.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/unavailable_engine.dart';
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
  // Why it can't play, if libmpv did not load: the app opens and says so.
  final cannotPlay = startAudio();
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
        if (cannotPlay != null)
          playbackEngineProvider.overrideWith((ref) {
            final engine = UnavailableEngine(cannotPlay);
            ref.onDispose(engine.dispose);
            return engine;
          }),
      ],
      child: const ModuloApp(),
    ),
  );
}
