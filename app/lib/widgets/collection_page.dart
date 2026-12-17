import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_flight.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/widgets/pull_to_refresh.dart';
import 'package:modulo/widgets/settling_width.dart';

/// What stands for a collection at the top of its page.
sealed class CollectionArt {
  const CollectionArt();

  /// The picture whose color the page takes on.
  ArtSource? get tintSource;
}

/// An album's cover.
final class CoverArt extends CollectionArt {
  const CoverArt(this.source);

  final ArtSource? source;

  @override
  ArtSource? get tintSource => source;
}

/// An artist's photo, round.
final class PhotoArt extends CollectionArt {
  const PhotoArt(this.source);

  final ArtSource? source;

  @override
  ArtSource? get tintSource => source;
}

/// The covers of a playlist's first albums, four to a square.
final class MosaicArt extends CollectionArt {
  const MosaicArt(this.sources);

  /// Of the first [most] albums among [covers], one each, in order:
  /// tracks' covers, say, in playing order.
  factory MosaicArt.first(Iterable<ArtSource?> covers) {
    final sources = <ArtSource>[];
    for (final cover in covers) {
      if (cover == null || sources.contains(cover)) continue;
      sources.add(cover);
      if (sources.length == most) break;
    }
    return MosaicArt(sources);
  }

  /// How many covers it shows.
  static const most = 4;

  final List<ArtSource> sources;

  @override
  ArtSource? get tintSource => sources.firstOrNull;
}

extension PlaylistArt on Playlist {
  /// What it is pictured by, as on its own page: its first albums' covers.
  MosaicArt get art => MosaicArt([
    for (final cover in covers)
      if (cover.albumId case final id?)
        ArtSource.album(id)
      else if (cover.releaseGroupId case final id?)
        ArtSource.releaseGroup(id),
  ]);
}

/// The mosaic's four squares: its first four covers, or, of two or three,
/// the first again across the diagonal from it, and of two the second too,
/// so that the square is filled and still reads as a playlist's.
List<ArtSource> _tiles(List<ArtSource> sources) => switch (sources) {
  [final a, final b] => [a, b, b, a],
  [final a, final b, final c] => [a, b, c, a],
  _ => sources.take(MosaicArt.most).toList(),
};

/// The mark in the corner of a playlist pictured by one cover alone, which
/// would otherwise be taken for that album; or, with its [icon], of a
/// collection.
class PlaylistMark extends StatelessWidget {
  const PlaylistMark({
    super.key,
    required this.size,
    this.icon = Icons.queue_music,
  });

