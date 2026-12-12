import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/lyrics_timing.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/skeleton.dart';

/// The lyrics of what is playing: timed lines that follow the song, any of
/// which plays from there when tapped, or the words alone. Where it is
/// known when each word is sung, the words of the line being sung light up
/// one by one.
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
    // a moment, or, where adding it failed, once it is tried again.
    if (current.isUpcoming) {
      final unadded = ref.watch(
        unaddedProvider.select((keys) => keys.contains(unaddedKey(current))),
      );
      final here = ref.watch(
        playbackProvider.select((state) => state.remote == null),
      );
      if (unadded && here) {
        return EmptyState(
          icon: Icons.lyrics_outlined,
          title: "Couldn't add this song",
          message: 'Its lyrics show once the server has added it.',
          actionLabel: 'Try again',
          onAction: () => ref.read(playbackProvider.notifier).addPlaying(),
        );
      }
      return const EmptyState(
        icon: Icons.lyrics_outlined,
        title: 'Loading lyrics…',
        message: 'They show once the song is added.',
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
              : EmptyState(
                  icon: Icons.cloud_off,
                  title: 'Lyrics need the server',
                  // A web browser keeps no downloads.
                  message: ref.watch(downloadsAvailableProvider)
                      ? 'Downloaded albums keep their lyrics.'
                      : 'They show once your server is back.',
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
    // While a finger drags the seek bar, where it holds it: the line being
    // sung there, only while it is, and the lines kept where it is between
    // them.
    final seeking = ref.watch(seekingProvider);
    final position =
        seeking ?? ref.watch(playbackPositionProvider).value ?? Duration.zero;
    final at = LyricsTiming.lineAt(widget.lines, position);
    final current =
        seeking == null || LyricsTiming.previewAt(widget.lines, seeking) != null
        ? at
        : -1;
    _follow(at);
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
                                      alpha: index < current ? 0.35 : _toCome,
                                    ),
                            ),
                    child: Semantics(
                      selected: index == current,
                      child: switch (line) {
                        LyricLine(words: final words?) when index == current =>
                          _SungLine(words: words, at: seeking),
                        _ => Text(line.text.isEmpty ? '♪' : line.text),
                      },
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

/// How bright lines to come are, and words of the line being sung that are
/// still to come, against those being sung.
const _toCome = 0.55;

/// The line being sung, word by word: each word lights up as it is sung,
/// from as dim as the lines to come to as bright as the line, over a
/// moment, or at once where the system asks for less movement.
///
/// It is drawn afresh every frame only while a word is lighting up, and
/// otherwise waits for the next word.
class _SungLine extends ConsumerStatefulWidget {
  const _SungLine({required this.words, this.at});

  final List<LyricWord> words;

  /// Where a finger dragging the seek bar holds it: the words sung by then
  /// lit, still.
  final Duration? at;

  @override
  ConsumerState<_SungLine> createState() => _SungLineState();
}

class _SungLineState extends ConsumerState<_SungLine>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => setState(() {}));
  Timer? _next;

  @override
  void dispose() {
    _next?.cancel();
    _ticker.dispose();
    super.dispose();
  }

  /// Draws every frame while a word lights up, and otherwise once more when
  /// the next is sung.
  void _wake(Duration at, {required bool playing, required Duration fade}) {
    _next?.cancel();
    _next = null;
    final lighting =
        playing &&
        widget.words.any((word) => at >= word.time && at < word.time + fade);
    if (lighting != _ticker.isActive) {
      lighting ? _ticker.start() : _ticker.stop();
    }
    if (!playing || lighting) return;
    for (final word in widget.words) {
      if (word.time > at) {
        _next = Timer(word.time - at, () {
          if (mounted) setState(() {});
        });
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final clock = ref.watch(playbackClockProvider);
    final held = widget.at;
    final at = held ?? clock.positionAt(ref.watch(steadyClockProvider)());
    final fade = held != null || Motion.reduced(context)
        ? Duration.zero
        : LyricsTiming.wordFade;
    _wake(at, playing: held == null && clock.playing, fade: fade);
    // As the line itself is set once it is the one sung, rather than as it
    // is on its way there.
    final color = Theme.of(context).colorScheme.onSurface;
    final toCome = color.withValues(alpha: _toCome);
    return Text.rich(
      TextSpan(
        children: [
          for (final word in widget.words)
            TextSpan(
              text: word.text,
              style: TextStyle(
                color: Color.lerp(
                  toCome,
                  color,
                  LyricsTiming.lit(word, at, fade: fade),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
