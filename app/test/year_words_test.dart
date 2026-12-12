import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/features/year/year.dart';
import 'package:modulo/features/year/year_cards.dart';
import 'package:modulo/features/year/year_words.dart';
import 'package:modulo/server/models.dart';

import 'support/fakes.dart';
import 'support/year_data.dart';

void main() {
  test('how long was listened is said in hours, or minutes under one', () {
    expect(hoursWords(const Duration(hours: 612)), '612 hours');
    expect(
      hoursWords(const Duration(hours: 612), estimated: true),
      'about 612 hours',
    );
    expect(hoursWords(const Duration(hours: 1234, minutes: 29)), '1,234 hours');
    expect(hoursWords(const Duration(minutes: 75)), '1 hour');
    expect(hoursWords(const Duration(minutes: 48)), '48 minutes');
    expect(hoursWords(const Duration(minutes: 1)), '1 minute');
    expect(listenedFigure(const Duration(hours: 9, minutes: 40)), (
      '10',
      'hours',
    ));
    expect(hoursShort(const Duration(hours: 38)), '38 h');
    expect(hoursShort(const Duration(minutes: 25)), '25 min');
  });

  test('it is said in days of music too, to the half day', () {
    expect(
      daysOfMusic(const Duration(hours: 612)),
      'Twenty-five and a half days of music.',
    );
    expect(daysOfMusic(const Duration(hours: 480)), 'Twenty days of music.');
    expect(daysOfMusic(const Duration(hours: 24)), 'A whole day of music.');
    expect(
      daysOfMusic(const Duration(hours: 40)),
      'A day and a half of music.',
    );
    expect(
      daysOfMusic(const Duration(hours: 2640)),
      'One hundred and ten days of music.',
    );
    // Under a day there is nothing to say.
    expect(daysOfMusic(const Duration(hours: 17)), isNull);
  });

  test('whole numbers are spelled out', () {
    expect(numberWords(0), 'zero');
    expect(numberWords(13), 'thirteen');
    expect(numberWords(40), 'forty');
    expect(numberWords(99), 'ninety-nine');
    expect(numberWords(300), 'three hundred');
    expect(numberWords(365), 'three hundred and sixty-five');
    expect(numberWords(1200), '1,200');
  });

  test('dates are said by day and month, with the year when it is another', () {
    final day = DateTime.utc(2027, 1, 9);
    expect(dateWords(day), '9 January');
    expect(dateWordsIn(day, 2027), '9 January');
    expect(dateWordsIn(DateTime.utc(2025, 11, 30), 2027), '30 November 2025');
    // A year begins in the December before its January: that month's days
    // are its own, and the next December's are not.
    expect(dateWordsIn(DateTime.utc(2026, 12, 9), 2027), '9 December');
    expect(dateWordsIn(DateTime.utc(2026, 11, 30), 2027), '30 November 2026');
    expect(dateWordsIn(DateTime.utc(2027, 11, 30), 2027), '30 November');
    expect(dateWordsIn(DateTime.utc(2027, 12, 1), 2027), '1 December 2027');
    expect(
      datesWords(DateTime.utc(2027, 5, 3), DateTime.utc(2027, 7, 5)),
      '3 May to 5 July',
    );
    expect(weekdayDate(DateTime.utc(2027, 7, 17)), 'Saturday 17 July');
    expect(monthName(9), 'September');
    expect(monthShort(9), 'Sep');
  });

  test('a year runs from 1 December to 30 November', () {
    expect(yearStretch(2027), 'December 2026 to November 2027');
    expect(yearStart(2027), DateTime.utc(2026, 12, 1));
    expect(yearOfDay(DateTime.utc(2026, 11, 30)), 2026);
    expect(yearOfDay(DateTime.utc(2026, 12, 1)), 2027);
    expect(yearOfDay(DateTime.utc(2027, 1, 1)), 2027);
    expect(yearOfDay(DateTime.utc(2027, 11, 30)), 2027);
    expect(yearOfDay(DateTime.utc(2027, 12, 1)), 2028);

    // Its months in its own order, December first.
    expect(
      [for (var place = 0; place < 12; place++) monthShort(monthAt(place))],
      [
        'Dec', 'Jan', 'Feb', 'Mar', 'Apr', 'May', //
        'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov',
      ],
    );
    for (var place = 0; place < 12; place++) {
      expect(placeOfMonth(monthAt(place)), place);
    }
    expect(placeOfMonth(12), 0);
    expect(placeOfMonth(1), 1);
    expect(placeOfMonth(11), 11);

    // The rows of its calendar: each month from its first day, the year's
    // days between them, 366 where a 29 February is among them.
    final starts = yearMonthStarts(2027);
    expect(starts.first, DateTime.utc(2026, 12, 1));
    expect(starts[1], DateTime.utc(2027, 1, 1));
    expect(starts.last, DateTime.utc(2027, 11, 1));
    expect(starts[1].difference(yearStart(2027)).inDays, 31);
    expect(yearStart(2028).difference(yearStart(2027)).inDays, 365);
    expect(yearStart(2029).difference(yearStart(2028)).inDays, 366);
  });

  test('the year just over is this one in December, else the one before', () {
    expect(yearJustOver(DateTime(2027, 11, 30, 23, 59)), 2026);
    expect(yearJustOver(DateTime(2027, 12, 1)), 2027);
    expect(yearJustOver(DateTime(2027, 12, 31, 23, 59)), 2027);
    expect(yearJustOver(DateTime(2028, 1, 1)), 2027);
    expect(yearJustOver(DateTime(2028, 11, 30)), 2027);
    expect(yearJustOver(DateTime(2028, 12, 1)), 2028);
  });

  test('times of day are said on a twelve-hour clock', () {
    expect(hourWords(0), 'midnight');
    expect(hourWords(9), '9 am');
    expect(hourWords(12), 'noon');
    expect(hourWords(22), '10 pm');
    expect(timeWords(DateTime.utc(2027, 7, 17, 9, 10)), '9:10');
    expect(timeWords(DateTime.utc(2027, 7, 18, 0, 5)), '12:05');
    expect(timeWords(DateTime.utc(2027, 7, 17, 13, 25)), '1:25');
    expect(partOfDay(9), 'in the morning');
    expect(partOfDay(15), 'in the afternoon');
    expect(partOfDay(19), 'in the evening');
    expect(partOfDay(1), 'at night');
    expect(partOfDay(23), 'at night');
  });

  test('how often, and what share', () {
    expect(timesWords(1), 'once');
    expect(timesWords(2), 'twice');
    expect(timesWords(31), '31 times');
    expect(shareWords(583, 9480), '6%');
    expect(shareWords(3, 9480), 'under 1%');
    expect(shareWords(5, 0), '0%');
  });

  test('how a year was listened to is said by the most of it', () {
    const album = YearShare(name: 'album', share: 54);
    const phone = YearShare(name: 'phone', share: 58);
    expect(
      howHeadline(const YearHow(sources: [album], platforms: [phone])),
      'Mostly whole albums, mostly on your phone.',
    );
    expect(
      howHeadline(
        const YearHow(
          sources: [YearShare(name: 'radio', share: 80)],
          platforms: [YearShare(name: 'web', share: 70)],
        ),
      ),
      'Mostly radio, mostly in a browser.',
    );
    expect(
      howHeadline(const YearHow(sources: [album])),
      'Mostly whole albums.',
    );
    expect(
      howHeadline(const YearHow(platforms: [phone])),
      'Mostly on your phone.',
    );
    expect(sourceName('playlist'), 'Playlists');
    expect(sourceName('favorites'), 'Favorite songs');
    expect(platformName('computer'), 'Computer');
    expect(platformName('sonos'), 'Other');
  });

  group('the summary the server sends', () {
    test('is read whole', () {
      final server = FakeServer();
      giveYear(server);
      final year = YearSummary.fromJson(server.years[2027]!);

      expect(year.year, 2027);
      expect(year.total.listened, const Duration(hours: 612));
      expect(year.total.days, 318);
      // A digit a day from 1 December 2026: the fullest, 17 July, is 4.
      expect(year.calendar, hasLength(365));
      expect(year.total.daysInYear, 365);
      expect(
        year.calendar[DateTime.utc(
          2027,
          7,
          17,
        ).difference(yearStart(2027)).inDays],
        '4',
      );
      expect(year.streak!.days, 64);
      expect(year.streak!.from, DateTime.utc(2027, 5, 3));
      expect(year.topSong!.song.title, 'Weird Fishes / Arpeggi');
      // First heard in the year's first month, the December before.
      expect(
        year.topSong!.firstPlayed!.toUtc(),
        DateTime.utc(2026, 12, 9, 20, 14),
      );
      // Its months in the year's order: September's 31 is the tenth.
      expect(year.topSong!.months.first, 9);
      expect(year.topSong!.months[placeOfMonth(9)], 31);
      expect(year.topSong!.peakMonth, 9);
      expect(year.songs, hasLength(5));
      expect(year.artists.first.listened, const Duration(hours: 71));
      expect(year.albums.first.title, 'In Rainbows');
      expect(year.topAlbumThrough, 31);
      expect(year.months, hasLength(12));
      // December first: May is the sixth.
      expect(year.months.first.listened, const Duration(hours: 56));
      expect(year.months[5].album!.releaseGroup, dummyReleaseGroup);
      expect(year.clock, hasLength(24));
      expect(year.weekdays.last, const Duration(hours: 125));
      expect(year.biggestDay!.day, DateTime.utc(2027, 7, 17));
      expect(year.biggestDay!.blocks, hasLength(7));
      expect(year.biggestDay!.last!.title, 'Olson');
      expect(year.fresh!.stuck!.artist.name, 'Slowdive');
      expect(year.fresh!.also, hasLength(4));
      expect(year.how!.sources.first.name, 'album');
      expect(year.how!.party, const Duration(hours: 14));
      expect(year.playlist.songs, 50);
      expect(year.playlist.playlistId, isNull);
      expect(yearCards(year), YearCard.values);
    });

    test('with parts it could not tell, has only the cards it can fill', () {
      final server = FakeServer();
      giveThinYear(server);
      final year = YearSummary.fromJson(server.years[2026]!);

      expect(year.total.estimated, isTrue);
      expect(year.streak, isNull);
      expect(year.topSong, isNull);
      expect(year.biggestDay, isNull);
      expect(year.fresh, isNull);
      expect(year.how, isNull);
      expect(yearCards(year), [
        YearCard.opening,
        YearCard.hours,
        YearCard.artists,
      ]);
    });

    test('with next to nothing in it, still opens', () {
      final year = YearSummary.fromJson(const {'year': 2024});

      expect(year.total.plays, 0);
      expect(year.months, isEmpty);
      expect(yearCards(year), [YearCard.opening, YearCard.hours]);
    });

    test('with something new but no one who stuck, keeps that card', () {
      final year = YearSummary.fromJson(const {
        'year': 2027,
        'new': {'artists': 3, 'songs': 9, 'stuck': null, 'also': <dynamic>[]},
      });
      expect(yearCards(year), contains(YearCard.fresh));

      // Earlier history, and nothing new in the year: nothing to show.
      final none = YearSummary.fromJson(const {
        'year': 2027,
        'new': {'artists': 0, 'songs': 0, 'stuck': null, 'also': <dynamic>[]},
      });
      expect(yearCards(none), isNot(contains(YearCard.fresh)));
    });
  });
}
