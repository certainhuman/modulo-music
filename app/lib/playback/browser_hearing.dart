/// What a web browser says of its sound at one moment, as the web app
/// plays it: a media element heard through the Web Audio API.
///
/// Times are as the browser gives them: seconds for the element's and the
/// context's, milliseconds of `performance.now()` for the page's.
typedef BrowserReading = ({
  /// The element's `currentTime`: where in the song the audio last handed
  /// to the context ends.
  double elementSeconds,

  /// The context's `currentTime`, as it was when it took that audio: the
  /// two move together, a render at a time.
  double contextSeconds,

  /// What `getOutputTimestamp()` says: the context's time being heard, and
  /// when, by `performance.now()`. Both are 0 where the browser can't tell.
  double stampContextSeconds,
  double stampMilliseconds,

  /// `performance.now()` as these were read.
  double nowMilliseconds,

  /// The element's `playbackRate`.
  double rate,

  /// The context's `outputLatency`, where the browser says it.
  double? outputLatencySeconds,
});

/// Works out where in the song the sound heard now is, from what a web
/// browser says.
///
/// The element's own time runs ahead of what is heard by however long the
/// audio takes from the context to the speakers, some tens of milliseconds
/// (more by Bluetooth), and moves in steps of a render, some ten
/// milliseconds. So it is taken as of the context's time it goes with,
/// which `getOutputTimestamp()` says when is heard: a millisecond or so
/// out, in Chrome. Where the browser can't say that, the element's time
/// less `outputLatency` is the best there is, ten milliseconds or so out.
///
/// Changes of rate are kept, as of the context's time they were made at,
/// so that what was handed to the context before a change is reckoned at
/// the rate it was played at.
class BrowserHearing {
  /// How many of the output's timestamps are weighed: the middle one
  /// counts, so that one taken at a bad moment doesn't.
  static const weighed = 9;

  /// Older timestamps than this are not weighed: the output may have
  /// changed, as to other speakers.
  static const freshFor = Duration(seconds: 5);

  /// What the context is ahead of what is heard by, at most, for the
  /// timestamps to be believed.
  static const furthestAhead = 1.0;

  /// The output's timestamps lately: when each was taken by
  /// `performance.now()`, and the page's time, in milliseconds, at which
  /// the context's time 0 is heard.
  final _stamps = <({double at, double zero})>[];

  /// The rate the element played at before the changes kept, and the
  /// changes since, by the context's time each was made at.
  double _rateBefore = 1;
  final _changes = <({double at, double rate})>[];

  double get _rate => _changes.isEmpty ? _rateBefore : _changes.last.rate;

  /// The element plays at [rate] from the context's [contextSeconds] on.
  void rateChanged(double rate, {required double contextSeconds}) {
    if (rate == _rate) return;
    _changes.add((at: contextSeconds, rate: rate));
  }

  /// Where in the song the sound heard at [reading]'s moment is.
  Duration heard(BrowserReading reading) {
    // The browser sets the rate back itself, as when a song is loaded.
    rateChanged(reading.rate, contextSeconds: reading.contextSeconds);
    _forgetBefore(reading.contextSeconds - 2);
    final heardContext = _heardContext(reading);
    final double played;
    if (heardContext != null) {
      played = _playedBetween(heardContext, reading.contextSeconds);
    } else {
      played = reading.rate * (reading.outputLatencySeconds ?? 0);
    }
    return Duration(
      microseconds: ((reading.elementSeconds - played) * 1e6).round(),
    );
  }

  /// The context's time being heard at [reading]'s moment, where the
  /// output's timestamps can say.
  double? _heardContext(BrowserReading reading) {
    final now = reading.nowMilliseconds;
    if (reading.stampMilliseconds > 0 && reading.stampContextSeconds > 0) {
      _stamps.add((
        at: now,
        zero: reading.stampMilliseconds - reading.stampContextSeconds * 1000,
      ));
      if (_stamps.length > weighed) _stamps.removeAt(0);
    }
    final fresh = freshFor.inMicroseconds / 1000;
    final zeros = [
      for (final stamp in _stamps)
        if (now - stamp.at <= fresh) stamp.zero,
    ];
    if (zeros.isEmpty) return null;
    zeros.sort();
    final heard = (now - zeros[zeros.length ~/ 2]) / 1000;
    final ahead = reading.contextSeconds - heard;
    // A render's step behind at most, as the context's time is the end of
    // the last one; never as far ahead as a second.
    if (ahead < -0.025 || ahead > furthestAhead) return null;
    return heard;
  }

  /// How far the song moved while the context's time went from [from] to
  /// [to], at the rates it played at.
  double _playedBetween(double from, double to) {
    var rate = _rateBefore;
    var at = from;
    var played = 0.0;
    for (final change in _changes) {
      if (change.at <= from) {
        rate = change.rate;
        continue;
      }
      if (change.at >= to) break;
      played += (change.at - at) * rate;
      at = change.at;
      rate = change.rate;
    }
    return played + (to - at) * rate;
  }

  /// Forgets changes of rate made before the context's [seconds], the
  /// rate they left kept.
  void _forgetBefore(double seconds) {
    while (_changes.length > 1 && _changes[1].at <= seconds) {
      _rateBefore = _changes.removeAt(0).rate;
    }
    if (_changes.length == 1 && _changes.first.at <= seconds) {
      _rateBefore = _changes.removeAt(0).rate;
    }
  }
}
