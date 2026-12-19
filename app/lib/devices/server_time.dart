import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/devices_channel.dart';
import 'package:modulo/devices/server_clock.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/system/precise_clock.dart';

/// The server's clock, as far as it is known here: compared over the
/// devices channel on connecting, and again now and then (see
/// [ServerClock]).
class ServerTime {
  ServerTime(this._ref);

  /// How many times the clocks are compared on connecting, [clockGap]
  /// apart: the quickest round trips are the ones trusted.
  static const clockSamples = 5;
  static const clockGap = Duration(milliseconds: 100);

  /// How often the clocks are compared again while in a listen party, as
  /// two clocks drift apart by some milliseconds a minute; and otherwise.
  static const clockEvery = Duration(seconds: 5);
  static const clockEveryAlone = Duration(minutes: 1);

  final Ref _ref;
  final _clock = ServerClock();

  /// Compares the clocks again now and then.
  Timer? _beat;

  /// The next comparison of the clocks on connecting.
  Timer? _next;

  /// How far the server's clock is ahead of this device's, where it says.
  Duration? get ahead => _clock.ahead;

  /// The same, and the quickest round trip it was found by.
  ({Duration? ahead, Duration? trip}) get compared =>
      (ahead: _clock.ahead, trip: _clock.quickestTrip);

  /// A new connection: the server's word in its welcome, [serverNow] in
  /// milliseconds, heard at [heard], stands until the clocks are compared.
  void welcomed(Object? serverNow, DateTime heard) {
    // Roughly, until the clocks are compared.
    _clock.forget();
    if (serverNow case final num serverNow) {
      _clock.roughly(
        server: DateTime.fromMillisecondsSinceEpoch(serverNow.round()),
        heard: heard,
      );
    }
  }

  /// Compares the clocks [clockSamples] times now, and again every
  /// [clockEvery] while in a listen party, or [clockEveryAlone] otherwise.
  void start() {
    _next?.cancel();
    _send();
    _beatAgain();
  }

  /// Compares them as often as being in a listen party, or not, calls for:
  /// a timer that goes off only when they are compared, rather than every
  /// [clockEvery] to see whether they are to be.
  void _beatAgain() {
    _beat?.cancel();
    final inParty = _ref.read(partyProvider).party != null;
    _beat = Timer.periodic(
      inParty ? clockEvery : clockEveryAlone,
      (_) => _send(),
    );
  }

  /// Joined or left a listen party: compared as often as that calls for,
  /// while they are compared at all. Told by [PlaybackSync].
  void partyChanged() {
    if (_beat?.isActive ?? false) _beatAgain();
  }

  /// Stops comparing them, the channel having closed.
  void stop() {
    _beat?.cancel();
    _beat = null;
    _next?.cancel();
  }

  /// Asks the server its time, saying this device's own to the
  /// microsecond, which comes back as it went.
  void _send() {
    final now = _ref.read(clockProvider)();
    _ref
        .read(devicesChannelProvider)
        .send(jsonEncode({'type': 'clock', 't': now.microsecondsSinceEpoch}));
  }

  /// Takes a clock frame come back, heard at [now]. A server that says its
  /// time only to the millisecond was somewhere in it. Returns how far what
  /// devices said of when they were where they were is to move, as the
  /// server's clock is now known better, if it is known at all.
  Duration? heard(Json frame, DateTime now) {
    final sent = frame['t'];
    final server = switch ((frame['now_us'], frame['now'])) {
      (final num micros, _) => micros.round(),
      (_, final num millis) => millis.round() * 1000 + 500,
      _ => null,
    };
    if (sent is! num || server == null) return null;
    final before = ahead;
    _clock.take(
      sent: DateTime.fromMicrosecondsSinceEpoch(sent.round()),
      heard: now,
      serverMicros: server,
    );
    final after = ahead;
    if (_clock.trips < clockSamples && _next?.isActive != true) {
      _next = Timer(clockGap, _send);
    }
    return before != null && after != null ? before - after : null;
  }
}

final serverTimeProvider = Provider<ServerTime>((ref) {
  final time = ServerTime(ref);
  ref.onDispose(time.stop);
  return time;
});
