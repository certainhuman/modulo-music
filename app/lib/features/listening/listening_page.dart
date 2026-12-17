import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/features/imports/imports.dart';
import 'package:modulo/features/imports/imports_page.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/features/listening/heard_words.dart';
import 'package:modulo/features/listening/listening.dart';
import 'package:modulo/features/year/year.dart';
import 'package:modulo/features/year/year_arrival.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/theme/typography.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/settling_width.dart';
import 'package:modulo/widgets/shelf.dart';

/// Opens the page of what the signed-in person has listened to lately,
/// over the section on screen.
void openListening(WidgetRef ref) => openPlace(ref, const ListeningPlace());

/// Which of the most played the page lists: one list, chosen by a chip.
enum _Top {
  songs('Songs'),
  artists('Artists'),
  albums('Albums');

  const _Top(this.label);

  final String label;
}

/// What the signed-in person has listened to over the last four weeks or
/// six months: a bar for each day, or each week, in the color of what was
/// played most in it, one of them opened to what it held; the songs,
/// artists and albums played most; and what played last.
///
/// Never the year, nor everything ever: those are the year's summary's to
/// tell.
class ListeningPage extends ConsumerStatefulWidget {
  const ListeningPage({super.key});

  /// The width from which the most played stand beside the days.
  static const sideBySideFrom = 760.0;

  @override
  ConsumerState<ListeningPage> createState() => _ListeningPageState();
}

class _ListeningPageState extends ConsumerState<ListeningPage> {
  /// The bar opened, by where it is among them: `null` for the last, which
  /// is today, or this week.
  int? _chosen;
  _Top _top = _Top.songs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final online = ref.watch(onlineProvider);
    final can = ref.watch(listeningAvailableProvider);
    // Whether the server has yet to say what it can do, as when the app
    // starts on this page: until it has, nothing is said of it.
    final asking = online && !ref.watch(capabilitiesProvider).hasValue;
    final window = ref.watch(listeningWindowProvider);
    // Another window's bars are other days.
    ref.listen(listeningWindowProvider, (_, _) {
      if (_chosen != null) setState(() => _chosen = null);
    });
    final listening = can ? ref.watch(listeningProvider(window)) : null;

    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, 0),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.textSecondary,
        ),
      ),
    );

    final switcher = SegmentedButton<ListeningWindow>(
      showSelectedIcon: false,
      style: const ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      segments: [
        for (final window in ListeningWindow.values)
          ButtonSegment(value: window, label: Text(window.label)),
      ],
      selected: {window},
      onSelectionChanged: (chosen) =>
          ref.read(listeningWindowProvider.notifier).choose(chosen.single),
    );
    Widget title({required bool wide}) => Semantics(
      header: true,
      child: Text(
        'Listening stats',
        style: wide
            ? theme.textTheme.headlineMedium
            : theme.textTheme.headlineSmall,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageTopBar(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: Space.xxl),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 992),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final wide =
                          settledWidth(context, constraints.maxWidth) >=
                          ListeningPage.sideBySideFrom;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: Space.lg,
                            ),
                            child: wide
                                ? Row(
                                    children: [
                                      Expanded(child: title(wide: true)),
                                      if (can) switcher,
                                    ],
                                  )
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      title(wide: false),
                                      if (can) ...[
                                        const SizedBox(height: Space.sm),
                                        switcher,
                                      ],
                                    ],
                                  ),
                          ),
                          if (!online)
                            note(
                              'What you listened to is the server\'s to say. '
                              "It shows once it's reachable.",
                            )
                          else if (asking)
                            _loading
                          else if (!can)
                            note(
                              "This server doesn't say what was listened to.",
                            )
                          else
                            ...switch (listening!) {
                              AsyncData(:final value) => _shown(
                                context,
                                value,
                                window,
                                wide: wide,
                                note: note,
                              ),
                              AsyncError(:final error) => [note('$error')],
                              _ => const [_loading],
                            },
                          if (ref.watch(yearsAvailableProvider))
                            const YearsSection(),
                          if (ref.watch(canImportProvider)) ...[
                            const SizedBox(height: Space.lg),
                            const _BringIn(),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// What a window that was listened in shows.
  List<Widget> _shown(
    BuildContext context,
    Listening listening,
    ListeningWindow window, {
    required bool wide,
    required Widget Function(String text) note,
  }) {
    final theme = Theme.of(context);
    if (listening.isEmpty) {
      return [note('Nothing played in the last ${window.label}.')];
    }
    final bars = listening.bars;
    final chosen = bars.isEmpty
        ? null
        : (_chosen ?? bars.length - 1).clamp(0, bars.length - 1);
    final days = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Bars(
          bars: bars,
          chosen: chosen,
          height: wide ? 150 : 120,
          onChosen: (index) => setState(() => _chosen = index),
        ),
        if (chosen != null) ...[
          const SizedBox(height: Space.lg),
          _SpanCard(bar: bars[chosen]),
        ],
      ],
    );
    final most = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilterChips<_Top>(
          values: _Top.values,
          selected: _top,
          label: (top) => top.label,
          onSelected: (top) => setState(() => _top = top),
          padding: EdgeInsets.zero,
        ),
        const SizedBox(height: Space.sm),
        _MostPlayed(listening: listening, top: _top, rows: wide ? 8 : 5),
      ],
    );
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(Space.lg, 6, Space.lg, 0),
        child: Text(
          [
            listenedWords(listening.listened, estimated: listening.estimated),
            someWords(listening.songs, 'song'),
            someWords(listening.artists, 'artist'),
          ].join(' · '),
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(Space.lg, 22, Space.lg, 0),
        child: wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 11, child: days),
                  const SizedBox(width: 48),
                  Expanded(flex: 8, child: most),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  days,
                  const SizedBox(height: Space.lg),
                  most,
                ],
              ),
      ),
      const _Recent(),
    ];
  }
}

