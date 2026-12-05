import 'package:flutter/painting.dart';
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

  /// What a preview of the moment [at] shows, as the seek bar's does: the
  /// line shown as sung then, and which of its words is sung then (-1 for
  /// none yet). `null` before the first line and without timed lines.
  static ({LyricLine line, int word})? previewAt(
    List<LyricLine>? lines,
    Duration at,
  ) {
    if (lines == null || lines.isEmpty) return null;
    final index = lineAt(lines, at);
    if (index < 0) return null;
    final line = lines[index];
    return (line: line, word: wordAt(line, at));
  }

  /// [line]'s words to draw, [word] in [accent]; ♪ for a pause.
  static List<InlineSpan> spans(LyricLine line, int word, Color accent) {
    final words = line.words;
    if (line.text.isEmpty) return const [TextSpan(text: '♪')];
    if (words == null) return [TextSpan(text: line.text)];
    return [
      for (final (index, each) in words.indexed)
        TextSpan(
          text: each.text,
          style: index == word ? TextStyle(color: accent) : null,
        ),
    ];
  }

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
