// What is saved shows first and the server is asked behind it. An answer
// that was on its way while the server was being changed, as by a favorite
// that waited to be sent as the app opened, may be from before the change:
// it must not be shown, or saved, in place of what the server has now.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modulo/app.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/server/server_providers.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/offline_restart.dart' show closeApp, paranoidAndroid;

/// A [FakeServer] whose answers about the favorites can be held back once
/// made, as on a slow connection: what they say is from when they were
/// asked for.
class _SlowFavorites extends FakeServer {
  Completer<void>? hold;

  late final http.Client _slow = MockClient((request) async {
    final again = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = request.bodyBytes;
    final response = await http.Response.fromStream(
      await super.client.send(again),
    );
    final held = hold;
    if (held != null &&
        request.method == 'GET' &&
        request.url.path.endsWith('/favorites')) {
      await held.future;
    }
    return response;
  });

  @override
  http.Client get client => _slow;
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

/// Runs the app once so that the favorites, none yet, are saved, and
/// starts it again over what it saved with the server's answers about them
/// held back.
Future<(TestApp, _SlowFavorites)> _reopened(WidgetTester tester) async {
  final server = _SlowFavorites();
  final first = await pumpApp(tester, desktop, server: server);
  await _container(tester).read(favoritesProvider.future);
  await tester.pumpAndSettle();
  expect(first.offline.documents, contains('favorites'));
  await closeApp(tester);

  server.hold = Completer<void>();
  final app = await pumpApp(
    tester,
    desktop,
    server: server,
    prepare: (app) async =>
        app.offline.documents.addAll(first.offline.documents),
  );
  // The saved copy, at once, with the server asked behind it.
  expect(await _container(tester).read(favoritesProvider.future), isEmpty);
  return (app, server);
}

Future<void> _expectFavorite(WidgetTester tester, TestApp app) async {
  final shown = await _container(tester).read(favoritesProvider.future);
  expect([for (final listed in shown) listed.track.id], [paranoidAndroid]);
  expect(
    jsonEncode(app.offline.documents['favorites']),
    contains(paranoidAndroid),
  );
}

void main() {
  testWidgets('an answer asked for before a favorite was made, and come '
      'after, is not shown or saved in place of it', (tester) async {
    final (app, server) = await _reopened(tester);

    await _container(tester)
        .read(serverApiProvider)
        .addFavorite(paranoidAndroid);
    server.hold!.complete();
    server.hold = null;
    await tester.pumpAndSettle();

    await _expectFavorite(tester, app);
  });

  testWidgets('nor when the favorites were asked for again meanwhile, as '
      'after sending what waited', (tester) async {
    final (app, server) = await _reopened(tester);

    await _container(tester)
        .read(serverApiProvider)
        .addFavorite(paranoidAndroid);
    // As the outbox does once the server has taken a favorite.
    _container(tester).invalidate(favoritesProvider);
    await tester.pump();
    server.hold!.complete();
    server.hold = null;
    await tester.pumpAndSettle();

    await _expectFavorite(tester, app);
  });
}
