import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/year/year_words.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/theme/typography.dart';
import 'package:modulo/widgets/art_image.dart';

/// The dark every card of the story fades into at its foot.
const yearNight = Color(0xFF0B0D10);

/// The type of the story: white on each card's color, whatever the app's
/// own theme has.
abstract final class YearType {
  static TextStyle of(
    double size,
    double line,
    FontWeight weight, {
    double spacing = 0,
    double alpha = 1,
    Color color = Colors.white,
  }) => TextStyle(
    fontFamily: fontFamily,
    fontSize: size,
    height: line / size,
    leadingDistribution: TextLeadingDistribution.even,
    fontWeight: weight,
    letterSpacing: spacing * size,
    color: color.withValues(alpha: color.a * alpha),
    decoration: TextDecoration.none,
    fontFeatures: tabularFigures,
  );

  /// What a card is of, small and spaced over it.
  static final label = of(12, 16, FontWeight.w700, spacing: .14, alpha: .74);

  /// A name, or a line that says the most of a card.
  static TextStyle heading(double size, [double? line]) =>
      of(size, line ?? size + 4, FontWeight.w800, spacing: -.02);

  /// A figure the card is about.
  static TextStyle giant(double size, double line) =>
      of(size, line, FontWeight.w900, spacing: -.045);

  static TextStyle body([double size = 17, double line = 24]) =>
      of(size, line, FontWeight.w500, alpha: .84);

  static TextStyle small([double size = 13, double line = 18]) =>
      of(size, line, FontWeight.w600, alpha: .74);

  static TextStyle strong(double size, double line) =>
      of(size, line, FontWeight.w800);
}

/// What a card is of, over it: "YOUR TOP ARTIST".
class YearLabel extends StatelessWidget {
  const YearLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    label: text,
    excludeSemantics: true,
    child: Text(text.toUpperCase(), style: YearType.label),
  );
}

/// Two colors mixed, [share] of the way from [a] to [b].
Color mixed(Color a, Color b, double share) => Color.lerp(a, b, share)!;

/// A card's own backdrop: its color lighting the top corner, over the same
/// color deepening into the dark at the foot.
class YearBackdrop extends StatelessWidget {
  const YearBackdrop({super.key, required this.light, required this.deep});

  final Color light;
  final Color deep;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [mixed(light, deep, .5), deep, yearNight],
        stops: const [0, .58, 1],
      ),
    ),
    child: CustomPaint(painter: _Glow(light), child: const SizedBox.expand()),
  );
}

class _Glow extends CustomPainter {
  const _Glow(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // An oval 130% of the width by 60% of the height, about a point 15%
    // along the top edge.
    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..translate(size.width * .15, 0)
      ..scale(size.width * 1.3, size.height * .6)
      ..drawPaint(
        Paint()
          ..shader = ui.Gradient.radial(
            Offset.zero,
            1,
            [color, color.withValues(alpha: 0)],
            const [0, .72],
          ),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_Glow old) => old.color != color;
}

/// A cover, or a photo, [size] across: the picture where there is one to
/// look for, and otherwise a plain tile in the card's color with [name].
class YearCover extends StatelessWidget {
  const YearCover({
    super.key,
    required this.source,
    required this.size,
    required this.name,
    this.radius = 6,
    this.circle = false,
    this.shadow = false,
    this.ring,
  });

  final ArtSource? source;
  final double size;
  final String name;
  final double radius;
  final bool circle;

  /// Lifted off the card, as the one a card is about.
  final bool shadow;

  /// Ringed in this color, as the fullest month's.
  final Color? ring;

