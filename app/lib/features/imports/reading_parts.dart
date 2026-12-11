/// Small readings shared by the readers of each service's export: each
/// takes whatever a file held and gives a value only if it is one.
library;

/// How far this device's clock is from UTC at [at]: what stands for the
/// listener's own, where an export gives only UTC.
Duration offsetHere(DateTime at) =>
    DateTime.fromMillisecondsSinceEpoch(at.millisecondsSinceEpoch)
        .timeZoneOffset;

/// The maps in [value], if it is a list: whatever else is in it is passed
/// over.
Iterable<Map<Object?, Object?>> mapsIn(Object? value) sync* {
  if (value is! List) return;
  for (final item in value) {
    if (item is Map) yield item;
  }
}

/// [value] as text with something in it, or `null`.
String? textOf(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty ? null : text;
}

/// [value] as a moment, read from ISO 8601. One with no zone is UTC.
DateTime? timeOf(Object? value) {
  final text = textOf(value);
  if (text == null) return null;
  final time = DateTime.tryParse(text);
  if (time == null) return null;
  return time.isUtc
      ? time
      : DateTime.utc(
          time.year,
          time.month,
          time.day,
          time.hour,
          time.minute,
          time.second,
          time.millisecond,
        );
}

/// [value] as a length of time in milliseconds, if it is a number that is
/// not less than nothing.
Duration? millisecondsOf(Object? value) {
  if (value is! num || value.isNaN || value < 0) return null;
  return Duration(milliseconds: value.round());
}
