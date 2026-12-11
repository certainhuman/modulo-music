import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/features/listening/heard_words.dart';
import 'package:modulo/server/models.dart';

void main() {
  // The middle of a day, wherever the tests run: days are the listener's
  // own, by their device's clock.
  final now = DateTime(2026, 12, 10, 12);

  test('plays are counted in words', () {
    expect(playsWords(1), '1 play');
    expect(playsWords(92), '92 plays');
    expect(playsWords(1012), '1,012 plays');
    expect(someWords(1, 'song'), '1 song');
    expect(someWords(1840, 'song'), '1,840 songs');
  });

  test('a day is today, yesterday, then its date, with the year once it is '
      'another', () {
    expect(dayWords(DateTime(2026, 12, 10, 0, 5), now), 'today');
    expect(dayWords(DateTime(2026, 12, 10, 23, 55), now), 'today');
    expect(dayWords(DateTime(2026, 12, 9, 23, 55), now), 'yesterday');
    expect(dayWords(DateTime(2026, 12, 8, 23, 55), now), '8 Dec');
    expect(dayWords(DateTime(2026, 12, 3, 9), now), '3 Dec');
    expect(dayWords(DateTime(2026, 1, 1, 9), now), '1 Jan');
    expect(dayWords(DateTime(2025, 12, 3, 9), now), '3 Dec 2025');
    // Yesterday across a year's end is still yesterday.
    expect(
      dayWords(DateTime(2026, 12, 31, 22), DateTime(2027, 1, 1, 8)),
      'yesterday',
    );
    expect(monthWords(DateTime(2026, 11, 14, 9)), 'Nov 2026');
  });

  test('what was played says how often, and when', () {
    final heard = Plays(
      plays: 92,
      firstPlayed: DateTime(2026, 11, 14, 20),
      lastPlayed: DateTime(2026, 12, 9, 22),
    );
    expect(heardLately(heard, now), '92 plays · last played yesterday');
    expect(heardSince(heard, now), '92 plays · first heard 14 Nov');
    expect(heardFrom(heard), '92 plays · since Nov 2026');
    // An older server's answer, or a broken one, without the times.
    expect(heardLately(const Plays(plays: 3), now), '3 plays');
    expect(heardSince(const Plays(plays: 1), now), '1 play');
    expect(heardFrom(const Plays(plays: 3)), '3 plays');
  });

  test('how long was listened: hours over weeks, and minutes with them in a '
      'day', () {
    expect(listenedWords(const Duration(hours: 48)), '48 h');
    expect(listenedWords(const Duration(hours: 47, minutes: 40)), '48 h');
    expect(listenedWords(const Duration(hours: 1234)), '1,234 h');
    expect(listenedWords(const Duration(minutes: 35)), '35 min');
    expect(listenedWords(Duration.zero), '0 min');
    expect(
      listenedWords(const Duration(hours: 48), estimated: true),
      'about 48 h',
    );
    expect(spanWords(const Duration(hours: 3, minutes: 6)), '3 h 6 min');
    expect(spanWords(const Duration(hours: 2)), '2 h');
    expect(spanWords(const Duration(minutes: 35, seconds: 50)), '35 min');
    expect(
      spanWords(const Duration(hours: 3, minutes: 6), estimated: true),
      'about 3 h 6 min',
    );
  });

  test('how long ago something played', () {
    final evening = DateTime(2027, 8, 15, 21, 30);
    DateTime ago(Duration time) => evening.subtract(time);
    expect(agoWords(evening, evening), 'now');
    expect(agoWords(ago(const Duration(seconds: 100)), evening), 'now');
    expect(agoWords(ago(const Duration(minutes: 4)), evening), '4 min');
    expect(agoWords(ago(const Duration(minutes: 64)), evening), '1 h');
    expect(agoWords(ago(const Duration(hours: 20)), evening), '20 h');
    expect(agoWords(ago(const Duration(hours: 26)), evening), 'yesterday');
    expect(agoWords(ago(const Duration(days: 5)), evening), '10 Aug');
    // Early in the morning, last night is hours ago rather than yesterday.
    final morning = DateTime(2027, 8, 15, 2);
    expect(
      agoWords(morning.subtract(const Duration(hours: 3)), morning),
      '3 h',
    );
  });

  test('the days of the Listening page', () {
    // The server gives days as dates, at no moment of them.
    final friday = DateTime.utc(2027, 8, 13);
    expect(fullDate(friday), 'Friday 13 August');
    expect(dayLetter(friday), 'F');
    expect(shortDate(DateTime.utc(2027, 7, 19)), '19 Jul');
    expect(shortMonth(DateTime.utc(2027, 7, 19)), 'Jul');
    expect(weekDates(DateTime.utc(2027, 8, 9), 7), '9 to 15 August');
    expect(weekDates(DateTime.utc(2027, 7, 28), 7), '28 July to 3 August');
  });
}
