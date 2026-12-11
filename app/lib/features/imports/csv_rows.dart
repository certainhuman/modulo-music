import 'dart:convert';

/// Splits CSV text that arrives in pieces into rows of fields.
///
/// Fields may be quoted, and a quoted field may hold commas, line breaks and
/// doubled quotes. Lines end in LF, CRLF or CR. A line with nothing on it is
/// an empty row. What is not quite CSV is read as best it can be, never
/// refused: a quote in the middle of a bare field is kept as it is.
final class CsvSplitter {
  static const _quote = 0x22;
  static const _comma = 0x2C;
  static const _lf = 0x0A;
  static const _cr = 0x0D;
  static const _byteOrderMark = 0xFEFF;

  /// The field being read, up to the piece now being read.
  final _pending = StringBuffer();
  var _row = <String>[];

  /// Within a quoted field.
  var _quoted = false;

  /// The last unit was a quote within a quoted field: its end, or the first
  /// of two that stand for one.
  var _afterQuote = false;

  /// Whether the row has anything on it yet, be it only an empty quoted
  /// field or a comma.
  var _any = false;
  var _afterCr = false;
  var _started = false;

  /// Takes the next piece of text, and gives the rows it completes.
  List<List<String>> add(String chunk) {
    final rows = <List<String>>[];
    final length = chunk.length;
    if (length == 0) return rows;
    var start = 0;
    var i = 0;
    if (!_started) {
      _started = true;
      if (chunk.codeUnitAt(0) == _byteOrderMark) start = i = 1;
    }

    void endField() {
      _pending.write(chunk.substring(start, i));
      _row.add(_pending.toString());
      _pending.clear();
      start = i + 1;
    }

    void endRow() {
      final blank = !_any && _row.isEmpty && _pending.isEmpty && start == i;
      if (blank) {
        rows.add(const []);
        start = i + 1;
      } else {
        endField();
        rows.add(_row);
        _row = <String>[];
      }
      _any = false;
    }

    for (; i < length; i++) {
      final unit = chunk.codeUnitAt(i);
      if (_quoted) {
        if (!_afterQuote) {
          if (unit == _quote) {
            _pending.write(chunk.substring(start, i));
            start = i + 1;
            _afterQuote = true;
          }
          continue;
        }
        _afterQuote = false;
        if (unit == _quote) {
          // Two quotes are one: this one is kept.
          start = i;
          continue;
        }
        // The quotes have closed; what follows is read as bare.
        _quoted = false;
        start = i;
      }
      final afterCr = _afterCr;
      _afterCr = false;
      switch (unit) {
        case _comma:
          endField();
          _any = true;
        case _lf:
          if (afterCr) {
            // The second half of a CRLF, whose row has ended.
            start = i + 1;
          } else {
            endRow();
          }
        case _cr:
          endRow();
          _afterCr = true;
        case _quote when _pending.isEmpty && start == i:
          _quoted = true;
          _any = true;
          start = i + 1;
        default:
          _any = true;
      }
    }
    if (start < length) _pending.write(chunk.substring(start));
    return rows;
  }

  /// The last row, if the text did not end with a line break.
  List<List<String>> close() {
    if (!_any && _row.isEmpty && _pending.isEmpty) return const [];
    _row.add(_pending.toString());
    _pending.clear();
    final last = _row;
    _row = <String>[];
    _any = false;
    _quoted = false;
    _afterQuote = false;
    return [last];
  }
}

/// The rows of a CSV file read as a stream, so that one of any size is
/// never held whole.
Stream<List<String>> csvRows(Stream<List<int>> bytes) async* {
  final splitter = CsvSplitter();
  final text = bytes.transform(const Utf8Decoder(allowMalformed: true));
  await for (final chunk in text) {
    for (final row in splitter.add(chunk)) {
      yield row;
    }
  }
  for (final row in splitter.close()) {
    yield row;
  }
}

/// The rows of CSV [text].
List<List<String>> csvRowsOf(String text) {
  final splitter = CsvSplitter();
  return [...splitter.add(text), ...splitter.close()];
}

/// Finds columns of a CSV by what its header calls them, whatever the
/// case, spacing or punctuation.
final class CsvHeader {
  CsvHeader(List<String> header)
    : _places = {
        for (final (index, name) in header.indexed) plain(name): index,
      };

  final Map<String, int> _places;

  /// [name] in lower case with only its letters and digits: how names are
  /// compared.
  static String plain(String name) =>
      name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');

  /// Where the first of [names] the header has is, or `null`.
  int? column(List<String> names) {
    for (final name in names) {
      final place = _places[plain(name)];
      if (place != null) return place;
    }
    return null;
  }

  /// Whether the header has any of [names].
  bool has(List<String> names) => column(names) != null;
}

/// The field at [column] of [row], trimmed: `null` when the row is too
/// short, the column is not there, or the field is empty.
String? csvField(List<String> row, int? column) {
  if (column == null || column >= row.length) return null;
  final field = row[column].trim();
  return field.isEmpty ? null : field;
}
