import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/playlist_actions.dart';
import 'package:modulo/features/listening/heard_words.dart';
import 'package:modulo/features/year/year.dart';
import 'package:modulo/features/year/year_pieces.dart';
import 'package:modulo/features/year/year_words.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/format.dart';

/// The cards of a year's story, in the order they are told, each with the
/// two colors of its own backdrop.
enum YearCard {
  opening(Color(0xFF123A5E), Color(0xFF0B0D10)),
  hours(Color(0xFF0F5E8C), Color(0xFF081A2A)),
  topSong(Color(0xFFB8402A), Color(0xFF2A1512)),
  songs(Color(0xFF2F8F7F), Color(0xFF10302C)),
  artists(Color(0xFF3E6E9E), Color(0xFF122235)),
  albums(Color(0xFFA8741F), Color(0xFF2B1E0C)),
  months(Color(0xFF2A2E36), Color(0xFF111317)),
  clock(Color(0xFF3A3594), Color(0xFF12112E)),
  biggestDay(Color(0xFFA5153A), Color(0xFF2A0B22)),
  fresh(Color(0xFF6A2F9A), Color(0xFF1E0F33)),
  how(Color(0xFF2C5A73), Color(0xFF0E2029)),
  playlist(Color(0xFF1479B8), Color(0xFF0A2238));

  const YearCard(this.light, this.deep);

  final Color light;
  final Color deep;
}

/// The cards [year] has something to tell on: one whose part of the
/// summary the server could not make is left out.
List<YearCard> yearCards(YearSummary year) => [
  YearCard.opening,
  YearCard.hours,
  if (year.topSong != null) YearCard.topSong,
  // With one song there is no list of them to show.
  if (year.songs.length > 1) YearCard.songs,
  if (year.artists.isNotEmpty) YearCard.artists,
  if (year.albums.isNotEmpty) YearCard.albums,
  if (year.months.any((month) => month.album != null)) YearCard.months,
  if (year.clock.any((count) => count > 0)) YearCard.clock,
  if (year.biggestDay != null) YearCard.biggestDay,
  if (year.fresh case final fresh? when fresh.artists > 0 || fresh.songs > 0)
    YearCard.fresh,
  if (year.how case final how?
      when how.sources.isNotEmpty ||
          how.platforms.isNotEmpty ||
          how.party > Duration.zero)
    YearCard.how,
  if (year.playlist.songs > 0) YearCard.playlist,
];

const _line = Color(0x29FFFFFF);

/// One card of the story, over the whole of its canvas: tall, as a phone
/// holds it, or [wide], in two parts side by side.
class YearCardView extends StatelessWidget {
  const YearCardView({
    super.key,
    required this.card,
    required this.year,
    required this.canvas,
    required this.wide,
    required this.inset,
    required this.offset,
    required this.onStart,
    required this.onLeave,
  });

  final YearCard card;
  final YearSummary year;

  /// How large the card is drawn, before it is scaled to the window.
  final Size canvas;
  final bool wide;

  /// What of the canvas is under the system's bars.
  final EdgeInsets inset;

  /// How far the listener's clock is from UTC, for times of day.
  final Duration offset;

  /// Goes on from the opening card.
  final VoidCallback onStart;

  /// Closes the story.
  final VoidCallback onLeave;

  /// How wide what is on a tall card is.
  double get _tallWidth => math.min(canvas.width - 48, 430);

  DateTime _local(DateTime moment) => moment.toUtc().add(offset);

