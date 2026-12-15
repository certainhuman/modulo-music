import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The time now, to the microsecond, where the system's clock says it only
/// in steps: Windows gives Dart its time a millisecond at a time, too
/// coarse for devices lining up their sound. A stopwatch carries it on
/// between the system's steps, and it is kept to the system's clock, which
/// may be set meanwhile.
DateTime preciseNow() =>
    DateTime.fromMicrosecondsSinceEpoch(PreciseClock.micros());

/// The time now, to the microsecond (see [preciseNow]). Replaced in tests.
final clockProvider = Provider<DateTime Function()>((ref) => preciseNow);

/// See [preciseNow].
abstract final class PreciseClock {
  static final _stopwatch = Stopwatch()..start();

  /// The system's time when the stopwatch started, in microseconds, found
  /// at a step of the system's clock; `null` until first asked.
  static int? _base;

  /// Further than this from the system's clock, it is put back to it.
  static const _allowed = 2000;

  /// The time it last gave: it never goes back.
  static int _last = 0;

  static int micros() {
    final base = _base ??= _rebase();
    var micros = base + _stopwatch.elapsedMicroseconds;
    final system = DateTime.now().microsecondsSinceEpoch;
    if ((micros - system).abs() > _allowed) {
      micros = (_base = _rebase()) + _stopwatch.elapsedMicroseconds;
    }
    return _last = micros > _last ? micros : _last;
  }

  /// Finds where the stopwatch stands against the system's clock just as
  /// the system's clock steps, which is when it says its time exactly.
  /// Waits a step at most, a millisecond or so.
  static int _rebase() {
    final first = DateTime.now().microsecondsSinceEpoch;
    final until = _stopwatch.elapsedMicroseconds + 20000;
    while (_stopwatch.elapsedMicroseconds < until) {
      final now = DateTime.now().microsecondsSinceEpoch;
      if (now != first) return now - _stopwatch.elapsedMicroseconds;
    }
    // A clock that never stepped: as it is.
    return first - _stopwatch.elapsedMicroseconds;
  }
}
