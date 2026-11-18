import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/destination.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

const desktop = Size(1280, 800);
const phone = Size(400, 800);

/// The server the app talks to until told otherwise.
final defaultServer = Uri.parse(defaultServerUrl);

void resize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
}

/// The real app, wired to a fake server, audio engine and token store.
class TestApp {
  TestApp(this.server);

  final FakeServer server;
  final engine = FakeEngine();
  final tokens = MemoryTokenStore();

  /// What the app has saved for use without the server.
  final offline = MemoryOfflineStore();
  late final SharedPreferences preferences;
}

/// What the app keeps, once signed in, about who that was.
const rememberedAdmin = '{"id":"user-1","username":"admin","is_admin":true}';

/// Starts the app at [size].
///
/// By default it starts signed in as the fake server's administrator, the
/// way the app starts on a device that has been used before. Pass a
/// different [token], or `null` to start signed out. [prepare] can put
/// things into the app's stores before it starts.
Future<TestApp> pumpApp(
  WidgetTester tester,
  Size size, {
  FakeServer? server,
  String? token = FakeServer.adminToken,
  bool rememberUser = true,
  Future<void> Function(TestApp app)? prepare,
  Destination start = Destination.library,
}) async {
  resize(tester, size);
  addTearDown(tester.view.reset);

  final app = TestApp(server ?? FakeServer());
  if (token != null) app.tokens.tokens[defaultServer] = token;
  SharedPreferences.setMockInitialValues({
    // A device that has signed in before also remembers who as.
    if (token == FakeServer.adminToken && rememberUser)
      'user:$defaultServer': rememberedAdmin,
  });
  app.preferences = await SharedPreferences.getInstance();
  await prepare?.call(app);

  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        // The real provider calls into the native library, which is not
        // loaded in widget tests.
        coreVersionProvider.overrideWithValue('9.9.9-test'),
        sharedPreferencesProvider.overrideWithValue(app.preferences),
        httpClientProvider.overrideWithValue(app.server.client),
        playbackEngineProvider.overrideWithValue(app.engine),
        tokenStoreProvider.overrideWithValue(app.tokens),
        offlineStoreProvider.overrideWithValue(app.offline),
        deviceNameProvider.overrideWithValue('test device'),
        // Most tests are about the library, so they start there; the app
        // itself starts at Home.
        startingDestinationProvider.overrideWithValue(start),
      ],
      child: const ModuloApp(),
    ),
  );
  await tester.pumpAndSettle();
  return app;
}

/// A text field, found by its label.
Finder field(String label) => find.widgetWithText(TextField, label);

/// A destination in the desktop sidebar, found by its label.
Finder inRail(String label) => find.descendant(
  of: find.byType(NavigationRail),
  matching: find.text(label),
);

Future<void> openSettings(WidgetTester tester) async {
  await tester.tap(inRail('Settings'));
  await tester.pumpAndSettle();
}
