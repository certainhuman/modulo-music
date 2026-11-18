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
