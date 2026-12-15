// How far the server's clock is ahead of this device's, from clock frames
// that went there and back.

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/devices/server_clock.dart';

final _here = DateTime.utc(2026, 12, 15, 12);

/// The server's clock, 3.25 s ahead of this device's.
const _ahead = Duration(seconds: 3, microseconds: 250000);

/// A round trip sent at [sentMs] here, [outMs] on the way there and
/// [backMs] on the way back.
void _trip(
  ServerClock clock, {
  required int sentMs,
  required double outMs,
  required double backMs,
}) {
  final sent = _here.add(Duration(milliseconds: sentMs));
  final there = sent.add(Duration(microseconds: (outMs * 1000).round()));
  clock.take(
    sent: sent,
    heard: there.add(Duration(microseconds: (backMs * 1000).round())),
    serverMicros: there.add(_ahead).microsecondsSinceEpoch,
  );
}

void main() {
  test('halfway through an even round trip, the server said its time', () {
    final clock = ServerClock();
    expect(clock.ahead, isNull);
    _trip(clock, sentMs: 0, outMs: 4, backMs: 4);
    expect(clock.ahead, _ahead);
    expect(clock.serverTime(_here), _here.add(_ahead));
    expect(clock.localTime(_here.add(_ahead)), _here);
  });

  test('a trip held up on the way is passed over for a quicker one', () {
    final clock = ServerClock();
    _trip(clock, sentMs: 0, outMs: 2, backMs: 2);
    // Held up 40 ms on the way back: halfway would be 20 ms out.
    _trip(clock, sentMs: 100, outMs: 2, backMs: 42);
    expect(clock.ahead, _ahead);
    expect(clock.quickestTrip, const Duration(milliseconds: 4));
  });

  test('of the quick trips, the latest counts, as the clocks drift apart', () {
    final clock = ServerClock();
    _trip(clock, sentMs: 0, outMs: 2, backMs: 2);
    // Ten seconds later this device's clock has run 2 ms slow: the server
    // is that much further ahead.
    final sent = _here.add(const Duration(seconds: 10));
    final there = sent.add(const Duration(milliseconds: 2));
    clock.take(
      sent: sent,
      heard: there.add(const Duration(milliseconds: 2, microseconds: 400)),
      serverMicros: there
          .add(_ahead + const Duration(milliseconds: 2))
          .microsecondsSinceEpoch,
    );
    expect(
      clock.ahead!.inMicroseconds,
      closeTo((_ahead + const Duration(milliseconds: 2)).inMicroseconds, 200),
    );
  });

  test('told the time in passing, it goes by that until a round trip', () {
    final clock = ServerClock()
      ..roughly(server: _here.add(const Duration(seconds: 4)), heard: _here);
    expect(clock.ahead, const Duration(seconds: 4));
    _trip(clock, sentMs: 0, outMs: 3, backMs: 3);
    expect(clock.ahead, _ahead);

    clock.forget();
    expect(clock.ahead, isNull);
    expect(clock.trips, 0);
  });

  test('only so many trips are remembered', () {
    final clock = ServerClock();
    // A very quick one, long ago, then slower ones: once it is forgotten,
    // the quickest of those left counts.
    _trip(clock, sentMs: 0, outMs: 0.5, backMs: 0.5);
    for (var trip = 1; trip <= ServerClock.remembered; trip++) {
      _trip(clock, sentMs: trip * 5000, outMs: 10, backMs: 30);
    }
    expect(clock.trips, ServerClock.remembered);
    expect(clock.quickestTrip, const Duration(milliseconds: 40));
    expect(
      clock.ahead,
      _ahead - const Duration(milliseconds: 10),
      reason: 'halfway is 10 ms after the server said its time',
    );
  });
}