  @override
  Widget build(BuildContext context) {
    final corners = BorderRadius.circular(circle ? size / 2 : radius);
    final Widget picture = switch (source) {
      final source? => ArtImage(
        source: source,
        size: size,
        circle: circle,
        radius: circle ? null : radius,
        icon: circle ? Icons.person : Icons.album,
      ),
      null => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        padding: EdgeInsets.all(size * .1),
        decoration: BoxDecoration(
          color: const Color(0x29FFFFFF),
          borderRadius: corners,
        ),
        child: Text(
          // Too small for a name: its first letter.
          size < 72 ? name.characters.take(1).toString().toUpperCase() : name,
          textAlign: TextAlign.center,
          maxLines: size < 72 ? 1 : 3,
          overflow: TextOverflow.ellipsis,
          style: YearType.of(
            size < 72 ? size * .42 : math.max(11, size * .1),
            size < 72 ? size * .5 : math.max(14, size * .13),
            FontWeight.w700,
            alpha: .9,
          ),
        ),
      ),
    };
    if (!shadow && ring == null) {
      return ExcludeSemantics(child: picture);
    }
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: corners,
          boxShadow: [
            if (ring case final ring?)
              BoxShadow(color: ring, spreadRadius: 3)
            else
              BoxShadow(
                color: const Color(0x8C000000),
                blurRadius: size * .2,
                offset: Offset(0, size * .085),
              ),
          ],
        ),
        child: picture,
      ),
    );
  }
}

/// A fact in two lines: what, large, and what it is, small under it.
class YearFact extends StatelessWidget {
  const YearFact(this.big, this.small, {super.key, this.whole = true});

  final String big;
  final String small;

  /// Whether [big] is made smaller to be read whole where it is too long,
  /// as a date is, rather than cut short, as a song's name is.
  final bool whole;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$big, $small',
    excludeSemantics: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (whole)
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(big, maxLines: 1, style: YearType.strong(21, 26)),
          )
        else
          Text(
            big,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: YearType.strong(21, 26),
          ),
        const SizedBox(height: 2),
        Text(
          small,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: YearType.small(),
        ),
      ],
    ),
  );
}

/// Every day of the year, a row to a month from the December it begins
/// in, lit where there was music: brighter the more of it, white along the
/// longest run, and ringed on the day most was listened.
class YearCalendar extends StatelessWidget {
  const YearCalendar({
    super.key,
    required this.year,
    this.cell = 8,
    this.gap = 2.6,
    this.rowGap = 3,
    this.label = 16,
  });

  final YearSummary year;
  final double cell;
  final double gap;
  final double rowGap;

  /// The room at the start of each row for its month's letter.
  final double label;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Every day of the year, lit where you listened',
    image: true,
    child: CustomPaint(
      size: Size(label + 31 * cell + 30 * gap, 12 * cell + 11 * rowGap),
      painter: _CalendarPainter(year, cell, gap, rowGap, label),
    ),
  );
}

class _CalendarPainter extends CustomPainter {
  _CalendarPainter(this.year, this.cell, this.gap, this.rowGap, this.label);

  final YearSummary year;
  final double cell;
  final double gap;
  final double rowGap;
  final double label;

  static const _blue = [.3, .5, .75, 1.0];
  static const _white = [.55, .7, .85, 1.0];

  @override
  void paint(Canvas canvas, Size size) {
    final first = yearStart(year.year);
    final streak = year.streak;
    final biggest = year.biggestDay?.day;
    final paint = Paint();
    // A row to a month, in the year's order: December first.
    for (final (place, start) in yearMonthStarts(year.year).indexed) {
      final month = start.month;
      final top = place * (cell + rowGap);
      final letter = TextPainter(
        text: TextSpan(
          text: monthName(month)[0],
          style: YearType.of(
            math.max(9, cell * .72),
            cell,
            FontWeight.w700,
            alpha: .6,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      letter.paint(canvas, Offset(0, top + (cell - letter.height) / 2));
      final days = DateTime.utc(start.year, month + 1, 0).day;
      for (var day = 1; day <= days; day++) {
        final date = DateTime.utc(start.year, month, day);
        final index = date.difference(first).inDays;
        final level = index < year.calendar.length
            ? (int.tryParse(year.calendar[index]) ?? 0).clamp(0, 4)
            : 0;
        final inRun =
            streak != null &&
            !date.isBefore(streak.from) &&
            !date.isAfter(streak.to);
        paint.color = switch (level) {
          0 => const Color(0x1AFFFFFF),
          _ when inRun || date == biggest => Colors.white.withValues(
            alpha: _white[level - 1],
          ),
          _ => Palette.accent.withValues(alpha: _blue[level - 1]),
        };
        final box = RRect.fromRectAndRadius(
          Rect.fromLTWH(label + (day - 1) * (cell + gap), top, cell, cell),
          const Radius.circular(2),
        );
        canvas.drawRRect(box, paint);
        if (date == biggest) {
          canvas.drawRRect(
            box.inflate(1.5),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..color = Palette.accent,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_CalendarPainter old) =>
      old.year != year || old.cell != cell || old.gap != gap;
}

/// What the calendar's colors mean, in a line or one over the other.
class CalendarLegend extends StatelessWidget {
  const CalendarLegend({super.key, required this.run, this.stacked = false});

  /// Whether a longest run is shown among the days.
  final bool run;
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    Widget entry(Color color, String text) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 6),
        Text(text, style: YearType.small()),
      ],
    );
    final entries = [
      entry(Palette.accent, 'A day with music'),
      if (run) entry(Colors.white, 'Your longest run'),
    ];
    return stacked
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (index, entry) in entries.indexed) ...[
                if (index > 0) const SizedBox(height: 8),
                entry,
              ],
            ],
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (index, entry) in entries.indexed) ...[
                if (index > 0) const SizedBox(width: 16),
                entry,
              ],
            ],
          );
  }
}

