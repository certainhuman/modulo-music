import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/playback/stream_quality.dart';

import 'support/app_harness.dart';

/// Kbps measured as [kbps], as one part of a second's worth arriving.
void _measure(QualityPolicy policy, double kbps) =>
    policy.measured((kbps * 1000 / 8).round(), const Duration(seconds: 1));

void main() {
  group('the most kbps asked for', () {
    test('is fixed by Original, High and Low', () {
      final policy = QualityPolicy();
      _measure(policy, 100000);
      expect((policy..quality = StreamQuality.original).ceiling, isNull);
      expect((policy..quality = StreamQuality.high).ceiling, 192);
      expect((policy..quality = StreamQuality.low).ceiling, 96);
      // Stalls change none of them.
      expect(policy.stalled(), isFalse);
      expect(policy.ceiling, 96);
    });

    test('in Auto, is High until audio has arrived, then a third of how '
        'fast it does', () {
      final policy = QualityPolicy();
      expect(policy.ceiling, 192);

      _measure(policy, 300000);
      // As it is, lossless included, on a fast network.
      expect(policy.ceiling, isNull);

      final slower = QualityPolicy();
      _measure(slower, 7000);
      expect(slower.ceiling, 1536);
      final slow = QualityPolicy();
      _measure(slow, 700);
      expect(slow.ceiling, 192);
      final weak = QualityPolicy();
      _measure(weak, 200);
      expect(weak.ceiling, 96);
    });

    test('in Auto, follows the connection without jumping at every part', () {
      final policy = QualityPolicy();
      _measure(policy, 7000);
      _measure(policy, 4000);
      // Weighed with what came before: about 6100 kbps.
      expect(policy.measuredKbps, closeTo(6100, 1));
      expect(policy.ceiling, 1536);
    });

    test('in Auto, steps down when a song stalls, to High then Low, for '
        'ten minutes after the last stall', () {
      var now = DateTime(2026, 11, 27, 9);
      final policy = QualityPolicy(now: () => now);
      _measure(policy, 7000);

      expect(policy.stalled(), isTrue);
      expect(policy.ceiling, 192);
      expect(policy.stalled(), isTrue);
      expect(policy.ceiling, 96);
      // Nothing lower.
      expect(policy.stalled(), isFalse);
      expect(policy.ceiling, 96);

      now = now.add(const Duration(minutes: 9));
      expect(policy.ceiling, 96);
      now = now.add(const Duration(minutes: 2));
      expect(policy.ceiling, 1536);
    });

    test('in Auto, a stall when the connection already asks for High steps '
        'to Low', () {
      final policy = QualityPolicy();
      _measure(policy, 700);
      expect(policy.stalled(), isTrue);
      expect(policy.ceiling, 96);
    });
  });

  testWidgets('the setting is in Settings, remembered, and played by', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await openSettings(tester);

    expect(find.text('Streaming quality'), findsOneWidget);
    expect(find.text('Lowered when the connection is slow.'), findsOneWidget);
    expect(app.engine.quality, StreamQuality.auto);

    await tester.ensureVisible(find.text('Low'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Low'));
    await tester.pumpAndSettle();
    expect(app.preferences.getString('stream_quality'), 'low');
    expect(find.text('At most 96 kbps.'), findsOneWidget);
    expect(app.engine.quality, StreamQuality.low);
  });
}
