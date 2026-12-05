import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/skeleton.dart';

/// The lyrics of what is playing: timed lines that follow the song, any of
/// which plays from there when tapped, or the words alone.
class LyricsView extends ConsumerWidget {
  const LyricsView({
    super.key,
    this.large = false,
    this.lead = 16,
    this.tail = 0,
  });

  /// Larger, as beside the full player in a wide window.
  final bool large;

  /// How far under the top of their room the first line is, and how much
  /// more than usual is under the last: where they fade at the top and the
  /// foot rather than being cut off, the lines at each end clear of it.
  final double lead;
  final double tail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(
      playbackProvider.select((state) => state.current),
    );
    if (current == null) return const SizedBox.shrink();
    // Not added yet, so there is nothing to look them up by; it will be in
    // a moment.
    if (current.isUpcoming) {
      return const EmptyState(
        icon: Icons.lyrics_outlined,
        title: 'Loading lyrics…',
        message: 'They show once the song starts.',
      );
    }
    final trackId = current.track.id;
    final online = ref.watch(onlineProvider);
    return ref
        .watch(lyricsProvider(trackId))
        .when(
          loading: () =>
              SkeletonFill(child: SkeletonLines(lineHeight: large ? 30 : 22)),
          error: (error, _) => online
              ? ErrorState(
                  message: '$error',
                  onRetry: () => ref.invalidate(lyricsProvider(trackId)),
                )
              : const EmptyState(
                  icon: Icons.cloud_off,
                  title: 'Lyrics need the server',
                  message: 'Downloaded albums keep their lyrics.',
                ),
          data: (lyrics) => switch (lyrics) {
            null => const EmptyState(
              icon: Icons.lyrics_outlined,
              title: 'No lyrics for this song',
              message: "None found on LRCLIB or in the server's music folder.",
            ),
            Lyrics(lines: final lines?) when lines.isNotEmpty => _TimedLyrics(
              key: ValueKey(trackId),
              lines: lines,
              source: lyrics.source,
              large: large,
              lead: lead,
              tail: tail,
            ),
            Lyrics(plain: final plain?) => _Words(
              plain: plain,
              source: lyrics.source,
              lead: lead,
              tail: tail,
            ),
            _ => const EmptyState(
              icon: Icons.music_note,
              title: 'Instrumental',
              message: 'This song has no words.',
            ),
          },
        );
  }
}

/// Where the lyrics shown came from.
class _Credit extends StatelessWidget {
  const _Credit(this.source);

  final LyricsSource source;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
      child: Text(
        switch (source) {
          LyricsSource.lrclib => 'Lyrics from LRCLIB',
          LyricsSource.file => 'Lyrics from a file next to the song',
          LyricsSource.tags => 'Lyrics from the song\'s file',
        },
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _Words extends StatelessWidget {
  const _Words({
    required this.plain,
    required this.source,
    required this.lead,
    required this.tail,
  });

  final String plain;
  final LyricsSource source;
  final double lead;
  final double tail;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(24, lead, 24, tail),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(
            plain,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(height: 1.6),
          ),
          _Credit(source),
        ],
      ),
    );
  }
}

class _TimedLyrics extends ConsumerStatefulWidget {
  const _TimedLyrics({
    super.key,
    required this.lines,
    required this.source,
    required this.large,
    required this.lead,
    required this.tail,
  });

  final List<LyricLine> lines;
  final LyricsSource source;
  final bool large;
  final double lead;
  final double tail;

  @override
  ConsumerState<_TimedLyrics> createState() => _TimedLyricsState();
}

class _TimedLyricsState extends ConsumerState<_TimedLyrics> {
  late final _keys = [for (final _ in widget.lines) GlobalKey()];

  /// The line followed last.
  int _followed = -1;

  /// When the person last scrolled. The lines are not moved under them for
  /// a while after.
  DateTime? _scrolledAt;

  /// How large the lines were last set, and whether that has just changed:
  /// the line being sung is then brought back to its place at once.
  TextScaler? _scaler;
  bool _atOnce = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Set larger or smaller, as when the window a wide window's player is
    // in is made taller or shorter: every line is somewhere else.
    final scaler = MediaQuery.textScalerOf(context);
    if (_scaler != null && scaler != _scaler) {
      _followed = -1;
      _atOnce = true;
    }
    _scaler = scaler;
  }

  static const _leaveAlone = Duration(seconds: 4);

  /// Lines are shown a moment before they are sung, to read along.
  static const _ahead = Duration(milliseconds: 250);

  /// The line being sung at [position], or -1 before the first.
  int _lineAt(Duration position) {
    final at = position + _ahead;
    var index = -1;
    for (final (i, line) in widget.lines.indexed) {
      if (line.time > at) break;
      index = i;
    }
    return index;
  }

  void _follow(int index) {
    if (index == _followed || index < 0) return;
    _followed = index;
    final atOnce = _atOnce;
    _atOnce = false;
    final scrolledAt = _scrolledAt;
    if (!atOnce &&
        scrolledAt != null &&
        DateTime.now().difference(scrolledAt) < _leaveAlone) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final line = _keys[index].currentContext;
      if (line == null || !mounted) return;
      Scrollable.ensureVisible(
        line,
        alignment: 0.35,
        duration: atOnce ? Duration.zero : const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final position = ref.watch(playbackPositionProvider).value ?? Duration.zero;
    final current = _lineAt(position);
    _follow(current);
    final controller = ref.read(playbackProvider.notifier);
    return NotificationListener<UserScrollNotification>(
      onNotification: (_) {
        _scrolledAt = DateTime.now();
        return false;
      },
      child: SingleChildScrollView(
        padding: EdgeInsets.only(top: widget.lead, bottom: widget.tail),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, line) in widget.lines.indexed)
              InkWell(
                key: _keys[index],
                // A line is pressed to play from it, which a hand says of
                // words as nothing else would.
                mouseCursor: SystemMouseCursors.click,
                onTap: () {
                  // Following again from where the person chose.
                  _scrolledAt = null;
                  controller.seek(line.time);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 8,
                  ),
                  // Big and bold, as they are read along: the line being
                  // sung bright, those sung dim, those to come between.
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 200),
                    style:
                        ((widget.large
                                    ? theme.textTheme.headlineMedium
                                    : theme.textTheme.headlineSmall) ??
                                const TextStyle())
                            .copyWith(
                              height: 1.3,
                              fontWeight: index == current
                                  ? FontWeight.w800
                                  : FontWeight.w700,
                              color: index == current
                                  ? theme.colorScheme.onSurface
                                  : theme.colorScheme.onSurface.withValues(
                                      alpha: index < current ? 0.35 : 0.55,
                                    ),
                            ),
                    child: Semantics(
                      selected: index == current,
                      child: Text(line.text.isEmpty ? '♪' : line.text),
                    ),
                  ),
                ),
              ),
            _Credit(widget.source),
          ],
        ),
      ),
    );
  }
}