/// A bar for each of [values], as tall as it is of the most, the one at
/// [peak] white. Under each, [labels]' word for it; over each, with
/// [figures], its count.
class YearBars extends StatelessWidget {
  const YearBars({
    super.key,
    required this.values,
    required this.height,
    required this.says,
    this.peak,
    this.labels,
    this.figures = false,
    this.gap = 5,
    this.radius = 3,
    this.plain = const Color(0x6BFFFFFF),
    this.lit = Colors.white,
    this.labelSize = 10,
  });

  final List<num> values;

  /// How tall the tallest is.
  final double height;

  /// What they show, for someone who cannot see them.
  final String says;
  final int? peak;
  final List<String>? labels;
  final bool figures;
  final double gap;
  final double radius;
  final Color plain;
  final Color lit;
  final double labelSize;

  @override
  Widget build(BuildContext context) {
    final most = values.fold<num>(0, math.max);
    return Semantics(
      label: says,
      image: true,
      excludeSemantics: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final (index, value) in values.indexed) ...[
            if (index > 0) SizedBox(width: gap),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (figures) ...[
                    Text(
                      '$value',
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      softWrap: false,
                      style: YearType.of(11, 13, FontWeight.w700, alpha: .8),
                    ),
                    const SizedBox(height: 5),
                  ],
                  Container(
                    height: most == 0
                        ? 3
                        : math.max(3, (height * value / most).roundToDouble()),
                    decoration: BoxDecoration(
                      color: index == peak ? lit : plain,
                      borderRadius: BorderRadius.circular(radius),
                    ),
                  ),
                  if (labels case final labels?) ...[
                    const SizedBox(height: 6),
                    Text(
                      labels[index],
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.clip,
                      style: YearType.of(
                        labelSize,
                        labelSize + 2,
                        FontWeight.w700,
                        color: index == peak ? lit : Colors.white,
                        alpha: index == peak ? 1 : .66,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The hours of the day round a ring, midnight at the top: a stroke for
/// each, as long as it was listened in, the busiest in the accent.
class YearClock extends StatelessWidget {
  const YearClock({
    super.key,
    required this.counts,
    required this.size,
    required this.child,
  });

  final List<int> counts;
  final double size;

  /// What stands in the middle: the busiest hour.
  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: Semantics(
            label: 'Listening by hour of the day',
            image: true,
            child: CustomPaint(painter: _ClockPainter(counts)),
          ),
        ),
        child,
        for (final (alignment, text) in const [
          (Alignment(0, -1.08), 'midnight'),
          (Alignment(0, 1.08), 'noon'),
          (Alignment(1.06, 0), '6 am'),
          (Alignment(-1.06, 0), '6 pm'),
        ])
          Align(
            alignment: alignment,
            child: ExcludeSemantics(
              child: Text(text, style: YearType.small(11, 14)),
            ),
          ),
      ],
    ),
  );
}

class _ClockPainter extends CustomPainter {
  const _ClockPainter(this.counts);

  final List<int> counts;

  @override
  void paint(Canvas canvas, Size size) {
    // As drawn for a ring 340 across.
    final by = size.width / 340;
    final center = size.center(Offset.zero);
    final inner = 92 * by;
    final most = counts.fold<int>(0, math.max);
    final top = counts.indexOf(most);
    canvas.drawCircle(
      center,
      inner - 12 * by,
      Paint()..color = const Color(0x38000000),
    );
    final stroke = Paint()
      ..strokeWidth = 8.5 * by
      ..strokeCap = StrokeCap.round;
    for (final (hour, count) in counts.indexed) {
      final angle = (hour * 15 - 90) * math.pi / 180;
      final outer = inner + math.max(3, most == 0 ? 0 : 70 * count / most) * by;
      final along = Offset(math.cos(angle), math.sin(angle));
      stroke.color = hour == top && most > 0
          ? Palette.accent
          : const Color(0x80FFFFFF);
      canvas.drawLine(center + along * inner, center + along * outer, stroke);
    }
  }

  @override
  bool shouldRepaint(_ClockPainter old) => old.counts != counts;
}

/// A row of a list on a card: its place, its picture, what it is called
/// with a line under it, and a count.
class YearRow extends StatelessWidget {
  const YearRow({
    super.key,
    required this.height,
    required this.picture,
    required this.title,
    this.rank,
    this.detail,
    this.under,
    this.count,
    this.titleSize = 17,
  });

  final double height;
  final int? rank;
  final Widget picture;
  final String title;
  final String? detail;

  /// In the detail's place, such as a bar.
  final Widget? under;
  final String? count;
  final double titleSize;

  @override
  Widget build(BuildContext context) => Semantics(
    label: [
      if (rank case final rank?) '$rank',
      title,
      ?detail,
      if (count case final count?) '$count plays',
    ].join(', '),
    excludeSemantics: true,
    child: SizedBox(
      height: height,
      child: Row(
        children: [
          if (rank case final rank?) ...[
            SizedBox(
              width: 26,
              child: Text(
                '$rank',
                style: YearType.of(
                  titleSize + 10,
                  titleSize + 10,
                  FontWeight.w900,
                  spacing: -.03,
                  alpha: .62,
                ),
              ),
            ),
            const SizedBox(width: 12),
          ],
          picture,
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: YearType.of(titleSize, titleSize + 5, FontWeight.w700),
                ),
                if (detail case final detail?)
                  Text(
                    detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: YearType.small(),
                  ),
                if (under case final under?) ...[
                  const SizedBox(height: 6),
                  under,
                ],
              ],
            ),
          ),
          if (count case final count?) ...[
            const SizedBox(width: 12),
            Text(count, style: YearType.strong(titleSize + 1, titleSize + 5)),
          ],
        ],
      ),
    ),
  );
}

