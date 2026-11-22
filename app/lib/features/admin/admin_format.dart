// Numbers, sizes and times as Administration says them.

const _shortMonths = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// A number with its thousands marked: "12,480".
String formatCount(int count) => count.toString().replaceAllMapped(
  RegExp(r'(\d)(?=(\d{3})+$)'),
  (digit) => '${digit[1]},',
);

/// [count] of a thing: "1 file", "1,200 files".
String countOf(int count, String one, [String? many]) =>
    '${formatCount(count)} ${count == 1 ? one : many ?? '${one}s'}';

/// A size as file managers say it, a kilobyte being 1,024 bytes: "512 MB",
/// "1.4 TB".
String formatBytes(int bytes) {
  const units = ['bytes', 'KB', 'MB', 'GB', 'TB', 'PB'];
  var size = bytes.toDouble();
  var unit = 0;
  while (size >= 1023.5 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  final shown = unit > 0 && size < 9.95
      ? size.toStringAsFixed(1)
      : size.round().toString();
  return '$shown ${units[unit]}';
}

/// How long something has gone on, roughly: "3 days 4 hours", "12 minutes".
String formatSpan(Duration span) {
  if (span.inMinutes < 1) return 'less than a minute';
  if (span.inHours < 1) return countOf(span.inMinutes, 'minute');
  if (span.inDays < 1) {
    final minutes = span.inMinutes % 60;
    return [
      countOf(span.inHours, 'hour'),
      if (minutes > 0) countOf(minutes, 'minute'),
    ].join(' ');
  }
  final hours = span.inHours % 24;
  return [
    countOf(span.inDays, 'day'),
    if (hours > 0) countOf(hours, 'hour'),
  ].join(' ');
}

/// When something happened, as seen from [now]: "just now", "5 min ago",
/// "3 hr ago", "2 days ago", and from a month back, the day.
String formatAgo(DateTime then, DateTime now) {
  final since = now.difference(then);
  // A server's clock a little ahead of this device's is no reason to speak
  // of the future.
  if (since.inMinutes < 1) return 'just now';
  if (since.inHours < 1) return '${since.inMinutes} min ago';
  if (since.inDays < 1) return '${since.inHours} hr ago';
  if (since.inDays < 30) return '${countOf(since.inDays, 'day')} ago';
  return formatDay(then);
}

/// A day: "3 Nov 2026".
String formatDay(DateTime day) =>
    '${day.day} ${_shortMonths[day.month - 1]} ${day.year}';