  /// How wide the picture it marks is.
  final double size;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final mark = (size * 0.36).clamp(16.0, 44.0);
    return Align(
      alignment: Alignment.bottomRight,
      child: Padding(
        padding: EdgeInsets.all((size * 0.05).clamp(2.0, 10.0)),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.65),
            borderRadius: BorderRadius.circular(mark * 0.25),
          ),
          child: SizedBox.square(
            dimension: mark,
            child: Icon(icon, size: mark * 0.75, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

/// A collection's: the covers of its first albums and playlists, four to a
/// square and set a little apart, so that it reads as a group of things
/// rather than one playlist's square.
final class StackedArt extends CollectionArt {
  const StackedArt(this.sources);

  /// How many covers it shows.
  static const most = 4;

  final List<ArtSource> sources;

  @override
  ArtSource? get tintSource => sources.firstOrNull;
}

/// The icon collections go by where they have no covers.
const collectionIcon = Icons.collections_bookmark_outlined;

/// Favorite songs: a heart.
final class FavoritesArt extends CollectionArt {
  const FavoritesArt();

  @override
  ArtSource? get tintSource => null;
}

/// The gradient favorites are shown in, everywhere: the accent, turning
/// to violet.
const favoritesGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: [Palette.accent, Color(0xFF8A6BFF)],
);

/// The tint behind favorites, which have no cover to take one from: a
/// deep shade of where the two meet.
const _favoritesTint = Color(0xFF24316A);

/// Draws [art] [size] across: as it is at [standIn] until it is ready at
/// [size], if it is on screen at that size already.
class CollectionArtView extends StatelessWidget {
  const CollectionArtView({
    super.key,
    required this.art,
    required this.size,
    this.standIn,
  });

  final CollectionArt art;
  final double size;
  final double? standIn;

  @override
  Widget build(BuildContext context) => switch (art) {
    CoverArt(:final source) => ArtImage(
      source: source,
      size: size,
      standIn: standIn,
    ),
    PhotoArt(:final source) => ArtImage(
      source: source,
      size: size,
      circle: true,
      icon: Icons.person,
      standIn: standIn,
    ),
    MosaicArt(:final sources) when sources.length >= 2 => ClipRRect(
      borderRadius: BorderRadius.circular(artCorner(size)),
      child: SizedBox.square(
        dimension: size,
        child: Wrap(
          children: [
            for (final source in _tiles(sources))
              ArtImage(
                source: source,
                size: size / 2,
                radius: 0,
                standIn: standIn == null ? null : standIn! / 2,
              ),
          ],
        ),
      ),
    ),
    // One album's cover, marked, or with none the playlist icon.
    MosaicArt(:final sources) => ArtImage(
      source: sources.firstOrNull,
      size: size,
      icon: sources.isEmpty ? Icons.queue_music : Icons.album,
      standIn: standIn,
      overlay: sources.isEmpty ? null : PlaylistMark(size: size),
    ),
    StackedArt(:final sources) when sources.length >= 2 => _Stacked(
      tiles: _tiles(sources),
      size: size,
      standIn: standIn,
    ),
    StackedArt(:final sources) => ArtImage(
      source: sources.firstOrNull,
      size: size,
      icon: collectionIcon,
      standIn: standIn,
      overlay: sources.isEmpty
          ? null
          : PlaylistMark(size: size, icon: collectionIcon),
    ),
    FavoritesArt() => DecoratedBox(
      decoration: BoxDecoration(
        gradient: favoritesGradient,
        borderRadius: BorderRadius.circular(artCorner(size)),
      ),
      child: SizedBox.square(
        dimension: size,
        child: Icon(Icons.favorite, color: Colors.white, size: size * 0.42),
      ),
    ),
  };
}

/// Four covers in a square, a little apart.
class _Stacked extends StatelessWidget {
  const _Stacked({required this.tiles, required this.size, this.standIn});

  final List<ArtSource> tiles;
  final double size;
  final double? standIn;

  @override
  Widget build(BuildContext context) {
    final gap = (size * 0.03).clamp(1.0, 6.0);
    final tile = (size - gap) / 2;
    Widget at(int index) => ArtImage(
      source: tiles[index],
      size: tile,
      radius: artCorner(tile),
      standIn: standIn == null ? null : standIn! / 2,
    );
    return SizedBox.square(
      dimension: size,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final row in [0, 2])
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [at(row), at(row + 1)],
            ),
        ],
      ),
    );
  }
}

/// The color behind a collection's page: its cover's, darkened, or a
/// neutral gray until that is known.
Color tintFor(CollectionArt art, ArtColors? colors) => switch (art) {
  FavoritesArt() => _favoritesTint,
  _ => colors?.tint ?? const Color(0xFF2E2E2E),
};

/// The top of an album's, artist's or playlist's page: its picture, what
/// kind of thing it is, its name as large as fits, who made it, and the
/// things done most with it, over its color fading into the page.
class CollectionHeader extends StatelessWidget {
  const CollectionHeader({
    super.key,
    required this.art,
    required this.title,
    this.eyebrow,
    this.credits,
    this.details = const [],
    this.footnote,
    this.actions = const [],
  });

  final CollectionArt art;

  /// `null` while it is loading or failed to load.
  final String? title;

  /// What it is: "Album", "Single", "Artist", "Playlist".
  final String? eyebrow;

  /// Who made it, linking to their pages.
  final List<LinkPart>? credits;

  /// After the credits: the year, how many songs and for how long.
  final List<String> details;

  /// Under it all, small: a photo's credit. Given how large the picture
  /// is shown, which says which of its sizes was loaded.
  final Widget Function(double artSize)? footnote;

