import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/theme/modulo_theme.dart';

/// Previous, play or pause, and next.
///
/// Listening to a party whose host holds the music, previous and next look
/// it, and say so when pressed (see [heldByHostProvider]).
///
/// [large] is for the full-screen player, where the buttons are thumb-sized.
/// [showPrevious] is off where there is no room for it.
class TransportControls extends ConsumerWidget {
  const TransportControls({
    super.key,
    this.large = false,
    this.showPrevious = true,
    this.gap,
  });

  final bool large;
  final bool showPrevious;

  /// Between each button and the next; left out, as far apart as they
  /// usually are.
  final double? gap;

  /// How large the large ones are: previous and next, and play.
  static const _largeSkip = 40.0 + 16;
  static const _largePlay = 72.0;

  /// The gap between the large ones for them to take no more than [width]:
  /// the usual one where there is the room, less where there is not, and
  /// none at the least.
  static double gapWithin(double width) =>
      ((width - 2 * _largeSkip - _largePlay) / 2).clamp(0.0, 16.0);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playback = ref.watch(playbackProvider);
    final controller = ref.read(playbackProvider.notifier);
    final hasTrack = playback.current != null;
    final colors = ModuloColors.of(context);
    final held = ref.watch(heldByHostProvider) ? colors.textMuted : null;
    final size = large ? _largeSkip - 16 : 26.0;
    final play = large ? _largePlay : 36.0;
    final gap = this.gap ?? (large ? 16.0 : 4.0);

    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (showPrevious)
          IconButton(
            tooltip: 'Previous',
            iconSize: size,
            color: held,
            icon: const Icon(Icons.skip_previous_rounded),
            onPressed: hasTrack ? controller.previous : null,
          ),
        SizedBox(width: gap),
        // Light on dark, the one thing that stands out in the bar.
        IconButton.filled(
          tooltip: playback.playing ? 'Pause' : 'Play',
          iconSize: play * 0.6,
          style: IconButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.onSurface,
            foregroundColor: colors.panel,
            disabledBackgroundColor: colors.selected,
            fixedSize: Size.square(play),
            minimumSize: Size.square(play),
            // The icon is wider than the default padding leaves room for in
            // the bar's small circle, where squeezed it sat low and right.
            padding: EdgeInsets.zero,
          ),
          icon: Icon(
            playback.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          ),
          onPressed: hasTrack ? controller.togglePlaying : null,
        ),
        SizedBox(width: gap),
        IconButton(
          tooltip: 'Next',
          iconSize: size,
          color: held,
          icon: const Icon(Icons.skip_next_rounded),
          onPressed: playback.hasNext ? controller.next : null,
        ),
      ],
    );
  }
}

/// Shuffles what is up next, or puts it back in order.
class ShuffleButton extends ConsumerWidget {
  const ShuffleButton({super.key, this.size = 22});

  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shuffled = ref.watch(
      playbackProvider.select((state) => state.shuffled),
    );
    final hasTrack = ref.watch(
      playbackProvider.select((state) => state.current != null),
    );
    final colors = ModuloColors.of(context);
    final held = ref.watch(heldByHostProvider);
    return IconButton(
      tooltip: shuffled ? 'Put up next back in order' : 'Shuffle up next',
      isSelected: shuffled,
      iconSize: size,
      color: held ? colors.textMuted : colors.textSecondary,
      selectedIcon: Icon(
        Icons.shuffle,
        color: held ? colors.textMuted : colors.accent,
      ),
      icon: const Icon(Icons.shuffle),
      onPressed: hasTrack
          ? ref.read(playbackProvider.notifier).toggleShuffle
          : null,
    );
  }
}

/// Goes from not repeating, to repeating everything, to this track.
class RepeatButton extends ConsumerWidget {
  const RepeatButton({super.key, this.size = 22});

  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repeat = ref.watch(playbackProvider.select((state) => state.repeat));
    final hasTrack = ref.watch(
      playbackProvider.select((state) => state.current != null),
    );
    final colors = ModuloColors.of(context);
    final held = ref.watch(heldByHostProvider);
    return IconButton(
      tooltip: switch (repeat) {
        Repeat.off => 'Repeat: off',
        Repeat.all => 'Repeat: everything',
        Repeat.one => 'Repeat: this track',
      },
      isSelected: repeat != Repeat.off,
      iconSize: size,
      color: held ? colors.textMuted : colors.textSecondary,
      selectedIcon: Icon(
        repeat == Repeat.one ? Icons.repeat_one : Icons.repeat,
        color: held ? colors.textMuted : colors.accent,
      ),
      icon: const Icon(Icons.repeat),
      onPressed: hasTrack
          ? ref.read(playbackProvider.notifier).cycleRepeat
          : null,
    );
  }
}
