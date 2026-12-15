/// How far the server's clock is ahead of this device's, worked out from
/// clock frames that went there and back, as NTP does: halfway through
/// the round trip, the server's time was what it said.
///
/// A trip held up on the way is lopsided, so only the quickest are
/// trusted. Of those, the latest wins: two clocks drift apart by some
/// milliseconds a minute, which an older word would miss.
class ServerClock {
  /// How many round trips are remembered.
  static const remembered = 16;

  /// A trip slower than the quickest remembered by more than this, or a
  /// quarter of it if that is more, is taken to have been held up.
  static const heldUpBeyond = Duration(milliseconds: 1);

  final _trips = <_Trip>[];
  Duration? _rough;

  /// How far the server's clock is ahead of this device's, once known.
  Duration? get ahead {
    if (_trips.isEmpty) return _rough;
    final quickest = _trips
        .map((trip) => trip.took)
        .reduce((a, b) => a < b ? a : b);
    final allowed = quickest + _max(heldUpBeyond, quickest ~/ 4);
    return _trips.lastWhere((trip) => trip.took <= allowed).ahead;
  }

  /// The quickest round trip remembered: how far [ahead] may be out.
  Duration? get quickestTrip => _trips.isEmpty
      ? null
      : _trips.map((trip) => trip.took).reduce((a, b) => a < b ? a : b);

  /// How many round trips have come back since [forget].
  int get trips => _trips.length;

  /// The server's time when it is [local] here, once known.
  DateTime? serverTime(DateTime local) => switch (ahead) {
    final ahead? => local.add(ahead),
    null => null,
  };

  /// This device's time when it is [server] there, once known.
  DateTime? localTime(DateTime server) => switch (ahead) {
    final ahead? => server.subtract(ahead),
    null => null,
  };

  /// Takes the server's time as it said it in passing, [heard] here: how
  /// long it was on the way is not known, so a round trip overrules it.
  void roughly({required DateTime server, required DateTime heard}) {
    _rough = server.difference(heard);
  }

  /// Takes a clock frame come back: [sent] and [heard] by this device's
  /// clock, and the server's time as it answered, in microseconds.
  void take({
    required DateTime sent,
    required DateTime heard,
    required int serverMicros,
  }) {
    final took = heard.difference(sent);
    if (took.isNegative) return;
    final halfway = sent.add(took ~/ 2);
    _trips.add(
      _Trip(
        took: took,
        ahead: DateTime.fromMicrosecondsSinceEpoch(serverMicros)
            .difference(halfway),
      ),
    );
    if (_trips.length > remembered) _trips.removeAt(0);
  }

  /// Forgets everything, as on connecting again, maybe to another server.
  void forget() {
    _trips.clear();
    _rough = null;
  }

  static Duration _max(Duration a, Duration b) => a > b ? a : b;
}

class _Trip {
  const _Trip({required this.took, required this.ahead});

  final Duration took;
  final Duration ahead;
}