  /// The row of buttons under it: play first.
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final tint = tintFor(art, ArtColorsScope.of(context));
    final title = this.title;
    final line = joinParts([
      ?credits,
      for (final detail in details) [LinkPart(detail)],
    ]);
    return _TintFade(
      tint: tint,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final wide = settledWidth(context, width) >= 600;
          final artSize = wide
              ? (width * 0.22).clamp(160.0, 232.0)
              : math.min(width * 0.56, 240.0);
          final textColumn = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (eyebrow case final eyebrow?)
                Text(
                  eyebrow,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              if (title != null)
                _FittedTitle(
                  title,
                  styles: [
                    if (wide) ...[
                      theme.textTheme.displayLarge!,
                      theme.textTheme.displayMedium!,
                    ],
                    theme.textTheme.displaySmall!,
                    theme.textTheme.headlineMedium!,
                    theme.textTheme.headlineSmall!,
                  ],
                ),
              if (line.isNotEmpty) ...[
                const SizedBox(height: Space.sm),
                LinkedText(
                  line,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 2,
                ),
              ],
              if (footnote case final footnote?) ...[
                const SizedBox(height: Space.xs),
                footnote(artSize),
              ],
            ],
          );
          return Padding(
            padding: EdgeInsets.fromLTRB(
              wide ? Space.xl : Space.lg,
              (_UnderTopBar.of(context) ? PageTopBar.height : 0) + Space.sm,
              wide ? Space.xl : Space.lg,
              Space.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      ArtLanding(
                        circle: art is PhotoArt,
                        shadow: _lifted,
                        child: CollectionArtView(art: art, size: artSize),
                      ),
                      const SizedBox(width: Space.xl),
                      Expanded(child: textColumn),
                    ],
                  )
                else ...[
                  Center(
                    child: ArtLanding(
                      circle: art is PhotoArt,
                      shadow: _lifted,
                      child: CollectionArtView(art: art, size: artSize),
                    ),
                  ),
                  const SizedBox(height: Space.lg),
                  textColumn,
                ],
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: Space.lg),
                  Wrap(
                    spacing: Space.sm,
                    runSpacing: Space.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: actions,
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

/// A line of a [CollectionHeader]'s footnote whose [words] come after the
/// page does: how often it was played, whom its photo's license asks to be
/// named. Its room is there from the first frame, one line as high as its
/// words will be, so nothing in the header moves when they come; it stays
/// empty where they never do, rather than closing up then. Words too long
/// for it end in an ellipsis, and are shown whole when pointed at.
class HeldLine extends StatelessWidget {
  const HeldLine(this.words, {super.key, required this.style});

  /// `null` until they come, and where there are none.
  final String? words;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final words = this.words;
    final line = Text(
      words ?? '',
      style: style,
      // As high empty as with its words, whatever their glyphs.
      strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return AnimatedOpacity(
      opacity: words == null ? 0 : 1,
      duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
      curve: Motion.enter,
      // The words are there to be read as soon as they are there.
      alwaysIncludeSemantics: true,
      child: words == null
          ? line
          : LayoutBuilder(
              builder: (context, constraints) {
                final painter = TextPainter(
                  text: TextSpan(
                    text: words,
                    style: DefaultTextStyle.of(context).style.merge(style),
                  ),
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                  maxLines: 1,
                )..layout(maxWidth: constraints.maxWidth);
                final cut = painter.didExceedMaxLines;
                painter.dispose();
                if (!cut) return line;
                // Its own node, so the tooltip's portal has one to hang
                // from; the line says the words already.
                return Semantics(
                  container: true,
                  child: Tooltip(
                    message: words,
                    excludeFromSemantics: true,
                    child: line,
                  ),
                );
              },
            ),
    );
  }
}

/// The shadow under a header's picture, so it stands off its color.
const _lifted = [
  BoxShadow(color: Color(0x80000000), blurRadius: 40, offset: Offset(0, 8)),
];

/// The color at the top of a page, fading into the page under it, moving
/// to a new color when the cover's is known.
class _TintFade extends StatelessWidget {
  const _TintFade({required this.tint, required this.child});

  final Color tint;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final page = ModuloColors.of(context).panel;
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: tint),
      duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
      builder: (context, tint, child) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [tint ?? page, Color.lerp(tint, page, 0.75) ?? page],
          ),
        ),
        child: child,
      ),
      child: child,
    );
  }
}

/// [text] in the largest of [styles] that fits in two lines.
class _FittedTitle extends StatelessWidget {
  const _FittedTitle(this.text, {required this.styles});

  final String text;
  final List<TextStyle> styles;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final style = styles.firstWhere((style) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: TextDirection.ltr,
            textScaler: scaler,
            maxLines: 2,
          )..layout(maxWidth: settledWidth(context, constraints.maxWidth));
          final fits = !painter.didExceedMaxLines;
          painter.dispose();
          return fits;
        }, orElse: () => styles.last);
        return Text(
          text,
          style: style,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        );
      },
    );
  }
}

