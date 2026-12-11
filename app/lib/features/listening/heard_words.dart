import 'package:modulo/server/models.dart';
import 'package:modulo/widgets/format.dart';

const _shortMonths = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];

const _weekdays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', //
  'Friday', 'Saturday', 'Sunday',
];

/// How many plays, in words: "1 play", "1,012 plays".
String playsWords(int plays) =>
    plays == 1 ? '1 play' : '${counted(plays)} plays';

/// [count] of something, in words: "1 song", "412 songs".
String someWords(int count, String one) =>
    '${counted(count)} ${count == 1 ? one : '${one}s'}';

/// The day [when] fell on, as said on [now]: "today", "yesterday", then
/// "3 Dec" within the year and "3 Dec 2025" before it.
String dayWords(DateTime when, DateTime now) {
  final then = when.toLocal();
  final here = now.toLocal();
  final days = DateTime.utc(
    here.year,
    here.month,
    here.day,
  ).difference(DateTime.utc(then.year, then.month, then.day)).inDays;
  if (days == 0) return 'today';
  if (days == 1) return 'yesterday';
  final day = '${then.day} ${_shortMonths[then.month - 1]}';
  return then.year == here.year ? day : '$day ${then.year}';
}

/// The month [when] fell in: "Nov 2026".
String monthWords(DateTime when) {
  final then = when.toLocal();
  return '${_shortMonths[then.month - 1]} ${then.year}';
}

/// A date the server gave as a day, as the start of a week is said under
/// its bar: "19 Jul".
String shortDate(DateTime day) => '${day.day} ${_shortMonths[day.month - 1]}';

/// The month a week begins in, under the first bar of each: "Aug".
String shortMonth(DateTime day) => _shortMonths[day.month - 1];

/// How long ago something played, beside it in a list: "now" within a
/// couple of minutes, "4 min", "1 h", then the day as [dayWords] says it.
String agoWords(DateTime when, DateTime now) {
  final ago = now.difference(when);
  if (ago.inMinutes < 2) return 'now';
  if (ago.inMinutes < 60) return '${ago.inMinutes} min';
  final then = when.toLocal();
  final here = now.toLocal();
  final sameDay =
      then.year == here.year &&
      then.month == here.month &&
      then.day == here.day;
  if (sameDay || ago.inHours < 6) return '${ago.inHours} h';
  return dayWords(when, now);
}

/// A date the server gave as a day, in full: "Friday 13 August".
String fullDate(DateTime day) =>
    '${_weekdays[day.weekday - 1]} ${day.day} ${_months[day.month - 1]}';

/// A week by its first day, [from], and its last: "9 to 15 August", or
/// "28 July to 3 August" across two months.
String weekDates(DateTime from, int days) {
  final to = from.add(Duration(days: days - 1));
  return from.month == to.month
      ? '${from.day} to ${to.day} ${_months[to.month - 1]}'
      : '${from.day} ${_months[from.month - 1]} to '
            '${to.day} ${_months[to.month - 1]}';
}

/// The first letter of a day's name, under its bar.
String dayLetter(DateTime day) => _weekdays[day.weekday - 1][0];

/// How long was listened over weeks or months: "48 h", or "35 min" under
/// an hour. With "about" where part of it is a guess.
String listenedWords(Duration listened, {bool estimated = false}) {
  final words = listened.inMinutes < 60
      ? '${listened.inMinutes} min'
      : '${counted((listened.inMinutes / 60).round())} h';
  return estimated ? 'about $words' : words;
}

/// How long was listened in a day: "3 h 6 min", "35 min". With "about"
/// where part of it is a guess.
String spanWords(Duration listened, {bool estimated = false}) {
  final minutes = listened.inMinutes;
  final words = minutes < 60
      ? '$minutes min'
      : minutes % 60 == 0
      ? '${minutes ~/ 60} h'
      : '${minutes ~/ 60} h ${minutes % 60} min';
  return estimated ? 'about $words' : words;
}

/// An album's line: "318 plays · last played yesterday".
String heardLately(Plays heard, DateTime now) => [
  playsWords(heard.plays),
  if (heard.lastPlayed case final last?) 'last played ${dayWords(last, now)}',
].join(' · ');

/// A song's line where it plays: "92 plays · first heard 14 Nov".
String heardSince(Plays heard, DateTime now) => [
  playsWords(heard.plays),
  if (heard.firstPlayed case final first?)
    'first heard ${dayWords(first, now)}',
].join(' · ');

/// An artist's line: "652 plays · since Nov 2026".
String heardFrom(Plays heard) => [
  playsWords(heard.plays),
  if (heard.firstPlayed case final first?) 'since ${monthWords(first)}',
].join(' · ');
