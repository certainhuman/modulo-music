/// Formats a track position or length as `m:ss`, or `h:mm:ss` past an hour.
String formatDuration(Duration duration) {
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (duration.inHours == 0) return '${duration.inMinutes}:$seconds';
  final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
  return '${duration.inHours}:$minutes:$seconds';
}

/// How long a whole album or playlist is, roughly: "53 min", "1 hr 12 min".
String formatLength(Duration duration) {
  final minutes = (duration.inSeconds / 60).round();
  if (minutes < 60) return '$minutes min';
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  return rest == 0 ? '$hours hr' : '$hours hr $rest min';
}

/// How many songs, and for how long if known: "12 songs, 53 min".
String songsAndLength(int count, Duration? length) {
  final songs = count == 1 ? '1 song' : '$count songs';
  return length == null || length == Duration.zero
      ? songs
      : '$songs, ${formatLength(length)}';
}

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// A release date as MusicBrainz gives it, `YYYY`, `YYYY-MM` or
/// `YYYY-MM-DD`, as it is said: "21 May 1997", "May 1997", "1997".
String formatReleaseDate(String date) {
  final parts = date.split('-');
  final month = parts.length > 1 ? int.tryParse(parts[1]) : null;
  final day = parts.length > 2 ? int.tryParse(parts[2]) : null;
  if (month == null || month < 1 || month > 12) return parts.first;
  final named = '${_months[month - 1]} ${parts.first}';
  return day == null ? named : '$day $named';
}

/// A whole number as it is read: 48,210.
String counted(int number) {
  final digits = '${number.abs()}';
  final grouped = StringBuffer(number < 0 ? '-' : '');
  for (var at = 0; at < digits.length; at++) {
    if (at > 0 && (digits.length - at) % 3 == 0) grouped.write(',');
    grouped.write(digits[at]);
  }
  return '$grouped';
}
