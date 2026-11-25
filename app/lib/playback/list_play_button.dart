import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/widgets/play_button.dart';

/// The round button at the top of an album's, an artist's or a playlist's
/// page. It plays the list; while the player is on one of the list's songs
/// it pauses it, and paused there, it plays on from where it was rather
/// than from the start.
class ListPlayButton extends ConsumerWidget {
  const ListPlayButton({
    super.key,
    required this.name,
    required this.isOurs,
    required this.onPlay,
  });

  /// What it plays, as its tooltip says: "Play OK Computer", "Pause OK
  /// Computer".
  final String name;

  /// Whether a queue entry is one of the list's songs, played from it.
  final bool Function(QueueItem item) isOurs;

  /// Plays the list from the start; `null` while it cannot be played.
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (ours, playing) = ref.watch(
      playbackProvider.select(
        (state) => (
          switch (state.current) {
            final item? => isOurs(item),
            null => false,
          },
          state.playing,
        ),
      ),
    );
    final player = ref.read(playbackProvider.notifier);
    if (ours && playing) {
      return PlayButton(
        tooltip: 'Pause $name',
        icon: Icons.pause_rounded,
        onPressed: player.pause,
      );
    }
    return PlayButton(
      tooltip: 'Play $name',
      onPressed: ours ? player.resume : onPlay,
    );
  }
}