/// What stands for the page while it is asked for.
const _loading = Padding(
  padding: EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.lg, 0),
  child: Align(
    alignment: Alignment.centerLeft,
    child: SmallSpinner(label: 'Loading'),
  ),
);

/// The color a bar has with nothing to take one from.
const _plainBar = Color(0xFF4A4F55);

/// A bar's color, from its album's cover: the color the album's own page
/// has its buttons in, deeper, so that a row of bars reads as so many
/// colors rather than as so many tints of white.
Color _barColor(ArtColors colors) {
  final accent = Hct.fromInt(colors.accent.toARGB32());
  return Color(Hct.from(accent.hue, accent.chroma, 62).toInt());
}

/// A bar for each day, or week, as tall as it was listened in, in the
/// color of the album played most in it. Under each day its letter, and
/// under each Monday, or the first week of each month, its date.
class _Bars extends StatelessWidget {
  const _Bars({
    required this.bars,
    required this.chosen,
    required this.height,
    required this.onChosen,
  });

  final List<ListeningBar> bars;
  final int? chosen;
  final double height;
  final ValueChanged<int> onChosen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    var most = Duration.zero;
    for (final bar in bars) {
      if (bar.listened > most) most = bar.listened;
    }
    final days = bars.every((bar) => bar.days == 1);
    final small = theme.textTheme.labelSmall?.copyWith(
      fontSize: 10,
      color: colors.textMuted,
      fontWeight: FontWeight.w600,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final gap = constraints.maxWidth / bars.length > 16 ? 5.0 : 3.0;
        final each =
            (constraints.maxWidth - gap * (bars.length - 1)) / bars.length;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: height + (days ? 18 : 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (index, bar) in bars.indexed) ...[
                    if (index > 0) SizedBox(width: gap),
                    Expanded(
                      child: _Bar(
                        bar: bar,
                        share: most == Duration.zero
                            ? 0
                            : bar.listened.inSeconds / most.inSeconds,
                        chosen: index == chosen,
                        letter: days ? dayLetter(bar.from) : null,
                        style: small,
                        onTap: () => onChosen(index),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            // Where each week begins, or each month.
            SizedBox(
              height: 16,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final (index, bar) in bars.indexed)
                    if (_dated(bar, index))
                      Positioned(
                        left: index * (each + gap),
                        top: 3,
                        child: ExcludeSemantics(
                          child: Text(
                            days ? shortDate(bar.from) : shortMonth(bar.from),
                            style: small,
                            softWrap: false,
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// Whether [bar] has its date under it: a Monday among days, and among
  /// weeks the first of each month, and the very first where it has room.
  bool _dated(ListeningBar bar, int index) {
    if (bar.days == 1) return bar.from.weekday == DateTime.monday;
    if (index == 0) {
      return bars.length < 2 || bars[1].from.month == bar.from.month;
    }
    return bars[index - 1].from.month != bar.from.month;
  }
}

/// One day's bar, or one week's: pressed, it is the one opened.
class _Bar extends ConsumerWidget {
  const _Bar({
    required this.bar,
    required this.share,
    required this.chosen,
    required this.letter,
    required this.style,
    required this.onTap,
  });

  final ListeningBar bar;

  /// How tall it is, of the tallest.
  final double share;
  final bool chosen;
  final String? letter;
  final TextStyle? style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ModuloColors.of(context);
    final art = switch (bar.album) {
      HeardAlbum(:final albumId?) => ArtSource.album(albumId),
      HeardAlbum(:final releaseGroup?) => ArtSource.releaseGroup(releaseGroup),
      _ => null,
    };
    final color = bar.plays == 0
        ? colors.selected
        : switch (art == null
              ? null
              : ref.watch(artColorsProvider(art)).value) {
            final cover? => _barColor(cover),
            null => _plainBar,
          };
    final when = bar.days == 1
        ? fullDate(bar.from)
        : weekDates(bar.from, bar.days);
    // The words that name it are outside what is said of it as a button:
    // shown, they are put on screen elsewhere, and a tree that leaves out
    // what is under the button has no place for them.
    return Tooltip(
      message: '$when · ${spanWords(bar.listened)}',
      waitDuration: const Duration(milliseconds: 400),
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        selected: chosen,
        label: '$when, ${spanWords(bar.listened)}',
        onTap: onTap,
        excludeSemantics: true,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) => Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      height: bar.plays == 0
                          ? 2
                          : (constraints.maxHeight * share).clamp(
                              4.0,
                              constraints.maxHeight,
                            ),
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(3),
                        border: chosen
                            ? Border.all(
                                color: Palette.text,
                                width: 2,
                                strokeAlign: BorderSide.strokeAlignOutside,
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
              if (letter case final letter?) ...[
                const SizedBox(height: 5),
                SizedBox(
                  height: 13,
                  child: Text(
                    letter,
                    textAlign: TextAlign.center,
                    style: chosen
                        ? style?.copyWith(color: Palette.text)
                        : style,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The bar opened: when it was, how long was listened and to how many
/// songs, and the albums played most in it.
class _SpanCard extends ConsumerWidget {
  const _SpanCard({required this.bar});

  final ListeningBar bar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final span = ref
        .watch(listeningSpanProvider((from: wireDay(bar.from), days: bar.days)))
        .value;
    // The bar says as much of itself while what it holds is on its way.
    final listened = span?.listened ?? bar.listened;
    final plays = span?.plays ?? bar.plays;
    final albums = span?.albums ?? const <HeardAlbum>[];
    return Material(
      color: colors.raised,
      borderRadius: BorderRadius.circular(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.lg),
              child: Wrap(
                spacing: 10,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      bar.days == 1
                          ? fullDate(bar.from)
                          : weekDates(bar.from, bar.days),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  Text(
                    plays == 0
                        ? 'Nothing played'
                        : '${spanWords(listened, estimated: span?.estimated ?? false)}'
                              ' · ${someWords(plays, 'song')}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            for (final album in albums)
              _AlbumRow(album: album, padding: Space.lg),
          ],
        ),
      ),
    );
  }
}

/// What one of the most played is shown as: its place among them, its
/// picture, what it is called, and how often it was played.
class _Ranked extends StatelessWidget {
  const _Ranked({
    this.rank,
    required this.art,
    required this.title,
    this.detail,
    required this.plays,
    this.onTap,
    this.current = false,
    this.padding = 0,
    this.size = 36,
  });

  final int? rank;
  final Widget art;
  final String title;
  final String? detail;
  final int plays;

  /// `null` for something the catalog has not got, which is only named.
  final VoidCallback? onTap;

  /// Whether it is what plays.
  final bool current;
  final double padding;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final detail = this.detail;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: padding, vertical: 5),
        child: Row(
          children: [
            if (rank case final rank?) ...[
              SizedBox(
                width: 18,
                child: ExcludeSemantics(
                  child: Text(
                    '$rank',
                    textAlign: TextAlign.end,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.textMuted,
                      fontFeatures: tabularFigures,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: Space.md),
            ],
            art,
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                      color: current ? colors.accent : null,
                    ),
                  ),
                  if (detail != null && detail.isNotEmpty)
                    Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 12,
                        height: 1.3,
                        color: colors.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: Space.md),
            Text(
              counted(plays),
              semanticsLabel: playsWords(plays),
              style: theme.textTheme.labelMedium?.copyWith(
                fontFeatures: tabularFigures,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// An album among the most played, or in a day: opened when pressed, where
/// there is anywhere to open.
class _AlbumRow extends ConsumerWidget {
  const _AlbumRow({required this.album, this.rank, this.padding = 0});

  final HeardAlbum album;
  final int? rank;
  final double padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final place = switch (album) {
      HeardAlbum(:final albumId?) => AlbumPlace(catalogId: albumId),
      HeardAlbum(:final releaseGroup?) => AlbumPlace(
        musicbrainzId: releaseGroup,
      ),
      _ => null,
    };
    return _Ranked(
      rank: rank,
      padding: padding,
      size: 40,
      art: ArtImage(
        source: switch (album) {
          HeardAlbum(:final albumId?) => ArtSource.album(albumId),
          HeardAlbum(:final releaseGroup?) => ArtSource.releaseGroup(
            releaseGroup,
          ),
          _ => null,
        },
        size: 40,
      ),
      title: album.title,
      detail: album.artist,
      plays: album.plays,
      onTap: place == null ? null : () => openPlace(ref, place),
    );
  }
}

/// The songs, the artists or the albums played most in the window, most
/// first.
class _MostPlayed extends ConsumerWidget {
  const _MostPlayed({
    required this.listening,
    required this.top,
    required this.rows,
  });

  final Listening listening;
  final _Top top;

  /// How many are shown, at most.
  final int rows;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    switch (top) {
      case _Top.songs:
        final songs = listening.songsTop.take(rows).toList();
        // Those the catalog has play as a list of their own, from the one
        // pressed.
        final playable = [for (final song in songs) ?song.track];
        final playing = ref.watch(
          playbackProvider.select((state) => state.current?.track.id),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, song) in songs.indexed)
              switch (song.track) {
                final listed? => ContextMenuArea(
                  entries: (context) => TrackMenu.entries(context, ref, listed),
                  subject: MenuSubject(
                    title: listed.track.title,
                    detail: Text(listed.track.artist),
                    art: ArtImage(
                      source: listed.art,
                      size: 44,
                      icon: Icons.music_note,
                    ),
                  ),
                  child: _Ranked(
                    rank: index + 1,
                    art: ArtImage(
                      source: listed.art,
                      size: 36,
                      icon: Icons.music_note,
                    ),
                    title: song.title,
                    detail: song.artist,
                    plays: song.plays,
                    current: playing == listed.track.id,
                    onTap: () => ref.read(playbackProvider.notifier).playList([
                      for (final other in playable) QueueItem.listed(other),
                    ], startAt: playable.indexOf(listed)),
                  ),
                ),
                null => _Ranked(
                  rank: index + 1,
                  art: const ArtImage(
                    source: null,
                    size: 36,
                    icon: Icons.music_note,
                  ),
                  title: song.title,
                  detail: song.artist,
                  plays: song.plays,
                ),
              },
          ],
        );
      case _Top.artists:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, artist)
                in listening.artistsTop.take(rows).indexed)
              _Ranked(
                rank: index + 1,
                art: ArtImage(
                  source: switch (artist.musicbrainzId) {
                    final id? => ArtSource.artist(id),
                    null => null,
                  },
                  size: 36,
                  icon: Icons.person,
                  circle: true,
                ),
                title: artist.name,
                plays: artist.plays,
                onTap: artist.artistId == null && artist.musicbrainzId == null
                    ? null
                    : () => openPlace(
                        ref,
                        ArtistPlace(
                          name: artist.name,
                          catalogId: artist.artistId,
                          musicbrainzId: artist.musicbrainzId,
                        ),
                      ),
              ),
          ],
        );
      case _Top.albums:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, album) in listening.albumsTop.take(rows).indexed)
              _AlbumRow(album: album, rank: index + 1),
          ],
        );
    }
  }
}

