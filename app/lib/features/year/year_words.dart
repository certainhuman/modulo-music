import 'package:modulo/server/models.dart';
import 'package:modulo/widgets/format.dart';

const yearMonths = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];

const yearWeekdays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', //
  'Sunday',
];

/// A month's name, January 1: "September".
String monthName(int month) => yearMonths[(month - 1) % 12];

/// Its first three letters: "Sep".
String monthShort(int month) => monthName(month).substring(0, 3);

/// The month, January 1, at a place in a year's twelve. A year runs from
/// 1 December to 30 November, so its months begin with the December
/// before: place 0 is December, 1 January, 11 November.
int monthAt(int place) => place % 12 == 0 ? 12 : place % 12;

/// Where in a year's twelve a month, January 1, comes: December 0.
int placeOfMonth(int month) => month % 12;

/// The year a day is of: a December day, the next.
int yearOfDay(DateTime day) =>
    day.month == DateTime.december ? day.year + 1 : day.year;

/// The first day of [year], its 1 December, as a day by UTC.
DateTime yearStart(int year) => DateTime.utc(year - 1, 12);

/// The first day of each of the twelve months of [year], in its order:
/// the December before, then January to November.
List<DateTime> yearMonthStarts(int year) => [
  for (var place = 0; place < 12; place++)
    DateTime.utc(place == 0 ? year - 1 : year, monthAt(place)),
];

/// The months a year runs over, as its first card says them: "December
/// 2026 to November 2027".
String yearStretch(int year) => 'December ${year - 1} to November $year';

/// A stretch of listening in whole hours, or under an hour in minutes, as
/// a figure and what it counts: ("612", "hours").
(String, String) listenedFigure(Duration listened) {
  final hours = (listened.inMinutes / 60).round();
  if (listened.inMinutes >= 60) {
    return (counted(hours), hours == 1 ? 'hour' : 'hours');
  }
  final minutes = listened.inMinutes;
  return ('$minutes', minutes == 1 ? 'minute' : 'minutes');
}

/// The same in a sentence: "612 hours", or "about 612 hours" where part of
/// it is a guess.
String hoursWords(Duration listened, {bool estimated = false}) {
  final (figure, unit) = listenedFigure(listened);
  return '${estimated ? 'about ' : ''}$figure $unit';
}

/// The same, short, under a month's cover: "38 h".
String hoursShort(Duration listened) => listened.inMinutes >= 60
    ? '${counted((listened.inMinutes / 60).round())} h'
    : '${listened.inMinutes} min';

const _units = [
  'zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', //
  'nine', 'ten', 'eleven', 'twelve', 'thirteen', 'fourteen', 'fifteen',
  'sixteen', 'seventeen', 'eighteen', 'nineteen',
];
const _tens = [
  '', '', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', //
  'eighty', 'ninety',
];

/// A whole number under a thousand in words: "twenty-five".
String numberWords(int number) {
  if (number < 0 || number >= 1000) return counted(number);
  if (number < 20) return _units[number];
  if (number < 100) {
    final rest = number % 10;
    return rest == 0
        ? _tens[number ~/ 10]
        : '${_tens[number ~/ 10]}-${_units[rest]}';
  }
  final rest = number % 100;
  final hundreds = '${_units[number ~/ 100]} hundred';
  return rest == 0 ? hundreds : '$hundreds and ${numberWords(rest)}';
}

String _capitalized(String words) =>
    words.isEmpty ? words : words[0].toUpperCase() + words.substring(1);

/// How many days and nights a stretch of listening would fill, to the half
/// day: "Twenty-five and a half days of music." `null` under a day.
String? daysOfMusic(Duration listened) {
  final halves = (listened.inMinutes / 720).round();
  if (halves < 2) return null;
  final whole = halves ~/ 2;
  final half = halves.isOdd;
  return switch ((whole, half)) {
    (1, false) => 'A whole day of music.',
    (1, true) => 'A day and a half of music.',
    (_, false) => '${_capitalized(numberWords(whole))} days of music.',
    (_, true) =>
      '${_capitalized(numberWords(whole))} and a half days of music.',
  };
}

