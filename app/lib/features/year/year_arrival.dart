import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/year/year.dart';
import 'package:modulo/features/year/year_story.dart';
import 'package:modulo/features/year/year_words.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/adaptive_shell.dart' show desktopBreakpoint;
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/theme/typography.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/play_button.dart';

const _dusk = Color(0xFF12202E);
const _blue = Color(0xFF123A5E);

/// What stands for a year wherever it is listed: four of its covers in a
/// square, dimmed, with the year over them. Its name is beside it.
class YearMark extends ConsumerWidget {
  const YearMark({
    super.key,
    required this.year,
    required this.size,
    this.radius = Radii.cover,
  });

  final int year;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final covers = switch (ref.watch(yearProvider(year)).value) {
      final summary? => yearCovers(summary).take(4).toList(),
      null => const <ArtSource>[],
    };
    // Two or three fill the square between them.
    final tiles = switch (covers) {
      [final a, final b] => [a, b, b, a],
      [final a, final b, final c] => [a, b, c, a],
      _ => covers,
    };
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: SizedBox.square(
          dimension: size,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (tiles.isEmpty)
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [_dusk, _blue],
                    ),
                  ),
                )
              else if (tiles.length == 1)
                ArtImage(source: tiles.single, size: size, radius: 0)
              else
                Wrap(
                  children: [
                    for (final tile in tiles)
                      ArtImage(source: tile, size: size / 2, radius: 0),
                  ],
                ),
              if (tiles.isNotEmpty) const ColoredBox(color: Color(0x80080C12)),
              Center(
                child: Text(
                  '$year',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontFamily: fontFamily,
                    fontSize: (size * .34).roundToDouble(),
                    height: 1,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -size * .34 * .04,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Home's row for the year just over, until it has been opened: its name
/// over a fan of its covers. Pressed anywhere, it opens the look back.
/// [today] is the day it is ready, the year's 1 December, when it says
/// so.
class YearReady extends ConsumerStatefulWidget {
  const YearReady({super.key, required this.year, required this.today});

  final int year;
  final bool today;

  @override
  ConsumerState<YearReady> createState() => _YearReadyState();
}

class _YearReadyState extends ConsumerState<YearReady> {
  bool _hovered = false;

  static const _turns = [-6.0, 4.0, -3.0, 5.0];

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < desktopBreakpoint;
    final height = narrow ? 112.0 : 136.0;
    final cover = (height * .86).roundToDouble();
    final covers = switch (ref.watch(yearProvider(widget.year)).value) {
      final summary? => yearCovers(summary).take(narrow ? 4 : 9).toList(),
      null => const <ArtSource>[],
    };
    final name = yearName(widget.year);
    void open() => showYearStory(context, widget.year);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, 0),
      // Its words are read as they stand, and its button opens it: the
      // rest of it is pressed by a pointer or a finger only.
      child: Semantics(
        container: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: open,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Radii.card),
              child: SizedBox(
                height: height,
                child: LayoutBuilder(
                  builder: (context, box) {
                    final width = box.maxWidth;
                    // How much of the row the covers have, the words
                    // keeping what they need.
                    final fan = narrow
                        ? math.min(190.0, width * .53)
                        : math.min(760.0, width * .66);
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: const Alignment(-1, -.3),
                              end: const Alignment(1, .3),
                              colors: [
                                _dusk,
                                const Color(0xFF0F2A40),
                                _hovered ? const Color(0xFF174A78) : _blue,
                              ],
                              stops: const [0, .6, 1],
                            ),
                          ),
                        ),
                        Positioned(
                          right: -cover * .35,
                          top: (height - cover) / 2,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final (index, source) in covers.indexed) ...[
                                if (index > 0) SizedBox(width: narrow ? 8 : 14),
                                Transform.rotate(
                                  angle:
                                      _turns[index % _turns.length] *
                                      math.pi /
                                      180,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(8),
                                      boxShadow: const [
                                        BoxShadow(
                                          color: Color(0x73000000),
                                          blurRadius: 20,
                                          offset: Offset(0, 8),
                                        ),
                                      ],
                                    ),
                                    child: ArtImage(
                                      source: source,
                                      size: cover,
                                      radius: 8,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        Positioned(
                          left: 0,
                          top: 0,
                          bottom: 0,
                          width: math.max(
                            width - fan + (narrow ? 90 : 120),
                            narrow ? 200 : 300,
                          ),
                          child: const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [_dusk, _dusk, Color(0x0012202E)],
                                stops: [0, .62, 1],
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: narrow ? Space.lg : Space.xl,
                          top: 0,
                          bottom: 0,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (widget.today)
                                Semantics(
                                  label: 'Ready today',
                                  excludeSemantics: true,
                                  child: const Text(
                                    'READY TODAY',
                                    style: TextStyle(
                                      fontFamily: fontFamily,
                                      fontSize: 11,
                                      height: 16 / 11,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 11 * .14,
                                      color: Palette.accent,
                                    ),
                                  ),
                                ),
                              Text(
                                name,
                                style: TextStyle(
                                  fontFamily: fontFamily,
                                  fontSize: narrow ? 30 : 40,
                                  height: narrow ? 34 / 30 : 44 / 40,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: narrow ? -.9 : -1.2,
                                  color: Colors.white,
                                ),
                              ),
                              Text(
                                'A look back at your year',
                                style: TextStyle(
                                  fontFamily: fontFamily,
                                  fontSize: narrow ? 13 : 15,
                                  height: narrow ? 20 / 13 : 20 / 15,
                                  fontWeight: FontWeight.w500,
                                  color: const Color(0xCCFFFFFF),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          right: narrow ? Space.md : Space.xl,
                          top: (height - 48) / 2,
                          child: PlayButton(
                            size: 48,
                            icon: Icons.arrow_forward_rounded,
                            tooltip: 'Open $name',
                            onPressed: open,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The years that can be looked back at, on the Listening page: a tile for
/// each, newest first, opening its story. Absent until there is one.
class YearsSection extends ConsumerStatefulWidget {
  const YearsSection({super.key});

  @override
  ConsumerState<YearsSection> createState() => _YearsSectionState();
}

class _YearsSectionState extends ConsumerState<YearsSection> {
  @override
  void initState() {
    super.initState();
    // A year brought in from elsewhere shows as soon as it is there: the
    // page asks afresh each time it is opened.
    final container = ProviderScope.containerOf(context, listen: false);
    Future.microtask(() {
      if (mounted) container.invalidate(yearsProvider);
    });
  }

  @override
  Widget build(BuildContext context) {
    final years = ref.watch(yearsProvider).value ?? const <YearOf>[];
    if (years.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.xl, Space.lg, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Years',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.lg,
            runSpacing: Space.lg,
            children: [for (final one in years) _YearTile(year: one.year)],
          ),
        ],
      ),
    );
  }
}

class _YearTile extends ConsumerWidget {
  const _YearTile({required this.year});

  final int year;

  static const _size = 132.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final summary = ref.watch(yearProvider(year)).value;
    final detail = switch (summary) {
      final summary? => [
        hoursWords(summary.total.listened, estimated: summary.total.estimated),
        if (summary.playlist.songs > 0)
          '${counted(summary.playlist.songs)} '
              '${summary.playlist.songs == 1 ? 'song' : 'songs'}',
      ].join(' · '),
      null => null,
    };
    final name = yearName(year);
    void open() => showYearStory(context, year);
    return Semantics(
      button: true,
      label: [name, ?detail].join(', '),
      onTap: open,
      excludeSemantics: true,
      child: InkWell(
        onTap: open,
        borderRadius: BorderRadius.circular(Radii.cover),
        child: SizedBox(
          width: _size,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              YearMark(year: year, size: _size),
              const SizedBox(height: Space.sm),
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
              ),
              if (detail != null)
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
