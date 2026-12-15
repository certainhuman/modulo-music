import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:media_kit/media_kit.dart' show Player;
// media_kit exports its web player through a conditional export, which
// tools outside a web build resolve to a stub without the media element.
// ignore: implementation_imports
import 'package:media_kit/src/player/web/player/real.dart' show WebPlayer;
import 'package:modulo/playback/browser_hearing.dart';
import 'package:modulo/playback/player_backend_types.dart';
import 'package:web/web.dart' as web;

export 'package:modulo/playback/player_backend_types.dart';

/// A web browser's player has no libmpv under it.
Mpv? mpvOf(Player player) => null;

/// How [player]'s media element is heard, routing it through the Web
/// Audio API.
WebOutput? webOutputFor(Player player) {
  final platform = player.platform;
  return platform is WebPlayer ? _ElementOutput(platform.element) : null;
}

/// Stops [player] calling it a failure when starting a track is cut short.
///
/// A browser rejects the promise of `play()` with an `AbortError` when a
/// pause or another track comes before the sound does, as they do when
/// skipping quickly, and media_kit reports every rejection as an error. A
/// track that cannot play rejects with another name, which still gets
/// through, as do the element's own errors.
void allowInterruptedPlay(Player player) {
  final platform = player.platform;
  if (platform is! WebPlayer) return;
  // Through JavaScript, because media_kit expects what the browser rejected
  // with, which would not survive being thrown again from Dart.
  final JSObject element = platform.element;
  final play = element.getProperty<JSFunction>('play'.toJS);
  final promises = globalContext.getProperty<JSObject>('Promise'.toJS);
  final unlessCutShort = ((JSAny? reason) {
    final cutShort =
        reason.isA<web.DOMException>() &&
        (reason as web.DOMException).name == 'AbortError';
    return cutShort
        ? null
        : promises.callMethod<JSPromise>('reject'.toJS, reason);
  }).toJS;
  element.setProperty(
    'play'.toJS,
    (() {
      final JSObject started = play.callAsFunction(element) as JSPromise;
      return started.callMethod<JSPromise>('catch'.toJS, unlessCutShort);
    }).toJS,
  );
}

class _ElementOutput implements WebOutput {
  _ElementOutput(this._element);

  final web.HTMLMediaElement _element;

  final _hearing = BrowserHearing();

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

  /// How long a browser has to let the sound out: a little, on a page the
  /// person has done nothing on, and longer on one they have, whose
  /// speakers may be waking. Where it will not, it never answers.
  static const _letOutWithin = Duration(milliseconds: 1500);
  static const _wakesWithin = Duration(seconds: 5);

  /// Whether the person has done something on the page. Not every browser
  /// says.
  static bool get _usedPage {
    final navigator = web.window.navigator;
    return (navigator as JSObject).has('userActivation') &&
        navigator.userActivation.hasBeenActive;
  }

  @override
  Future<bool> resume() async {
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
    if (context.state != 'suspended') return true;
    final resumed = context.resume().toDart;
    try {
      await resumed.timeout(_usedPage ? _wakesWithin : _letOutWithin);
    } on TimeoutException {
      // Held back until the page is clicked.
    }
    return context.state == 'running';
  }

  @override
  Duration? heard() {
    final context = _context;
    final element = _element;
    if (context == null ||
        context.state != 'running' ||
        element.paused ||
        element.seeking ||
        element.ended ||
        element.readyState < web.HTMLMediaElement.HAVE_FUTURE_DATA) {
      return null;
    }
    // Not every browser says when its output is heard, nor how long it
    // takes; those that don't are taken to take no time.
    final stamp = (context as JSObject).has('getOutputTimestamp')
        ? context.getOutputTimestamp()
        : null;
    return _hearing.heard((
      elementSeconds: element.currentTime,
      contextSeconds: context.currentTime,
      stampContextSeconds: stamp?.contextTime ?? 0,
      stampMilliseconds: stamp?.performanceTime ?? 0,
      nowMilliseconds: web.window.performance.now(),
      rate: element.playbackRate,
      outputLatencySeconds: (context as JSObject).has('outputLatency')
          ? context.outputLatency
          : null,
    ));
  }

  @override
  void setRate(double rate) {
    // Kept as it is, the pitch is kept by stretching the sound.
    _element.preservesPitch = false;
    // A song loaded next plays at the rate too, as on a computer or phone:
    // a browser sets the rate back to this as it loads one.
    _element.defaultPlaybackRate = rate;
    _element.playbackRate = rate;
    if (_context case final context?) {
      _hearing.rateChanged(rate, contextSeconds: context.currentTime);
    }
  }
}