  @override
  Widget build(BuildContext context) {
    final (List<Widget> under, Widget content) = switch (card) {
      YearCard.opening => _opening(),
      YearCard.hours => (const [], _hours()),
      YearCard.topSong => (const [], _topSong()),
      YearCard.songs => (const [], _songs()),
      YearCard.artists => (const [], _artists()),
      YearCard.albums => (const [], _albums()),
      YearCard.months => (const [], _months()),
      YearCard.clock => (const [], _clock()),
      YearCard.biggestDay => (const [], _biggestDay()),
      YearCard.fresh => (const [], _fresh()),
      YearCard.how => (const [], _how()),
      YearCard.playlist => (const [], _playlist()),
    };
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.hardEdge,
      children: [
        YearBackdrop(light: card.light, deep: card.deep),
        ...under,
        content,
      ],
    );
  }

  /// A tall card's column, with room where the next thing is to sit at
  /// the foot. Made smaller, whole, should it ever be too tall.
  Widget _tall(List<Widget> children) => Padding(
    padding: EdgeInsets.fromLTRB(24, 96 + inset.top, 24, 30 + inset.bottom),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 430),
        child: LayoutBuilder(
          builder: (context, box) => FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: box.maxWidth,
                maxWidth: box.maxWidth,
                minHeight: box.maxHeight,
              ),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// A wide card's two parts, level with each other, the second taking
  /// what room the first leaves.
  Widget _sideBySide(Widget first, Widget second, {double gap = 72}) => _across(
    Row(
      children: [
        first,
        SizedBox(width: gap),
        Expanded(child: second),
      ],
    ),
  );

  Widget _across(Widget child) => Padding(
    padding: EdgeInsets.fromLTRB(96, 84 + inset.top, 96, 64 + inset.bottom),
    child: LayoutBuilder(
      builder: (context, box) => FittedBox(
        fit: BoxFit.scaleDown,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: box.maxWidth,
            maxWidth: box.maxWidth,
            minHeight: box.maxHeight,
          ),
          child: child,
        ),
      ),
    ),
  );

  static Widget _column(List<Widget> children, {double? width}) => SizedBox(
    width: width,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );

  static const _gap4 = SizedBox(height: 4);
  static const _gap10 = SizedBox(height: 10);

  // ---- 1 · the opening ---------------------------------------------------

  (List<Widget>, Widget) _opening() {
    final covers = yearCovers(year);
    final tile = wide ? 168.0 : 124.0;
    final count = wide ? 30 : 20;
    final mosaic = covers.isEmpty
        ? null
        : Positioned(
            left: wide ? canvas.width - 660 : -90,
            top: wide ? -150 : -70,
            child: ExcludeSemantics(
              child: Transform.rotate(
                angle: -9 * math.pi / 180,
                child: SizedBox(
                  width: wide ? 900 : 660,
                  child: Wrap(
                    spacing: wide ? 12 : 10,
                    runSpacing: wide ? 12 : 10,
                    children: [
                      for (var index = 0; index < count; index++)
                        ArtImage(
                          source: covers[index % covers.length],
                          size: tile,
                          radius: wide ? 10 : 8,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
    final veil = DecoratedBox(
      decoration: BoxDecoration(
        gradient: wide
            ? const LinearGradient(
                colors: [
                  yearNight,
                  yearNight,
                  Color(0x800B0D10),
                  Color(0x260B0D10),
                ],
                stops: [0, .46, .68, 1],
              )
            : const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x610B0D10), Color(0x800B0D10), yearNight],
                stops: [0, .34, .66],
              ),
      ),
    );
    final name = Transform.translate(
      offset: Offset(wide ? -12 : -6, 0),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(
          '${year.year}',
          style: wide ? YearType.giant(268, 220) : YearType.giant(148, 124),
        ),
      ),
    );
    // The months it runs over, then what of them: a line each.
    final stretch = '${yearStretch(year.year)},';
    const rest = 'everything you played.';
    final words = '$stretch\n$rest';
    final said = '$stretch $rest';
    final start = YearPill(
      label: 'Start',
      trailing: Icons.arrow_forward,
      onPressed: onStart,
    );
    final content = wide
        ? _across(
            Row(
              children: [
                _column(width: 560, [
                  const YearLabel('Your year in music'),
                  const SizedBox(height: 14),
                  name,
                  const SizedBox(height: 22),
                  Text(
                    words,
                    semanticsLabel: said,
                    style: YearType.body(22, 30),
                  ),
                  const SizedBox(height: 34),
                  SizedBox(width: 200, child: start),
                ]),
              ],
            ),
          )
        : _tall([
            const Spacer(),
            const YearLabel('Your year in music'),
            _gap10,
            name,
            const SizedBox(height: 14),
            Text(words, semanticsLabel: said, style: YearType.body()),
            const SizedBox(height: 28),
            start,
            const SizedBox(height: 14),
            Text(
              'Tap for the next, hold to stop',
              textAlign: TextAlign.center,
              style: YearType.small(),
            ),
          ]);
    return ([?mosaic, if (mosaic != null) veil], content);
  }

  // ---- 2 · hours and days ------------------------------------------------

  Widget _figure(
    String figure,
    String unit, {
    required double size,
    required double line,
    required double unitSize,
    String? before,
  }) => MergeSemantics(
    child: FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.bottomLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          if (before != null) ...[
            Text(before, style: YearType.strong(unitSize, unitSize + 4)),
            SizedBox(width: size * .07),
          ],
          Transform.translate(
            offset: Offset(-size * .035, 0),
            child: Text(figure, style: YearType.giant(size, line)),
          ),
          SizedBox(width: size * .07),
          Text(unit, style: YearType.strong(unitSize, unitSize + 4)),
        ],
      ),
    ),
  );

  Widget _hours() {
    final total = year.total;
    final (figure, unit) = listenedFigure(total.listened);
    final label = YearLabel(
      total.estimated ? 'You listened for about' : 'You listened for',
    );
    final days = daysOfMusic(total.listened);
    final streak = year.streak;
    final facts = [
      YearFact(
        '${counted(total.days)} ${total.days == 1 ? 'day' : 'days'}',
        "of the year's ${total.daysInYear}",
      ),
      if (streak != null)
        YearFact(
          '${counted(streak.days)} in a row',
          datesWords(streak.from, streak.to),
        ),
    ];
    Widget calendar({required bool large}) => FittedBox(
      fit: BoxFit.fitWidth,
      alignment: Alignment.centerLeft,
      child: large
          ? YearCalendar(year: year, cell: 14, gap: 3.4, rowGap: 5, label: 22)
          : YearCalendar(year: year),
    );
    if (wide) {
      return _sideBySide(
        _column(width: 470, [
          label,
          const SizedBox(height: 16),
          _figure(figure, unit, size: 230, line: 190, unitSize: 44),
          if (days != null) ...[
            const SizedBox(height: 22),
            Text(days, style: YearType.body(22, 30)),
          ],
        ]),
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            calendar(large: true),
            const SizedBox(height: 30),
            Row(
              children: [
                for (final fact in facts) ...[
                  SizedBox(width: 150, child: fact),
                  const SizedBox(width: 40),
                ],
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: CalendarLegend(run: streak != null, stacked: true),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }
    return _tall([
      label,
      const SizedBox(height: 14),
      _figure(figure, unit, size: 148, line: 122, unitSize: 30),
      if (days != null) ...[
        const SizedBox(height: 14),
        Text(days, style: YearType.body()),
      ],
      const Spacer(),
      calendar(large: false),
      const SizedBox(height: 22),
      Row(
        children: [
          for (final (index, fact) in facts.indexed) ...[
            if (index > 0) const SizedBox(width: 16),
            Expanded(child: fact),
          ],
        ],
      ),
      const SizedBox(height: 16),
      FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: CalendarLegend(run: streak != null),
      ),
    ]);
  }

  // ---- 3 · the song played most ------------------------------------------

  /// The year's months by their first letters, December first.
  static final _monthLetters = [
    for (var place = 0; place < 12; place++) monthName(monthAt(place))[0],
  ];

  Widget _topSong() {
    final top = year.topSong!;
    final song = top.song;
    final peak = top.peakMonth.clamp(1, 12);
    // Where the month comes in the year, which begins in December.
    final peakAt = placeOfMonth(peak);
    final most = top.months.length == 12 ? top.months[peakAt] : 0;
    final facts = [
      YearFact(playsWords(song.plays), 'in the year'),
      if (top.firstPlayed case final first?)
        YearFact(dateWordsIn(_local(first), year.year), 'first heard'),
      if (most > 0) YearFact(monthName(peak), 'most: ${playsWords(most)}'),
    ];
    final bars = top.months.length == 12
        ? YearBars(
            values: top.months,
            height: wide ? 84 : 56,
            peak: most > 0 ? peakAt : null,
            labels: _monthLetters,
            says: 'Its plays in each month',
          )
        : null;
    Widget cover(double size, double radius) => YearCover(
      source: heardSongArt(song),
      size: size,
      name: song.title,
      radius: radius,
      shadow: true,
    );
    if (wide) {
      return _sideBySide(
        cover(440, 14),
        _column([
          const YearLabel('Your most played song'),
          const SizedBox(height: 16),
          Text(
            song.title,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: YearType.heading(64, 66),
          ),
          _gap10,
          Text(
            song.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: YearType.body(24, 30),
          ),
          const SizedBox(height: 44),
          Row(
            children: [
              for (final (index, fact) in facts.indexed) ...[
                if (index > 0) const SizedBox(width: 36),
                Flexible(child: fact),
              ],
            ],
          ),
          if (bars != null) ...[
            const SizedBox(height: 26),
            SizedBox(width: 560, child: bars),
          ],
        ]),
      );
    }
    return _tall([
      const YearLabel('Your most played song'),
      const SizedBox(height: 22),
      Center(child: cover(math.min(286, _tallWidth - 56), 10)),
      const SizedBox(height: 26),
      Text(
        song.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: YearType.heading(32, 36),
      ),
      _gap4,
      Text(
        song.artist,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: YearType.body(),
      ),
      const Spacer(),
      const SizedBox(height: 12),
      Row(
        children: [
          for (final (index, fact) in facts.indexed) ...[
            if (index > 0) const SizedBox(width: 12),
            Expanded(flex: index == 2 ? 12 : 10, child: fact),
          ],
        ],
      ),
      if (bars != null) ...[const SizedBox(height: 18), bars],
    ]);
  }

  // ---- 4 · the five songs played most ------------------------------------

  Widget _songs() {
    final songs = year.songs;
    final first = songs.first;
    final sum = songs.fold<int>(0, (sum, song) => sum + song.plays);
    final footer = Text(
      '${counted(sum)} plays between them, '
      '${shareWords(sum, year.total.plays)} of your year.',
      style: YearType.small(),
    );
    final rows = [
      for (final (index, song) in songs.indexed.skip(1))
        YearRow(
          height: wide ? 82 : 86,
          rank: index + 1,
          picture: YearCover(
            source: heardSongArt(song),
            size: wide ? 60 : 64,
            name: song.title,
          ),
          title: song.title,
          detail: song.artist,
          count: counted(song.plays),
        ),
    ];
    final by = '${first.artist} · ${playsWords(first.plays)}';
    Widget cover(double size) => YearCover(
      source: heardSongArt(first),
      size: size,
      name: first.title,
      radius: 10,
      shadow: true,
    );
    const divider = Divider(height: 1, thickness: 1, color: _line);
    if (wide) {
      return _sideBySide(
        cover(400),
        _column([
          const YearLabel('Your top five songs'),
          const SizedBox(height: 14),
          MergeSemantics(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('1', style: YearType.giant(104, 88)),
                const SizedBox(width: 20),
                Expanded(
                  child: _column([
                    Text(
                      first.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: YearType.heading(40, 44),
                    ),
                    _gap4,
                    Text(
                      by,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: YearType.body(18, 24),
                    ),
                  ]),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          divider,
          const SizedBox(height: 6),
          ...rows,
          const SizedBox(height: 14),
          footer,
        ]),
      );
    }
    return _tall([
      const YearLabel('Your top five songs'),
      const SizedBox(height: 22),
      MergeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            cover(math.min(172, _tallWidth * .5)),
            const SizedBox(width: 16),
            Expanded(
              child: _column([
                Text('1', style: YearType.giant(76, 66)),
                const SizedBox(height: 8),
                Text(
                  first.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: YearType.strong(22, 26),
                ),
                const SizedBox(height: 2),
                Text(
                  by,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: YearType.small(),
                ),
              ]),
            ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      divider,
      const SizedBox(height: 6),
      ...rows,
      const Spacer(),
      const SizedBox(height: 8),
      footer,
    ]);
  }

  // ---- 5 · the artists ---------------------------------------------------

  Widget _artists() {
    final artists = year.artists;
    final first = artists.first;
    final line = [
      playsWords(first.artist.plays),
      if (first.listened >= const Duration(minutes: 1))
        hoursWords(first.listened, estimated: year.total.estimated),
    ].join(' · ');
    final second = artists.length > 1 ? artists[1].artist.plays : 0;
    final rows = [
      for (final (index, one) in artists.indexed.skip(1))
        YearRow(
          height: wide ? 64 : 62,
          rank: index + 1,
          titleSize: 16,
          picture: YearCover(
            source: heardArtistArt(one.artist),
            size: wide ? 48 : 44,
            name: one.artist.name,
            circle: true,
          ),
          title: one.artist.name,
          under: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: second == 0
                ? 1
                : (one.artist.plays / second).clamp(.04, 1).toDouble(),
            child: Container(
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xBFFFFFFF),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          count: counted(one.artist.plays),
        ),
    ];
    Widget face(double size) => YearCover(
      source: heardArtistArt(first.artist),
      size: size,
      name: first.artist.name,
      circle: true,
      shadow: true,
    );
    Widget name(double size, double line, Alignment alignment) => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: alignment,
      child: Text(first.artist.name, style: YearType.heading(size, line)),
    );
    if (wide) {
      return _sideBySide(
        face(340),
        _column([
          const YearLabel('Your top artist'),
          const SizedBox(height: 16),
          name(72, 76, Alignment.centerLeft),
          _gap10,
          Text(line, style: YearType.body(22, 30)),
          if (rows.isNotEmpty) ...[
            const SizedBox(height: 40),
            const YearLabel('Then'),
            const SizedBox(height: 6),
            ...rows,
          ],
        ]),
      );
    }
    return _tall([
      const YearLabel('Your top artist'),
      const SizedBox(height: 20),
      Center(child: face(188)),
      const SizedBox(height: 20),
      name(44, 48, Alignment.center),
      _gap4,
      Text(line, textAlign: TextAlign.center, style: YearType.body()),
      const Spacer(),
      if (rows.isNotEmpty) ...[
        const SizedBox(height: 12),
        const YearLabel('Then'),
        _gap4,
        ...rows,
      ],
    ]);
  }

  // ---- 6 · the albums ----------------------------------------------------

  Widget _albums() {
    final albums = year.albums;
    final first = albums.first;
    final by = '${first.artist} · ${playsWords(first.plays)}';
    final through = switch (year.topAlbumThrough) {
      final times? when times > 0 => 'Start to finish ${timesWords(times)}.',
      _ => null,
    };
    final rest = albums.skip(1).take(4).toList();
    final small = wide ? 112.0 : math.min(78.0, (_tallWidth - 30) / 4);
    final between = wide ? 20.0 : (_tallWidth - 4 * small) / 3;
    final then = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (index, album) in rest.indexed) ...[
          if (index > 0) SizedBox(width: between),
          Semantics(
            label: '${index + 2}, ${album.title}, ${playsWords(album.plays)}',
            excludeSemantics: true,
            child: _column(width: small, [
              YearCover(
                source: heardAlbumArt(album),
                size: small,
                name: album.title,
              ),
              const SizedBox(height: 6),
              SizedBox(
                height: wide ? 36 : 30,
                child: Text(
                  album.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: wide
                      ? YearType.of(14, 18, FontWeight.w700)
                      : YearType.of(12, 15, FontWeight.w700),
                ),
              ),
              Text(
                '${index + 2} · ${counted(album.plays)}',
                style: YearType.small(12, 14),
              ),
            ]),
          ),
        ],
      ],
    );
    Widget cover(double size, double radius) => YearCover(
      source: heardAlbumArt(first),
      size: size,
      name: first.title,
      radius: radius,
      shadow: true,
    );
    if (wide) {
      return _sideBySide(
        cover(440, 14),
        _column([
          const YearLabel('Your top album'),
          const SizedBox(height: 16),
          Text(
            first.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: YearType.heading(64, 66),
          ),
          _gap10,
          Text(
            by,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: YearType.body(24, 30),
          ),
          if (through != null) ...[
            const SizedBox(height: 14),
            Text(through, style: YearType.of(20, 26, FontWeight.w700)),
          ],
          if (rest.isNotEmpty) ...[
            const SizedBox(height: 44),
            const YearLabel('Then'),
            const SizedBox(height: 14),
            then,
          ],
        ]),
      );
    }
    return _tall([
      const YearLabel('Your top album'),
      const SizedBox(height: 22),
      Center(child: cover(math.min(270, _tallWidth - 72), 10)),
      const SizedBox(height: 24),
      Text(
        first.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: YearType.heading(36, 40),
      ),
      _gap4,
      Text(
        by,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: YearType.body(),
      ),
      if (through != null) ...[
        const SizedBox(height: 12),
        Text(through, style: YearType.of(17, 24, FontWeight.w700)),
      ],
      const Spacer(),
      if (rest.isNotEmpty) ...[
        const SizedBox(height: 12),
        const YearLabel('Then'),
        const SizedBox(height: 12),
        then,
      ],
    ]);
  }

  // ---- 7 · month by month ------------------------------------------------

  Widget _months() {
    final months = year.months.take(12).toList();
    var fullest = 0;
    for (final (index, month) in months.indexed) {
      if (month.listened > months[fullest].listened) fullest = index;
    }
    final any = months[fullest].listened > Duration.zero;
    final across = wide ? 6 : 3;
    final width = wide ? canvas.width - 192 : _tallWidth;
    final size = wide ? 164.0 : math.min(106.0, (width - 24) / 3);
    final between = (width - across * size) / (across - 1);
    Widget cell(int index) {
      final month = months[index];
      final lit = any && index == fullest;
      final ink = lit ? Palette.accent : Colors.white;
      // The months come in the year's order, December first.
      final name = wide
          ? monthName(monthAt(index))
          : monthShort(monthAt(index));
      return Semantics(
        label: [
          monthName(monthAt(index)),
          if (month.album case final album?) '${album.title}, ${album.artist}',
          hoursWords(month.listened),
        ].join(', '),
        excludeSemantics: true,
        child: _column(width: size, [
          Opacity(
            opacity: month.listened == Duration.zero ? .45 : 1,
            child: YearCover(
              source: heardAlbumArt(month.album),
              size: size,
              name: month.album?.title ?? '',
              radius: wide ? 8 : 6,
              ring: lit ? Palette.accent : null,
            ),
          ),
          SizedBox(height: wide ? 8 : 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.fade,
                  style: wide
                      ? YearType.of(14, 18, FontWeight.w700, color: ink)
                      : YearType.of(12, 14, FontWeight.w700, color: ink),
                ),
              ),
              Text(
                month.listened == Duration.zero
                    ? '–'
                    : hoursShort(month.listened),
                style: wide
                    ? YearType.of(
                        14,
                        18,
                        FontWeight.w600,
                        color: ink,
                        alpha: lit ? 1 : .7,
                      )
                    : YearType.of(
                        12,
                        14,
                        FontWeight.w600,
                        color: ink,
                        alpha: lit ? 1 : .7,
                      ),
              ),
            ],
          ),
        ]),
      );
    }

    final grid = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var row = 0; row * across < months.length; row++) ...[
          if (row > 0) SizedBox(height: wide ? 24 : 14),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (
                var index = row * across;
                index < math.min(months.length, (row + 1) * across);
                index++
              ) ...[
                if (index > row * across) SizedBox(width: between),
                cell(index),
              ],
            ],
          ),
        ],
      ],
    );
    final footer = any
        ? Text(
            '${monthName(monthAt(fullest))} was the fullest: '
            '${hoursWords(months[fullest].listened, estimated: year.total.estimated)}.',
            style: YearType.small(),
          )
        : null;
    if (wide) {
      return _across(
        Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const YearLabel('Month by month'),
            _gap10,
            Text('The album of each month', style: YearType.heading(44, 48)),
            const SizedBox(height: 34),
            grid,
            if (footer != null) ...[const SizedBox(height: 26), footer],
          ],
        ),
      );
    }
    return _tall([
      const YearLabel('Month by month'),
      _gap10,
      Text('The album of each month', style: YearType.heading(27, 32)),
      const SizedBox(height: 20),
      grid,
      const Spacer(),
      if (footer != null) ...[const SizedBox(height: 8), footer],
    ]);
  }

  // ---- 8 · the clock, and the days of the week ---------------------------

  Widget _clock() {
    final clock = year.clock;
    final busiest = clock.indexOf(clock.fold<int>(0, math.max));
    final days = year.weekdays.take(7).toList();
    var most = 0;
    for (final (index, day) in days.indexed) {
      if (day > days[most]) most = index;
    }
    final anyDay = days.length == 7 && days[most] > Duration.zero;
    final (whole, _) = listenedFigure(year.total.listened);
    final ofAll = anyDay
        ? '${hoursWords(days[most], estimated: year.total.estimated)} '
              'of the $whole.'
        : null;
    Widget ring(double size) => YearClock(
      counts: clock,
      size: size,
      child: MergeSemantics(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              hourWords(busiest),
              style: YearType.of(
                size * .153,
                size * .16,
                FontWeight.w900,
                spacing: -.03,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'your busiest hour',
              style: size > 400 ? YearType.small(16, 22) : YearType.small(),
            ),
          ],
        ),
      ),
    );
    Widget bars(double height, double labelSize) => YearBars(
      values: [for (final day in days) day.inMinutes],
      height: height,
      peak: most,
      labels: [for (final day in yearWeekdays) day.substring(0, 3)],
      says: 'How long on each day of the week',
      gap: 8,
      radius: 4,
      lit: Palette.accent,
      labelSize: labelSize,
    );
    final heading = '${yearWeekdays[most]}s most of all.';
    String sentence(String words) =>
        words[0].toUpperCase() + words.substring(1);
    if (wide) {
      return _sideBySide(
        SizedBox(width: 470, child: Center(child: ring(440))),
        _column([
          const YearLabel('When you listened'),
          if (anyDay) ...[
            const SizedBox(height: 16),
            Text(heading, style: YearType.heading(56, 60)),
            _gap10,
            Text(sentence(ofAll!), style: YearType.body(22, 30)),
            const SizedBox(height: 40),
            bars(150, 13),
          ],
        ]),
      );
    }
    return _tall([
      const YearLabel('When you listened'),
      const SizedBox(height: 26),
      Center(child: ring(math.min(340, _tallWidth))),
      const Spacer(),
      if (anyDay) ...[
        const SizedBox(height: 20),
        Text(heading, style: YearType.heading(26, 30)),
        _gap4,
        Text(sentence(ofAll!), style: YearType.body(15, 24)),
        const SizedBox(height: 16),
        bars(92, 11),
      ],
    ]);
  }

  // ---- 9 · the day most was listened on ----------------------------------

  Widget _biggestDay() {
    final day = year.biggestDay!;
    final hours = day.listened.inMinutes ~/ 60;
    final minutes = day.listened.inMinutes % 60;
    final about = year.total.estimated ? 'about' : null;
    Widget length(double size, double line, double unit) => MergeSemantics(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.bottomLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            if (about != null) ...[
              Text(about, style: YearType.strong(unit, unit + 4)),
              SizedBox(width: size * .08),
            ],
            if (hours > 0) ...[
              Text('$hours', style: YearType.giant(size, line)),
              SizedBox(width: size * .05),
              Text('h', style: YearType.strong(unit, unit + 4)),
              SizedBox(width: size * .13),
            ],
            Text('$minutes', style: YearType.giant(size, line)),
            SizedBox(width: size * .05),
            Text('min', style: YearType.strong(unit, unit + 4)),
          ],
        ),
      ),
    );
    final first = day.first;
    final last = day.last;
    final songs = '${counted(day.plays)} ${day.plays == 1 ? 'song' : 'songs'}';
    final told = switch ((first, last)) {
      (final first?, final last?) when first.at != last.at =>
        '$songs, from ${timeWords(_local(first.at))} '
            '${partOfDay(_local(first.at).hour)} until '
            '${timeWords(_local(last.at))} ${partOfDay(_local(last.at).hour)}.',
      _ => '$songs.',
    };
    final facts = [
      if (first != null)
        YearFact(
          first.title,
          'the first song, ${timeWords(_local(first.at))}',
          whole: false,
        ),
      if (last != null && last.at != first?.at)
        YearFact(
          last.title,
          'the last, ${timeWords(_local(last.at))}',
          whole: false,
        ),
    ];
    final mostly = [
      for (final album in day.albums.take(3))
        YearRow(
          height: wide ? 64 : 60,
          titleSize: 16,
          picture: YearCover(
            source: heardAlbumArt(album),
            size: wide ? 52 : 48,
            name: album.title,
          ),
          title: album.title,
          detail: '${album.artist} · ${playsWords(album.plays)}',
        ),
    ];
    final strip = day.blocks.isEmpty
        ? null
        : _DayStrip(blocks: day.blocks, height: wide ? 72 : 56);
    final factRow = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (index, fact) in facts.indexed) ...[
          if (index > 0) const SizedBox(width: 16),
          Expanded(flex: index == 0 ? 3 : 2, child: fact),
        ],
      ],
    );
    if (wide) {
      return _sideBySide(
        _column(width: 470, [
          const YearLabel('Your biggest day'),
          _gap10,
          Text(weekdayDate(day.day), style: YearType.heading(44, 48)),
          const SizedBox(height: 30),
          length(170, 140, 36),
          const SizedBox(height: 22),
          Text(told, style: YearType.body(22, 30)),
        ]),
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?strip,
            if (facts.isNotEmpty) ...[const SizedBox(height: 26), factRow],
            if (mostly.isNotEmpty) ...[
              const SizedBox(height: 36),
              const YearLabel('Mostly'),
              const SizedBox(height: 6),
              ...mostly,
            ],
          ],
        ),
      );
    }
    return _tall([
      const YearLabel('Your biggest day'),
      _gap10,
      Text(weekdayDate(day.day), style: YearType.heading(34, 38)),
      const SizedBox(height: 26),
      length(124, 104, 26),
      const SizedBox(height: 16),
      Text(told, style: YearType.body()),
      if (strip != null) ...[const SizedBox(height: 28), strip],
      if (facts.isNotEmpty) ...[const SizedBox(height: 22), factRow],
      const Spacer(),
      if (mostly.isNotEmpty) ...[
        const SizedBox(height: 12),
        const YearLabel('Mostly'),
        _gap4,
        ...mostly,
      ],
    ]);
  }

  // ---- 10 · what was new -------------------------------------------------

  Widget _fresh() {
    final fresh = year.fresh!;
    final stuck = fresh.stuck;
    Widget count(int number, String what, double size, double line) =>
        MergeSemantics(
          child: _column([
            Transform.translate(
              offset: Offset(-size * .03, 0),
              child: Text(counted(number), style: YearType.giant(size, line)),
            ),
            Text(
              what,
              style: wide
                  ? YearType.of(22, 30, FontWeight.w700)
                  : YearType.of(17, 24, FontWeight.w700),
            ),
          ]),
        );
    Widget counts(double size, double line, double gap) => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          count(
            fresh.artists,
            fresh.artists == 1 ? 'artist' : 'artists',
            size,
            line,
          ),
          SizedBox(width: gap),
          count(fresh.songs, fresh.songs == 1 ? 'song' : 'songs', size, line),
        ],
      ),
    );
    Widget? box;
    if (stuck != null) {
      final artist = stuck.artist;
      final first = stuck.firstPlayed == null
          ? null
          : _local(stuck.firstPlayed!);
      final amongTop = year.artists.any(
        (one) =>
            one.artist.name == artist.name ||
            (artist.artistId != null && one.artist.artistId == artist.artistId),
      );
      // From the month they were first heard, where that is in the year:
      // its months begin with December.
      final from = first != null && yearOfDay(first) == year.year
          ? placeOfMonth(first.month)
          : 0;
      final months = stuck.months.length == 12
          ? stuck.months.sublist(from)
          : const <int>[];
      final since = '${playsWords(artist.plays)} since';
      final more = amongTop ? ', enough to make your top five.' : '.';
      box = Container(
        padding: EdgeInsets.all(wide ? 28 : 18),
        decoration: BoxDecoration(
          color: const Color(0x4D000000),
          borderRadius: BorderRadius.circular(wide ? 22 : 18),
        ),
        child: _column([
          const YearLabel('The one that stuck'),
          SizedBox(height: wide ? 18 : 14),
          MergeSemantics(
            child: Row(
              children: [
                YearCover(
                  source: heardArtistArt(artist),
                  size: wide ? 120 : 92,
                  name: artist.name,
                  circle: true,
                ),
                SizedBox(width: wide ? 20 : 16),
                Expanded(
                  child: _column([
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        artist.name,
                        style: wide
                            ? YearType.heading(44, 48)
                            : YearType.heading(32, 36),
                      ),
                    ),
                    if (first != null) ...[
                      _gap4,
                      Text(
                        'First heard ${dateWordsIn(first, year.year)}',
                        style: wide ? YearType.small(15, 20) : YearType.small(),
                      ),
                    ],
                  ]),
                ),
              ],
            ),
          ),
          SizedBox(height: wide ? 18 : 14),
          Semantics(
            label: '$since$more',
            excludeSemantics: true,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: since,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  TextSpan(text: more),
                ],
              ),
              style: wide ? YearType.body(18, 26) : YearType.body(16, 24),
            ),
          ),
          if (months.length > 1) ...[
            SizedBox(height: wide ? 22 : 16),
            YearBars(
              values: months,
              height: wide ? 70 : 40,
              figures: true,
              labels: [
                for (var place = from; place < 12; place++)
                  monthShort(monthAt(place)),
              ],
              says: 'Their plays in each month since',
              gap: 8,
              radius: 4,
              plain: const Color(0xCCFFFFFF),
            ),
          ],
        ]),
      );
    }
    final faces = fresh.also.take(4).toList();
    final face = wide ? 64.0 : 56.0;
    final also = faces.isEmpty
        ? null
        : Row(
            mainAxisAlignment: wide
                ? MainAxisAlignment.start
                : MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (index, artist) in faces.indexed) ...[
                if (wide && index > 0) const SizedBox(width: 20),
                Semantics(
                  label: artist.name,
                  excludeSemantics: true,
                  child: SizedBox(
                    width: wide ? 88 : 72,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        YearCover(
                          source: heardArtistArt(artist),
                          size: face,
                          name: artist.name,
                          circle: true,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          artist.name,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: YearType.of(12, 15, FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          );
    final label = YearLabel('New to you in ${year.year}');
    if (wide) {
      final left = _column(width: box == null ? null : 470, [
        label,
        const SizedBox(height: 16),
        counts(150, 130, 44),
        if (also != null) ...[
          const SizedBox(height: 44),
          const YearLabel('Also new'),
          const SizedBox(height: 14),
          also,
        ],
      ]);
      return box == null
          ? _across(Row(children: [left]))
          : _sideBySide(left, box);
    }
    return _tall([
      label,
      const SizedBox(height: 16),
      counts(96, 88, 28),
      if (box != null) ...[const SizedBox(height: 30), box],
      const Spacer(),
      if (also != null) ...[
        const SizedBox(height: 12),
        const YearLabel('Also new'),
        const SizedBox(height: 12),
        also,
      ],
    ]);
  }

  // ---- 11 · how it was listened to ---------------------------------------

  static const _shades = [
    Colors.white,
    Color(0xA8FFFFFF),
    Color(0x66FFFFFF),
    Color(0x33FFFFFF),
  ];

  static IconData _platformIcon(String platform) => switch (platform) {
    'phone' => Icons.smartphone,
    'computer' => Icons.computer,
    'tablet' => Icons.tablet_android,
    'web' => Icons.language,
    _ => Icons.devices_other,
  };

  Widget _how() {
    final how = year.how!;
    // Four at most: what is left over goes together at the end.
    final sources = [
      ...how.sources.take(how.sources.length > 4 ? 3 : 4),
      if (how.sources.length > 4)
        YearShare(
          name: 'other',
          share: how.sources.skip(3).fold(0, (sum, one) => sum + one.share),
        ),
    ];
    final text = wide ? 18.0 : 16.0;
    final bar = sources.isEmpty
        ? null
        : Semantics(
            label: 'What it was played from',
            image: true,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(wide ? 10 : 8),
              child: SizedBox(
                height: wide ? 20 : 16,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (index, source) in sources.indexed) ...[
                      if (index > 0) const SizedBox(width: 3),
                      Expanded(
                        flex: math.max(1, source.share),
                        child: ColoredBox(color: _shades[index]),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
    final legend = [
      for (final (index, source) in sources.indexed)
        MergeSemantics(
          child: SizedBox(
            height: wide ? 40 : 34,
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: _shades[index],
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    sourceName(source.name),
                    style: YearType.of(text, text + 4, FontWeight.w600),
                  ),
                ),
                Text(
                  '${source.share}%',
                  style: YearType.strong(text, text + 4),
                ),
              ],
            ),
          ),
        ),
    ];
    final devices = [
      for (final platform in how.platforms.take(5))
        MergeSemantics(
          child: SizedBox(
            height: wide ? 46 : 40,
            child: Row(
              children: [
                Icon(
                  _platformIcon(platform.name),
                  size: 22,
                  color: const Color(0xCCFFFFFF),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  width: wide ? 100 : 88,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      platformName(platform.name),
                      style: YearType.of(text, text + 4, FontWeight.w600),
                    ),
                  ),
                ),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: SizedBox(
                      height: 6,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          const ColoredBox(color: _line),
                          FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: (platform.share / 100)
                                .clamp(0, 1)
                                .toDouble(),
                            child: const DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.all(
                                  Radius.circular(3),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 48,
                  child: Text(
                    '${platform.share}%',
                    textAlign: TextAlign.end,
                    style: YearType.strong(text, text + 4),
                  ),
                ),
              ],
            ),
          ),
        ),
    ];
    final party = how.party < const Duration(minutes: 30)
        ? null
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: const Color(0x4D000000),
              borderRadius: BorderRadius.circular(16),
            ),
            child: MergeSemantics(
              child: Row(
                children: [
                  const Icon(Icons.group, size: 26, color: Colors.white),
                  const SizedBox(width: 14),
                  Expanded(
                    child: _column([
                      Text(
                        '${hoursWords(how.party)} with other people',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: YearType.strong(18, 22),
                      ),
                      Text('in listen parties', style: YearType.small()),
                    ]),
                  ),
                ],
              ),
            ),
          );
    const divider = Divider(height: 1, thickness: 1, color: _line);
    final headline = howHeadline(how);
    final lists = [
      ?bar,
      if (legend.isNotEmpty) SizedBox(height: wide ? 14 : 10),
      ...legend,
      if (legend.isNotEmpty && devices.isNotEmpty) ...[
        SizedBox(height: wide ? 20 : 14),
        divider,
        SizedBox(height: wide ? 16 : 12),
      ],
      ...devices,
    ];
    if (wide) {
      final left = _column(width: 470, [
        const YearLabel('How you listened'),
        const SizedBox(height: 14),
        Text(headline, style: YearType.heading(48, 52)),
        if (party != null) ...[const SizedBox(height: 36), party],
      ]);
      return lists.isEmpty
          ? _across(Row(children: [left]))
          : _sideBySide(
              left,
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: lists,
              ),
            );
    }
    return _tall([
      const YearLabel('How you listened'),
      _gap10,
      Text(headline, style: YearType.heading(30, 34)),
      const SizedBox(height: 26),
      ...lists,
      const Spacer(),
      if (party != null) ...[const SizedBox(height: 12), party],
    ]);
  }

  // ---- 12 · the playlist -------------------------------------------------

  Widget _playlist() {
    final playlist = year.playlist;
    final covers =
        [
          for (final song in year.songs) ?heardSongArt(song),
          ...yearCovers(year),
        ].fold(<ArtSource>[], (covers, cover) {
          if (!covers.contains(cover)) covers.add(cover);
          return covers;
        });
    final songs = playlist.songs == 1
        ? 'The song you played most.'
        : 'The ${counted(playlist.songs)} songs you played most, in the '
              'order they arrived.';
    final words = playlist.duration > Duration.zero
        ? '$songs ${spanWords(playlist.duration)}.'
        : songs;
    final actions = _PlaylistActions(year: year, wide: wide, onLeave: onLeave);
    final kept = Text(
      'Kept under Listening › Years',
      textAlign: wide ? TextAlign.start : TextAlign.center,
      style: YearType.small(),
    );
    if (wide) {
      final right = _column([
        const YearLabel('Take it with you'),
        const SizedBox(height: 16),
        Text(yearName(year.year), style: YearType.heading(72, 76)),
        const SizedBox(height: 12),
        Text(words, style: YearType.body(22, 30)),
        const SizedBox(height: 40),
        actions,
        const SizedBox(height: 18),
        kept,
      ]);
      return covers.isEmpty
          ? _across(Row(children: [Expanded(child: right)]))
          : _sideBySide(
              SizedBox(
                width: 480,
                child: Center(child: _Fan(covers: covers, size: 250)),
              ),
              right,
            );
    }
    return _tall([
      const YearLabel('Take it with you'),
      const SizedBox(height: 30),
      if (covers.isNotEmpty) ...[
        Center(child: _Fan(covers: covers, size: 170)),
        const SizedBox(height: 26),
      ],
      Text(yearName(year.year), style: YearType.heading(46, 50)),
      const SizedBox(height: 8),
      Text(words, style: YearType.body()),
      const Spacer(),
      const SizedBox(height: 16),
      actions,
      const SizedBox(height: 16),
      kept,
    ]);
  }
}

