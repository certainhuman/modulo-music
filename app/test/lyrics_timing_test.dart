// Which line is sung when: shown a moment ahead, and, for a preview, only
// while it is still being sung. The lyrics here are invented.

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/lyrics_timing.dart';

Duration _ms(int ms) => Duration(milliseconds: ms);

LyricLine _line(int ms, String text, [List<int>? words]) => LyricLine(
  time: _ms(ms),
  text: text,
  words: words == null
      ? null
      : [
          for (final (index, word) in text.split(' ').indexed)
            LyricWord(time: _ms(words[index]), text: word),
        ],
);

void main() {
  final lines = [
    _line(1000, 'Four words without times'),
    _line(5000, 'Four words with times', [5000, 5600, 6000, 6400]),
    _line(9000, ''),
    _line(9500, 'Close to the next'),
    _line(10000, 'The very last line'),
  ];

  test('a line is shown a moment before it starts', () {
    expect(LyricsTiming.lineAt(lines, _ms(700)), -1);
    expect(LyricsTiming.lineAt(lines, _ms(760)), 0);
    expect(LyricsTiming.lineAt(lines, _ms(4800)), 1);
  });

  test('a line is over when the next starts, or once its words are sung', () {
    // Four words without times: 600 ms each, and a moment after.
    expect(LyricsTiming.endOf(lines, 0), _ms(1000 + 2400 + 500));
    // With times: its last word as long as the others on average.
    expect(LyricsTiming.endOf(lines, 1), _ms(6400 + 500) + _ms(1400) ~/ 3);
    // The next comes first.
    expect(LyricsTiming.endOf(lines, 3), _ms(10000));
    // The last: by its words alone.
    expect(LyricsTiming.endOf(lines, 4), _ms(10000 + 2400 + 500));
  });

  test('a preview shows a line only while it is being sung', () {
    LyricLine? at(int ms) => LyricsTiming.previewAt(lines, _ms(ms));
    expect(at(500), isNull);
    expect(at(2000)?.text, 'Four words without times');
    expect(at(4500), isNull);
    expect(at(5800)?.text, 'Four words with times');
    expect(at(8000), isNull);
    // A pause is no line.
    expect(at(9200), isNull);
    expect(at(9700)?.text, 'Close to the next');
    expect(at(12000)?.text, 'The very last line');
    expect(at(13000), isNull);
    expect(LyricsTiming.previewAt(null, _ms(2000)), isNull);
  });
}