/// A day as it is said: "9 January".
String dateWords(DateTime day) => '${day.day} ${monthName(day.month)}';

/// The same, with the calendar's year where the day is not in [year],
/// which runs from the December before: "30 November 2025".
String dateWordsIn(DateTime day, int year) =>
    yearOfDay(day) == year ? dateWords(day) : '${dateWords(day)} ${day.year}';

/// A run of days: "3 May to 5 July".
String datesWords(DateTime from, DateTime to) =>
    '${dateWords(from)} to ${dateWords(to)}';

/// A day with the day of the week it was: "Saturday 17 July".
String weekdayDate(DateTime day) =>
    '${yearWeekdays[day.weekday - 1]} ${dateWords(day)}';

/// An hour of the day, as the busiest is named: "10 pm".
String hourWords(int hour) => switch (hour % 24) {
  0 => 'midnight',
  12 => 'noon',
  final hour && < 12 => '$hour am',
  final hour => '${hour - 12} pm',
};

/// A time on a twelve-hour clock, without saying which half: "9:10".
String timeWords(DateTime time) {
  final hour = time.hour % 12 == 0 ? 12 : time.hour % 12;
  return '$hour:${time.minute.toString().padLeft(2, '0')}';
}

/// The part of the day an hour is in: "in the morning", "at night".
String partOfDay(int hour) => switch (hour % 24) {
  >= 5 && < 12 => 'in the morning',
  >= 12 && < 18 => 'in the afternoon',
  >= 18 && < 22 => 'in the evening',
  _ => 'at night',
};

/// How often, in words: "once", "twice", "31 times".
String timesWords(int times) => switch (times) {
  1 => 'once',
  2 => 'twice',
  _ => '${counted(times)} times',
};

/// What a play was started from, as a list names it.
String sourceName(String source) => switch (source) {
  'album' => 'Albums',
  'playlist' => 'Playlists',
  'radio' => 'Radio',
  'favorites' => 'Favorite songs',
  'artist' => 'Artists\' songs',
  'collection' => 'Collections',
  'link' => 'Links',
  'search' => 'Search',
  _ => _capitalized(source),
};

String _sourcePhrase(String source) => switch (source) {
  'album' => 'whole albums',
  'playlist' => 'playlists',
  'radio' => 'radio',
  'favorites' => 'your favorites',
  'artist' => 'artists\' songs',
  'collection' => 'collections',
  'link' => 'links',
  _ => source,
};

/// What it was played on, as a list names it.
String platformName(String platform) => switch (platform) {
  'phone' => 'Phone',
  'computer' => 'Computer',
  'tablet' => 'Tablet',
  'web' => 'Web',
  _ => 'Other',
};

String _platformPhrase(String platform) => switch (platform) {
  'phone' => 'on your phone',
  'computer' => 'on your computer',
  'tablet' => 'on your tablet',
  'web' => 'in a browser',
  _ => 'on other devices',
};

/// The most of how a year was listened to, in a line: "Mostly whole
/// albums, mostly on your phone."
String howHeadline(YearHow how) {
  final source = how.sources.firstOrNull;
  final platform = how.platforms.firstOrNull;
  return switch ((source, platform)) {
    (final source?, final platform?) =>
      'Mostly ${_sourcePhrase(source.name)}, '
          'mostly ${_platformPhrase(platform.name)}.',
    (final source?, null) => 'Mostly ${_sourcePhrase(source.name)}.',
    (null, final platform?) => 'Mostly ${_platformPhrase(platform.name)}.',
    _ => 'With other people.',
  };
}

/// What part of [whole] [part] is, as a share of a hundred: "6%", and
/// "under 1%" for less.
String shareWords(int part, int whole) {
  if (whole <= 0) return '0%';
  final share = (part * 100 / whole).round();
  return share < 1 ? 'under 1%' : '$share%';
}