/// The bar at the top of a page reached from another: the way back, and
/// the page's name once its header has scrolled away.
/// Marks what is under a [PageTopBar] floating over the top of a page, so
/// a header can leave room for it.
class _UnderTopBar extends InheritedWidget {
  const _UnderTopBar({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_UnderTopBar>() != null;

  @override
  bool updateShouldNotify(_UnderTopBar oldWidget) => false;
}

class PageTopBar extends ConsumerWidget {
  const PageTopBar({
    super.key,
    this.title,
    this.showTitle = false,
    this.color,
    this.actions = const [],
  });

  final String? title;
  final bool showTitle;

  /// The page's color, or none, over the top of the page's header; the
  /// page's own background unless given.
  final Color? color;
  final List<Widget> actions;

  static const height = 56.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final title = this.title;
    return AnimatedContainer(
      duration: Motion.reduced(context) ? Duration.zero : Motion.hover,
      color: color ?? colors.panel,
      height: height,
      // Where the app has the window's title bar, what is not pressed on
      // the bar moves the window: the name on it too.
      child: WindowDragArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Back',
                icon: const Icon(Icons.arrow_back),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0x66000000),
                  foregroundColor: theme.colorScheme.onSurface,
                ),
                onPressed: () => goBack(ref),
              ),
              const SizedBox(width: Space.md),
              Expanded(
                child: IgnorePointer(
                  child: AnimatedSwitcher(
                    duration: Motion.hover,
                    layoutBuilder: (current, previous) => Stack(
                      alignment: Alignment.centerLeft,
                      children: [...previous, ?current],
                    ),
                    // Only there once the header's own name has gone, and not
                    // read out twice even then: the header has the same words.
                    child: title != null && showTitle
                        ? ExcludeSemantics(
                            child: Text(
                              title,
                              style: theme.textTheme.titleLarge,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ),
              ...actions,
            ],
          ),
        ),
      ),
    );
  }
}

/// A page about one collection: an album, an artist, a playlist. Its
/// header scrolls away under a bar that keeps the way back and, once the
/// header is gone, the collection's name. Everything on it takes on the
/// color of [art].
class CollectionPage extends ConsumerStatefulWidget {
  const CollectionPage({
    super.key,
    required this.art,
    required this.title,
    required this.slivers,
    this.actions = const [],
    this.onRefresh,
  });

  final CollectionArt art;

  /// `null` while it is loading.
  final String? title;

  /// What pulling the page down does, if anything.
  final Future<void> Function()? onRefresh;

  /// The header first, then the rest.
  final List<Widget> slivers;

  /// At the end of the bar.
  final List<Widget> actions;

  @override
  ConsumerState<CollectionPage> createState() => _CollectionPageState();
}

class _CollectionPageState extends ConsumerState<CollectionPage> {
  final _scroll = ScrollController();
  bool _scrolled = false;

  /// How far down the name shows in the bar: about where the header's own
  /// name has gone under it.
  static const _titleFrom = 200.0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      final scrolled = _scroll.offset > _titleFrom;
      if (scrolled != _scrolled) setState(() => _scrolled = scrolled);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.art.tintSource;
    final colors = source == null
        ? null
        : ref.watch(artColorsProvider(source)).value;
    final tint = tintFor(widget.art, colors);
    final scroll = CustomScrollView(
      controller: _scroll,
      slivers: widget.slivers,
    );
    return ArtColorsScope(
      colors: colors,
      // The bar floats over the header, clear, and takes on its color as
      // the header goes under it.
      child: Stack(
        children: [
          _UnderTopBar(
            child: switch (widget.onRefresh) {
              final onRefresh? => PullToRefresh(
                onRefresh: onRefresh,
                edgeOffset: PageTopBar.height,
                child: scroll,
              ),
              null => scroll,
            },
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: ListenableBuilder(
              listenable: _scroll,
              builder: (context, _) {
                final offset = _scroll.hasClients ? _scroll.offset : 0.0;
                final shown = (offset / _titleFrom).clamp(0.0, 1.0);
                return PageTopBar(
                  title: widget.title,
                  showTitle: _scrolled,
                  color: Color.lerp(tint.withValues(alpha: 0), tint, shown),
                  actions: widget.actions,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Under an album's tracks: the day it came out, in words.
class ReleaseFooter extends StatelessWidget {
  const ReleaseFooter({super.key, required this.date});

  /// As MusicBrainz gives it; nothing is shown without one.
  final String? date;

  @override
  Widget build(BuildContext context) {
    final date = this.date;
    if (date == null || date.isEmpty) return const SizedBox(height: Space.lg);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.lg, 0),
      child: Text(
        'Released ${formatReleaseDate(date)}',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}