/// A day from its first listening to its last: a block for each stretch,
/// in its album's color, over the hours.
class _DayStrip extends ConsumerWidget {
  const _DayStrip({required this.blocks, required this.height});

  final List<YearBlock> blocks;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = [
      for (final block in blocks)
        switch (heardAlbumArt(block.album)) {
          final art? => switch (ref.watch(artColorsProvider(art)).value) {
            final cover? => cover.accent,
            null => const Color(0x99FFFFFF),
          },
          null => const Color(0x99FFFFFF),
        },
    ];
    return Semantics(
      label: 'The day, hour by hour',
      image: true,
      child: CustomPaint(
        size: Size(double.infinity, height + 24),
        painter: _DayPainter(blocks, colors, height),
      ),
    );
  }
}

class _DayPainter extends CustomPainter {
  const _DayPainter(this.blocks, this.colors, this.height);

  final List<YearBlock> blocks;
  final List<Color> colors;
  final double height;

  @override
  void paint(Canvas canvas, Size size) {
    // From six in the morning, or the hour of the first of it if earlier,
    // to midnight, or the hour the last of it ended.
    var from = 360;
    var to = 1440;
    for (final block in blocks) {
      from = math.min(from, block.fromMin ~/ 60 * 60);
      to = math.max(to, (block.toMin / 60).ceil() * 60);
    }
    final span = math.max(60, to - from);
    double at(num minute) => size.width * (minute - from) / span;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0, size.width, height),
        const Radius.circular(6),
      ),
      Paint()..color = const Color(0x47000000),
    );
    for (final (index, block) in blocks.indexed) {
      final box = RRect.fromRectAndRadius(
        Rect.fromLTRB(
          at(block.fromMin),
          0,
          math.max(at(block.toMin), at(block.fromMin) + 3),
          height,
        ),
        const Radius.circular(4),
      );
      canvas
        ..drawRRect(box, Paint()..color = colors[index])
        ..drawRRect(
          box.deflate(.5),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = const Color(0x40FFFFFF),
        );
    }
    for (final (minute, text) in const [
      (0, 'midnight'),
      (360, '6 am'),
      (720, 'noon'),
      (1080, '6 pm'),
      (1440, 'midnight'),
    ]) {
      if (minute < from || minute > to) continue;
      final label = TextPainter(
        text: TextSpan(text: text, style: YearType.small(11, 18)),
        textDirection: TextDirection.ltr,
      )..layout();
      final left = (at(minute) - label.width / 2)
          .clamp(0.0, math.max(0.0, size.width - label.width))
          .toDouble();
      label.paint(canvas, Offset(left, height + 6));
    }
  }

  @override
  bool shouldRepaint(_DayPainter old) =>
      old.blocks != blocks || old.colors != colors || old.height != height;
}

