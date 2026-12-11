import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/server_providers.dart';

/// How good the audio the server streams is: as it is, or converted to
/// fewer kbps for a connection that cannot carry it as it plays. Songs
/// saved for offline are always as they are.
enum StreamQuality {
  /// Chosen song by song from how fast audio arrives, and lowered when a
  /// song stalls.
  auto,

  /// Always as it is, lossless included.
  original,

  /// At most about 192 kbps: sounds the same as lossless to nearly anyone.
  high,

  /// At most about 96 kbps, for a weak connection.
  low,
}

/// The most kbps the server is asked for, song by song, as the person's
/// [StreamQuality] and the connection say: `?max_kbps=` on the stream
/// routes, where `null` asks for songs as they are.
///
/// In [StreamQuality.auto] it asks for a third of how fast audio has been
/// arriving lately, and High until that is known. A song that stalls lowers
/// it a step, to High and then Low, for [lowered] after the last stall.
class QualityPolicy {
  QualityPolicy({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// The bitrates the server converts to.
  static const highKbps = 192;
  static const lowKbps = 96;

  /// How many times a song's bitrate the connection is to carry.
  static const headroom = 3;

  /// How long a step down after a stall lasts.
  static const lowered = Duration(minutes: 10);

  /// Ceilings in Auto, so that a song's address changes only when the
  /// connection does by a good deal. Over the last, songs come as they are.
  static const _steps = [lowKbps, highKbps, 384, 768, 1536, 3072, 6144];

  /// How much a new measurement counts against the ones before it.
  static const _weight = 0.3;

  StreamQuality quality = StreamQuality.auto;

  /// How fast audio has been arriving lately, in kbps, once measured.
  double? get measuredKbps => _measured;
  double? _measured;

  int? _cap;
  DateTime _capUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// The most kbps to ask for now, or `null` for songs as they are.
  int? get ceiling => switch (quality) {
    StreamQuality.original => null,
    StreamQuality.high => highKbps,
    StreamQuality.low => lowKbps,
    StreamQuality.auto => _lowest(_fromSpeed(), _capNow()),
  };

  int? _fromSpeed() {
    final measured = _measured;
    if (measured == null) return highKbps;
    final carried = measured / headroom;
    if (carried >= _steps.last * 2) return null;
    return _steps.lastWhere((step) => step <= carried, orElse: () => lowKbps);
  }

  int? _capNow() => _now().isBefore(_capUntil) ? _cap : null;

  static int? _lowest(int? a, int? b) =>
      a == null ? b : (b == null ? a : math.min(a, b));

  /// Notes that [bytes] of a song arrived in [took], from its first byte.
  void measured(int bytes, Duration took) {
    if (took <= Duration.zero) return;
    final kbps = bytes * 8 / took.inMicroseconds * 1000;
    final before = _measured;
    _measured = before == null ? kbps : before + (kbps - before) * _weight;
  }

  /// A song stalled: in Auto, asks for a step less from now on, and says
  /// whether there was a step to take.
  bool stalled() {
    if (quality != StreamQuality.auto) return false;
    final now = ceiling;
    final lower = now == null || now > highKbps
        ? highKbps
        : now > lowKbps
        ? lowKbps
        : null;
    if (lower == null) return false;
    _cap = lower;
    _capUntil = _now().add(lowered);
    return true;
  }
}

/// How many kbps songs are asked for at, shared by the player and by what
/// keeps songs to play next (see `SongCache`), so that a song kept is the
/// audio it would have streamed.
final qualityPolicyProvider = Provider<QualityPolicy>((ref) => QualityPolicy());

/// The streaming quality the person chose, remembered between runs.
class StreamQualitySetting extends Notifier<StreamQuality> {
  static const _key = 'stream_quality';

  @override
  StreamQuality build() {
    final saved = ref.watch(sharedPreferencesProvider).getString(_key);
    return StreamQuality.values.firstWhere(
      (quality) => quality.name == saved,
      orElse: () => StreamQuality.auto,
    );
  }

  Future<void> set(StreamQuality quality) async {
    state = quality;
    await ref.read(sharedPreferencesProvider).setString(_key, quality.name);
  }
}

final streamQualityProvider =
    NotifierProvider<StreamQualitySetting, StreamQuality>(
      StreamQualitySetting.new,
    );
