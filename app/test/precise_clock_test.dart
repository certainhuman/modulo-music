// The time to the microsecond, between the steps of the system's clock.

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/system/precise_clock.dart';

void main() {
  test('it goes on between the system clock\'s steps, never back, and '
      'keeps to it', () {
    final seen = <int>{};
    var last = preciseNow().microsecondsSinceEpoch;
    final end = DateTime.now().add(const Duration(milliseconds: 30));
    while (DateTime.now().isBefore(end)) {
      final before = DateTime.now().microsecondsSinceEpoch;
      final now = preciseNow().microsecondsSinceEpoch;
      final after = DateTime.now().microsecondsSinceEpoch;
      expect(now, greaterThanOrEqualTo(last));
      // Within the system clock's step, and the time it took to ask.
      expect(now, inInclusiveRange(before - 2000, after + 2000));
      seen.add(now);
      last = now;
    }
    // Many more times than the system's clock says in 30 ms, a millisecond
    // at a time on Windows.
    expect(seen.length, greaterThan(300));
  });
}