/// Up to five covers fanned out, the first on top.
class _Fan extends StatelessWidget {
  const _Fan({required this.covers, required this.size});

  final List<ArtSource> covers;
  final double size;

  /// How each lies, the top one last: turned, and moved, as drawn for a
  /// cover 170 across.
  static const _lie = [
    (-15.0, -78.0, 20.0),
    (-7.0, -40.0, 7.0),
    (13.0, 78.0, 18.0),
    (6.0, 40.0, 7.0),
    (0.0, 0.0, 0.0),
  ];

  @override
  Widget build(BuildContext context) {
    final by = size / 170;
    final shown = covers.take(_lie.length).toList();
    // The fewer there are, the nearer the top one they lie.
    final lie = _lie.sublist(_lie.length - shown.length);
    return ExcludeSemantics(
      child: SizedBox(
        width: size + 156 * by,
        height: size + 40 * by,
        child: Stack(
          alignment: Alignment.topCenter,
          clipBehavior: Clip.none,
          children: [
            for (final (index, (turn, dx, dy)) in lie.indexed)
              Transform.translate(
                offset: Offset(dx * by, dy * by),
                child: Transform.rotate(
                  angle: turn * math.pi / 180,
                  child: YearCover(
                    // The most played is drawn last, over the others.
                    source: shown[shown.length - 1 - index],
                    size: size,
                    name: '',
                    radius: 10 * by,
                    shadow: true,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The last card's buttons: keep the year's songs as a playlist, and play
/// them. Once kept, the first says so and opens it.
class _PlaylistActions extends ConsumerStatefulWidget {
  const _PlaylistActions({
    required this.year,
    required this.wide,
    required this.onLeave,
  });

  final YearSummary year;
  final bool wide;
  final VoidCallback onLeave;

  @override
  ConsumerState<_PlaylistActions> createState() => _PlaylistActionsState();
}

class _PlaylistActionsState extends ConsumerState<_PlaylistActions> {
  /// The playlist made here, where the summary does not yet say so.
  String? _made;
  bool _saving = false;
  bool _starting = false;

  String? get _id => _made ?? widget.year.playlist.playlistId;

  /// Makes the playlist, or finds the one made already.
  Future<Playlist?> _make() async {
    final (:container, :messenger) = actingOf(context);
    try {
      final playlist = await container
          .read(serverApiProvider)
          .makeYearPlaylist(
            widget.year.year,
            utcOffset: container.read(clockProvider)().timeZoneOffset,
          );
      container
        ..invalidate(playlistsProvider)
        ..invalidate(playlistProvider(playlist.id))
        ..invalidate(yearProvider(widget.year.year));
      if (mounted) setState(() => _made = playlist.id);
      return playlist;
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
      return null;
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await _make();
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _play() async {
    setState(() => _starting = true);
    final playlist = await _make();
    if (playlist != null && mounted) {
      await playPlaylist(
        context,
        ref,
        PlaylistPlace(playlist.id),
        name: playlist.name,
      );
    }
    if (mounted) setState(() => _starting = false);
  }

  void _open() {
    final id = _id;
    if (id == null) return;
    openPlace(ref, PlaylistPlace(id));
    widget.onLeave();
  }

  @override
  Widget build(BuildContext context) {
    final saved = _id != null;
    final first = saved
        ? Container(
            height: 52,
            padding: const EdgeInsets.only(left: 20, right: 6),
            decoration: BoxDecoration(
              color: const Color(0x24FFFFFF),
              borderRadius: BorderRadius.circular(26),
            ),
            child: Row(
              children: [
                const Icon(Icons.check, size: 20, color: Colors.white),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Saved',
                    style: YearType.of(16, 20, FontWeight.w700),
                  ),
                ),
                SizedBox(
                  height: 40,
                  child: FilledButton(
                    onPressed: _open,
                    style: const ButtonStyle(
                      backgroundColor: WidgetStatePropertyAll(Colors.white),
                      foregroundColor: WidgetStatePropertyAll(yearNight),
                      padding: WidgetStatePropertyAll(
                        EdgeInsets.symmetric(horizontal: 20),
                      ),
                    ),
                    child: Text(
                      'Open',
                      style: YearType.of(
                        15,
                        20,
                        FontWeight.w700,
                        color: yearNight,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          )
        : YearPill(
            label: 'Save as a playlist',
            icon: Icons.add,
            busy: _saving,
            onPressed: _starting ? null : _save,
          );
    final play = YearPill(
      label: 'Play it',
      icon: Icons.play_arrow_rounded,
      outlined: true,
      busy: _starting,
      onPressed: _saving ? null : _play,
    );
    return widget.wide
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(width: 260, child: first),
              const SizedBox(width: 12),
              SizedBox(width: 170, child: play),
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [first, const SizedBox(height: 10), play],
          );
  }
}
