// The limits on what the server caches, as Administration shows and sets
// them (docs/persistence.md).

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/features/admin/cache_card.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder get _card => find.byType(CacheCard, skipOffstage: false);

Finder _inCard(Finder finder) => find.descendant(of: _card, matching: finder);

void main() {
  testWidgets('administrators see how much streamed audio is kept, and '
      'step the limits where they are', (tester) async {
    final server = FakeServer();
    await pumpApp(tester, desktop, server: server);
    await openAdministration(tester);
    await scrollTo(tester, find.text('Cache'));

    expect(_inCard(find.text('3.0 GB of 20 GB')), findsOneWidget);
    expect(_inCard(find.text('6 hours')), findsOneWidget);
    expect(_inCard(find.text('30 days')), findsOneWidget);
    expect(_inCard(find.text('20 GB')), findsOneWidget);
    expect(_inCard(find.text('2 GB')), findsOneWidget);

    await tester.tap(_inCard(find.byTooltip('More: 12 hours')));
    await tester.pumpAndSettle();

    expect(server.limitChanges, [
      {
        'stream_keep_hours': 12,
        'popular_keep_days': 30,
        'stream_budget_gb': 20,
        'picture_budget_gb': 2,
      },
    ]);
    expect(_inCard(find.text('12 hours')), findsOneWidget);

    await tester.tap(_inCard(find.byTooltip('Less: 1 GB')));
    await tester.pumpAndSettle();
    expect(server.limitChanges.last['picture_budget_gb'], 1);
    // The fewest there are: nothing less to step to.
    expect(_inCard(find.byTooltip('Less: 0 GB')), findsNothing);
  });

  testWidgets('others are not shown the limits', (tester) async {
    final server = FakeServer()..addAccount('sam', 'sam-password');
    final token = server.startSession('sam');
    await pumpApp(tester, desktop, server: server, token: token);
    await openSettings(tester);

    expect(_card, findsNothing);
    expect(
      server.requests.where((url) => url.path == '/api/v1/admin/limits'),
      isEmpty,
    );
  });
}