/// What played last, newest first: one under another, or two abreast and
/// read across where there is room.
class _Recent extends ConsumerWidget {
  const _Recent();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final recent = ref.watch(recentPlaysProvider).value ?? const [];
    if (recent.isEmpty) return const SizedBox.shrink();
    final rows = [
      for (final (index, play) in recent.indexed)
        _RecentRow(
          play: play,
          onPlay: () => ref.read(playbackProvider.notifier).playList([
            for (final other in recent) QueueItem.listed(other.listed),
          ], startAt: index),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.xl, Space.lg, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text('Recently played', style: theme.textTheme.titleMedium),
          ),
          const SizedBox(height: Space.xs),
          LayoutBuilder(
            builder: (context, constraints) {
              final abreast =
                  settledWidth(context, constraints.maxWidth) >=
                  ListeningPage.sideBySideFrom - 2 * Space.lg;
              if (!abreast) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: rows,
                );
              }
              return Column(
                children: [
                  for (var at = 0; at < rows.length; at += 2)
                    Row(
                      children: [
                        Expanded(child: rows[at]),
                        const SizedBox(width: 48),
                        Expanded(
                          child: at + 1 < rows.length
                              ? rows[at + 1]
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// One song lately played, with how long ago: it plays them all from
/// itself when pressed, and has its track's menu.
class _RecentRow extends ConsumerWidget {
  const _RecentRow({required this.play, required this.onPlay});

  final RecentPlay play;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final listed = play.listed;
    final now = ref.watch(clockProvider)();
    final playing = ref.watch(
      playbackProvider.select(
        (state) => state.current?.track.id == listed.track.id,
      ),
    );
    return ContextMenuArea(
      entries: (context) => TrackMenu.entries(context, ref, listed),
      subject: MenuSubject(
        title: listed.track.title,
        detail: Text(listed.track.artist),
        art: ArtImage(source: listed.art, size: 44, icon: Icons.music_note),
      ),
      child: InkWell(
        onTap: onPlay,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            children: [
              ArtImage(source: listed.art, size: 36, icon: Icons.music_note),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      listed.track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                        height: 1.3,
                        color: playing ? colors.accent : null,
                      ),
                    ),
                    Text(
                      listed.track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 12,
                        height: 1.3,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Space.md),
              Text(
                agoWords(play.playedAt, now),
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12,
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

/// The way to Import, which brings in what was listened to elsewhere: here
/// as well as in Settings, beside the history it adds to.
class _BringIn extends ConsumerWidget {
  const _BringIn();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return InkWell(
      onTap: () => openImports(ref),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.lg,
          vertical: Space.md,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Import listening history',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
            Icon(Icons.chevron_right, size: 20, color: colors.textSecondary),
          ],
        ),
      ),
    );
  }
}