/// A wide, round-ended button of the story: white, or outlined in white.
class YearPill extends StatelessWidget {
  const YearPill({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.trailing,
    this.outlined = false,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final IconData? trailing;
  final bool outlined;

  /// At work on what it was pressed for.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final ink = outlined ? Colors.white : yearNight;
    final text = YearType.of(16, 20, FontWeight.w700, color: ink);
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (busy)
          SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: ink),
          )
        else if (icon case final icon?)
          Icon(icon, size: 20, color: ink),
        if (busy || icon != null) const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text,
          ),
        ),
        if (trailing case final trailing?) ...[
          const SizedBox(width: 8),
          Icon(trailing, size: 20, color: ink),
        ],
      ],
    );
    final shape = WidgetStatePropertyAll<OutlinedBorder>(
      StadiumBorder(
        side: outlined
            ? const BorderSide(color: Color(0x80FFFFFF), width: 1.5)
            : BorderSide.none,
      ),
    );
    return SizedBox(
      height: 52,
      child: outlined
          ? OutlinedButton(
              onPressed: busy ? null : onPressed,
              style: ButtonStyle(
                shape: shape,
                side: const WidgetStatePropertyAll(
                  BorderSide(color: Color(0x80FFFFFF), width: 1.5),
                ),
                foregroundColor: const WidgetStatePropertyAll(Colors.white),
                overlayColor: const WidgetStatePropertyAll(Color(0x1FFFFFFF)),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 24),
                ),
              ),
              child: child,
            )
          : FilledButton(
              onPressed: busy ? null : onPressed,
              style: ButtonStyle(
                shape: shape,
                backgroundColor: const WidgetStatePropertyAll(Colors.white),
                foregroundColor: const WidgetStatePropertyAll(yearNight),
                overlayColor: const WidgetStatePropertyAll(Color(0x1F000000)),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 24),
                ),
              ),
              child: child,
            ),
    );
  }
}
