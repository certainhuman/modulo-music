import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

PlayReport play(int n) => PlayReport(
  trackId: 'track-$n',
  playedAt: DateTime.utc(2026, 1, 1, 0, n),
  listened: const Duration(seconds: 60),
);

final _server = Uri.parse('http://server.test');

/// Signed in as [user] on [_server], without asking it.
class _SignedIn extends SessionController {
  _SignedIn(this.user);

  final String? user;

  @override
  Future<Session?> build() async => switch (user) {
    final user? => Session(
      user: User(id: user, username: user, isAdmin: false),
      token: 'token',
    ),
    null => null,
  };
}

/// An outbox that sends to a server answering with [answer], online or not,
/// signed in as [user], or signed out.
Future<ProviderContainer> outboxSendingTo(
  Future<http.Response> Function(http.Request request) answer, {
  required bool online,
  OfflineStore? offline,
  String? user = 'user-1',
}) async {
  final container = ProviderContainer(
    overrides: [
      sessionProvider.overrideWith(() => _SignedIn(user)),
      serverUrlProvider.overrideWithBuild((ref, notifier) => _server),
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
  await container.read(sessionProvider.future);
  return container;
}

Future<http.Response> taken(http.Request request) async =>
    http.Response('{"recorded": 1}', 200);

void main() {
  test('what is added at the same moment is all kept', () async {
    final offline = MemoryOfflineStore();
    final container = await outboxSendingTo(
      taken,
      online: false,
      offline: offline,
    );
    final outbox = container.read(outboxProvider.notifier);

    await Future.wait([outbox.add(play(1)), outbox.add(play(2))]);

    expect(await container.read(outboxProvider.future), hasLength(2));
    final saved = await offline.readDocument('outbox');
    expect(saved!['items'], hasLength(2));
  });

  test('what is added while sending is sent too', () async {
    final sent = <String>[];
    final first = Completer<void>();
    final container = await outboxSendingTo((request) async {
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
    final container = await outboxSendingTo((request) async {
      asked++;
      // The server's own failure: a proxy's page in its place would mean
      // the server cannot be reached, and waits for the app to find it.
      return failing
          ? http.Response(
              '{"error": {"code": "internal", "message": "broken"}}',
              500,
            )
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
    final container = await outboxSendingTo(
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

  group('belongs to an account', () {
    Map<String, Object?> left(String? user, List<PlayReport> plays) => {
      if (user != null) ...{'server': '$_server', 'user_id': user},
      'items': [for (final play in plays) play.toJson()],
    };

    test('and is saved as its', () async {
      final offline = MemoryOfflineStore();
      final container = await outboxSendingTo(
        taken,
        online: false,
        offline: offline,
      );

      await container.read(outboxProvider.notifier).add(play(1));

      expect(
        await offline.readDocument(Outbox.document),
        left('user-1', [play(1)]),
      );
    });

    test('which sends what it left as soon as it is signed in', () async {
      final sent = <String>[];
      final offline = MemoryOfflineStore();
      await offline.writeDocument(Outbox.document, left('user-1', [play(1)]));

      final container = await outboxSendingTo(
        (request) async {
          sent.add(request.body);
          return taken(request);
        },
        online: true,
        offline: offline,
      );
      container.listen(outboxProvider, (_, _) {});
      await pumpEventQueue();

      expect(sent, [contains('track-1')]);
      expect(await container.read(outboxProvider.future), isEmpty);
    });

    test(
      'and what was saved before it said whose is the one signed in',
      () async {
        final sent = <String>[];
        final offline = MemoryOfflineStore();
        await offline.writeDocument(Outbox.document, left(null, [play(1)]));

        final container = await outboxSendingTo(
          (request) async {
            sent.add(request.body);
            return taken(request);
          },
          online: true,
          offline: offline,
        );
        container.listen(outboxProvider, (_, _) {});
        await pumpEventQueue();

        expect(sent, [contains('track-1')]);
      },
    );

    test('so what another account left is dropped, not sent', () async {
      final sent = <String>[];
      final offline = MemoryOfflineStore();
      await offline.writeDocument(Outbox.document, left('user-2', [play(1)]));

      final container = await outboxSendingTo(
        (request) async {
          sent.add(request.body);
          return taken(request);
        },
        online: true,
        offline: offline,
      );
      container.listen(outboxProvider, (_, _) {});
      await pumpEventQueue();

      expect(sent, isEmpty);
      expect(await container.read(outboxProvider.future), isEmpty);
      expect(await offline.readDocument(Outbox.document), isNull);
    });

    test('and signed out nothing is sent, and what waits stays', () async {
      final sent = <String>[];
      final offline = MemoryOfflineStore();
      await offline.writeDocument(Outbox.document, left('user-1', [play(1)]));

      final container = await outboxSendingTo(
        (request) async {
          sent.add(request.body);
          return taken(request);
        },
        online: true,
        offline: offline,
        user: null,
      );
      container.listen(outboxProvider, (_, _) {});
      await container.read(outboxProvider.notifier).add(play(2));
      await container.read(outboxProvider.notifier).send();
      await pumpEventQueue();

      expect(sent, isEmpty);
      expect(await container.read(outboxProvider.future), isEmpty);
      expect(
        await offline.readDocument(Outbox.document),
        left('user-1', [play(1)]),
      );
    });
  });

  test('outlasts removing everything else', () async {
    final offline = MemoryOfflineStore();
    await offline.writeDocument(Outbox.document, {'items': <Object>[]});
    await offline.writeDocument('me-albums', {'items': <Object>[]});

    await Outbox.keptThrough(offline, offline.clear);

    expect(offline.documents.keys, [Outbox.document]);
  });

  testWidgets('a last send before leaving gives up after a while', (
    tester,
  ) async {
    final never = Completer<http.Response>();
    final container = await outboxSendingTo(
      (request) => never.future,
      online: false,
    );
    final outbox = container.read(outboxProvider.notifier);
    await outbox.add(play(1));

    var done = false;
    unawaited(outbox.sendBeforeLeaving().then((_) => done = true));
    await tester.pump(Outbox.lastSend - const Duration(milliseconds: 1));
    expect(done, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(done, isTrue);
    expect(container.read(outboxProvider).value, hasLength(1));
    never.complete(http.Response('', 500));
    await tester.pump();
  });

  test('songs left early go to the server with the plays', () async {
    final sent = <String>[];
    final container = await outboxSendingTo((request) async {
      sent.add(request.body);
      return taken(request);
    }, online: false);
    await container.read(outboxProvider.future);
    final outbox = container.read(outboxProvider.notifier);

    await outbox.add(play(1));
    await outbox.add(
      SkipReport(
        trackId: 'track-2',
        startedAt: DateTime.utc(2026, 1, 1, 0, 2),
        listened: const Duration(seconds: 12),
        heard: const Heard(
          utcOffset: Duration(hours: 10),
          source: 'playlist',
          sourceId: 'p1',
        ),
      ),
    );
    container.read(onlineProvider.notifier).set(online: true);
    await outbox.send();

    expect(sent.single, contains('"plays":[{"track_id":"track-1"'));
    expect(
      sent.single,
      contains(
        '"skips":[{"track_id":"track-2","started_at":1767225720000,'
        '"listened_ms":12000,"utc_offset_min":600,"source":"playlist",'
        '"source_id":"p1"}]',
      ),
    );
    expect(await container.read(outboxProvider.future), isEmpty);
  });

  test('what waits keeps all that was heard of it', () {
    final report = PlayReport(
      trackId: 'track-1',
      playedAt: DateTime.utc(2026, 1, 1),
      listened: const Duration(seconds: 200),
      heard: const Heard(
        utcOffset: Duration(hours: -5),
        source: 'artist',
        sourceId: 'a1',
      ),
      ended: PlayReport.finished,
      albumId: 'album-1',
      party: 'host',
      again: true,
    );

    final back = Pending.fromJson(report.toJson());

    expect(back, isA<PlayReport>());
    expect(back!.toJson(), report.toJson());
    expect((back as PlayReport).toServer(), {
      'track_id': 'track-1',
      'played_at': 1767225600000,
      'listened_ms': 200000,
      'utc_offset_min': -300,
      'source': 'artist',
      'source_id': 'a1',
      'ended': 'finished',
      'album_id': 'album-1',
      'party': 'host',
    });
  });

  test('one play the server refuses does not cost the others', () async {
    final sent = <String>[];
    final container = await outboxSendingTo((request) async {
      sent.add(request.body);
      return request.body.contains('track-2')
          ? http.Response(
              '{"error":{"code":"bad_request","message":"impossible"}}',
              400,
            )
          : taken(request);
    }, online: false);
    await container.read(outboxProvider.future);
    final outbox = container.read(outboxProvider.notifier);

    await outbox.add(play(1));
    await outbox.add(play(2));
    await outbox.add(play(3));
    container.read(onlineProvider.notifier).set(online: true);
    await outbox.send();

    // All three together, refused; then in halves, down to the one it
    // refuses, which alone is dropped.
    expect(sent, hasLength(5));
    expect(sent[1], allOf(contains('track-1'), isNot(contains('track-2'))));
    expect(sent.last, allOf(contains('track-3'), isNot(contains('track-2'))));
    expect(await container.read(outboxProvider.future), isEmpty);
  });

  test('more told of a play still waiting takes its place', () async {
    final sent = <String>[];
    final container = await outboxSendingTo((request) async {
      sent.add(request.body);
      // A server that keeps only the play itself.
      return taken(request);
    }, online: false);
    await container.read(outboxProvider.future);
    final outbox = container.read(outboxProvider.notifier);

    await outbox.add(play(1));
    await outbox.add(
      PlayReport(
        trackId: 'track-1',
        playedAt: DateTime.utc(2026, 1, 1, 0, 1),
        listened: const Duration(seconds: 200),
        ended: PlayReport.finished,
        again: true,
      ),
    );

    final waiting = await container.read(outboxProvider.future);
    expect(waiting, hasLength(1));
    // It stands for the first telling too, so any server takes it.
    expect((waiting.single as PlayReport).again, isFalse);

    container.read(onlineProvider.notifier).set(online: true);
    await outbox.send();
    expect(
      sent.single,
      '{"plays":[{"track_id":"track-1","played_at":1767225660000,'
      '"listened_ms":200000,"ended":"finished"}]}',
    );
  });
}
