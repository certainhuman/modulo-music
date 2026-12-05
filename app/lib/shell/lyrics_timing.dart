import 'package:modulo/server/models.dart';

/// Which line of lyrics, and which word of it, is sung at a moment of the
/// song: one answer for everything that shows lyrics, so that the lyrics
/// view and the seek bar's preview always agree.
abstract final class LyricsTiming {
  /// Lines are shown a moment before they are sung, to read along.
  static const ahead = Duration(milliseconds: 250);

  /// How long a word takes to light up once it is sung.
  static const wordFade = Duration(milliseconds: 120);

  /// The line shown as sung at [position]: the last to start by then,
  /// [ahead] of time, or -1 before the first. [lines] are in time order.
  static int lineAt(List<LyricLine> lines, Duration position) =>
      _lastBy(lines.length, (index) => lines[index].time, position + ahead);

  /// The last of [line]'s words to start by [position], or -1 before the
  /// first or for a line without word times.
  static int wordAt(LyricLine line, Duration position) {
    final words = line.words;
    if (words == null) return -1;
    return _lastBy(words.length, (index) => words[index].time, position);
  }

  /// How far [word] has lit up at [position]: 0 before it is sung, rising
  /// to 1 over [fade] once it is.
  static double lit(LyricWord word, Duration position, {Duration? fade}) {
    final since = position - word.time;
    if (since < Duration.zero) return 0;
    final over = fade ?? wordFade;
    if (over <= Duration.zero || since >= over) return 1;
    return since.inMicroseconds / over.inMicroseconds;
  }

  /// The line a preview of the moment [at] shows, as the seek bar's does:
  /// the line shown as sung then, [ahead] of time as the lyrics are, while
  /// it is still being sung ([endOf]). `null` before the first line, between
  /// lines, after the last, and without timed lines.
  static LyricLine? previewAt(List<LyricLine>? lines, Duration at) {
    if (lines == null || lines.isEmpty) return null;
    final index = lineAt(lines, at);
    if (index < 0 || lines[index].text.isEmpty) return null;
    return at < endOf(lines, index) ? lines[index] : null;
  }

  /// How long after its last word a line is still taken to be sung.
  static const linger = Duration(milliseconds: 500);

  /// When the line at [index] has been sung, as near as the lyrics say:
  /// when the next line starts, or sooner, once its words would have been
  /// sung. With word times, its last word is taken to last as long as its
  /// words do on average; without, a word is taken to take
  /// [_eachWithoutTimes]. Either way it lingers a moment after.
  static Duration endOf(List<LyricLine> lines, int index) {
    final line = lines[index];
    final next = index + 1 < lines.length ? lines[index + 1].time : null;
    final words = line.words;
    final Duration sung;
    if (words != null && words.isNotEmpty) {
      final each = words.length > 1
          ? (words.last.time - words.first.time) ~/ (words.length - 1)
          : _eachWithoutTimes;
      sung = words.last.time + _within(each, _shortest, _longest) + linger;
    } else {
      final count = line.text.split(_space).where((w) => w.isNotEmpty).length;
      sung = line.time + _eachWithoutTimes * count + linger;
    }
    return next != null && next < sung ? next : sung;
  }

  static final _space = RegExp(r'\s+');
  static const _eachWithoutTimes = Duration(milliseconds: 600);
  static const _shortest = Duration(milliseconds: 300);
  static const _longest = Duration(milliseconds: 1500);

  static Duration _within(Duration value, Duration low, Duration high) =>
      value < low ? low : (value > high ? high : value);

  /// The last of [count] items, in order of [time], to start by [at], or -1.
  static int _lastBy(int count, Duration Function(int) time, Duration at) {
    var low = 0;
    var high = count;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (time(middle) <= at) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low - 1;
  }
}
