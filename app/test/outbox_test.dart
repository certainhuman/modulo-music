import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

PlayReport play(int n) => PlayReport(
  trackId: 'track-$n',
  playedAt: DateTime.utc(2026, 1, 1, 0, n),
  listened: const Duration(seconds: 60),
);

/// An outbox that sends to a server answering with [answer], online or not.
ProviderContainer outboxSendingTo(
  Future<http.Response> Function(http.Request request) answer, {
  required bool online,
  OfflineStore? offline,
}) {
  final container = ProviderContainer(
    overrides: [
      offlineStoreProvider.overrideWithValue(offline ?? MemoryOfflineStore()),
      serverApiProvider.overrideWithValue(
        ServerApi(
          baseUrl: Uri.parse('http://server.test'),
          client: MockClient(answer),
          token: 'token',
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  container.read(onlineProvider.notifier).set(online: online);
  return container;
}

Future<http.Response> taken(http.Request request) async =>
    http.Response('{"recorded": 1}', 200);

void main() {
  test('what is added at the same moment is all kept', () async {
    final offline = MemoryOfflineStore();
    final container = outboxSendingTo(taken, online: false, offline: offline);
    final outbox = container.read(outboxProvider.notifier);

    await Future.wait([outbox.add(play(1)), outbox.add(play(2))]);

    expect(await container.read(outboxProvider.future), hasLength(2));
    final saved = await offline.readDocument('outbox');
    expect(saved!['items'], hasLength(2));
  });

  test('what is added while sending is sent too', () async {
    final sent = <String>[];
    final first = Completer<void>();
    final container = outboxSendingTo((request) async {
      sent.add(request.body);
      if (sent.length == 1) await first.future;
      return taken(request);
    }, online: true);
    await container.read(outboxProvider.future);
    final outbox = container.read(outboxProvider.notifier);

    await outbox.add(play(1));
    await pumpEventQueue();
    await outbox.add(play(2));
    first.complete();
    await pumpEventQueue();

    expect(sent, hasLength(2));
    expect(sent.last, contains('track-2'));
    expect(await container.read(outboxProvider.future), isEmpty);
  });

  testWidgets('a server failing for a while loses nothing', (tester) async {
    var failing = true;
    var asked = 0;
    final container = outboxSendingTo((request) async {
      asked++;
      return failing
          ? http.Response('<html>Bad gateway</html>', 502)
          : taken(request);
    }, online: true);
    await container.read(outboxProvider.future);

    await container.read(outboxProvider.notifier).add(play(1));
    await tester.pump();
    expect(asked, 1);
    expect(container.read(outboxProvider).value, hasLength(1));

    // Asked again a while later, and again after longer.
    await tester.pump(Outbox.retryAfter[0]);
    expect(asked, 2);
    await tester.pump(Outbox.retryAfter[0]);
    expect(asked, 2);
    failing = false;
    await tester.pump(Outbox.retryAfter[1] - Outbox.retryAfter[0]);
    expect(asked, 3);
    expect(container.read(outboxProvider).value, isEmpty);
  });

  test('what the server refuses for good is dropped', () async {
    final container = outboxSendingTo(
      (request) async => http.Response(
        '{"error": {"code": "bad_request", "message": "no such track"}}',
        400,
      ),
      online: true,
    );
    await container.read(outboxProvider.future);

    await container.read(outboxProvider.notifier).add(play(1));
    await pumpEventQueue();

    expect(await container.read(outboxProvider.future), isEmpty);
  });
}
