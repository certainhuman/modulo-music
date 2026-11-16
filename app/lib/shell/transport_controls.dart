import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';

/// Previous, play or pause, and next.
///
/// [large] is for the full-screen player, where the buttons are thumb-sized.
/// [showPrevious] is off in the mobile mini player, which has no room for it.
class TransportControls extends ConsumerWidget {
  const TransportControls({
    super.key,
    this.large = false,
    this.showPrevious = true,
  });

  final bool large;
  final bool showPrevious;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playback = ref.watch(playbackProvider);
    final controller = ref.read(playbackProvider.notifier);
    final hasTrack = playback.current != null;
    final size = large ? 40.0 : 24.0;

    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (showPrevious)
          IconButton(
            tooltip: 'Previous',
            iconSize: size,
            icon: const Icon(Icons.skip_previous),
            onPressed: hasTrack ? controller.previous : null,
          ),
        if (large) const SizedBox(width: 16),
        IconButton.filledTonal(
          tooltip: playback.playing ? 'Pause' : 'Play',
          iconSize: large ? 56 : size,
          icon: Icon(playback.playing ? Icons.pause : Icons.play_arrow),
          onPressed: hasTrack ? controller.togglePlaying : null,
        ),
        if (large) const SizedBox(width: 16),
        IconButton(
          tooltip: 'Next',
          iconSize: size,
          icon: const Icon(Icons.skip_next),
          onPressed: playback.hasNext ? controller.next : null,
        ),
      ],
    );
  }
}
