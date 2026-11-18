import 'dart:js_interop';

import 'package:media_kit/media_kit.dart' show Player;
// media_kit exports its web player through a conditional export, which
// tools outside a web build resolve to a stub without the media element.
// ignore: implementation_imports
import 'package:media_kit/src/player/web/player/real.dart' show WebPlayer;
import 'package:modulo/playback/player_backend_types.dart';
import 'package:web/web.dart' as web;

export 'package:modulo/playback/player_backend_types.dart';

/// A web browser's player has no libmpv under it.
Mpv? mpvOf(Player player) => null;

/// The gain of [player], routing its media element through the Web Audio
/// API.
WebGain? webGainFor(Player player) {
  final platform = player.platform;
  return platform is WebPlayer ? _ElementGain(platform.element) : null;
}

class _ElementGain implements WebGain {
  _ElementGain(this._element);

  final web.HTMLMediaElement _element;

  /// Made on the way to playing the first time, after the person has done
  /// something on the page: made any sooner, browsers start it held back
  /// and warn about it.
  web.AudioContext? _context;
  web.GainNode? _gain;
  double _amplitude = 1;

  @override
  void set(double amplitude) {
    _amplitude = amplitude;
    _gain?.gain.value = amplitude;
  }

  @override
  Future<void> resume() async {
    var context = _context;
    if (context == null) {
      context = _context = web.AudioContext();
      final gain = _gain = context.createGain()..gain.value = _amplitude;
      // From now on the element is heard only through the gain. Its audio
      // comes from the same server as the page, so the browser lets the
      // app work with it.
      context.createMediaElementSource(_element).connect(gain);
      gain.connect(context.destination);
    }
    if (context.state == 'suspended') await context.resume().toDart;
  }
}
