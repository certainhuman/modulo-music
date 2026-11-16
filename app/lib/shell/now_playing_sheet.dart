import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favourite_button.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';

/// Opens the full player over the mobile shell.
///
/// It is a bottom sheet, with the seek bar and transport at its foot, so
/// every control is within reach of the thumb of the hand holding the phone.
Future<void> showNowPlayingSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => const NowPlayingSheet(),
    );

class NowPlayingSheet extends ConsumerWidget {
  const NowPlayingSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final current = ref.watch(
      playbackProvider.select((state) => state.current),
    );
    if (current == null) return const SizedBox.shrink();
    final muted = theme.colorScheme.onSurfaceVariant;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              current.track.title,
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              '${current.track.artist} · ${current.albumTitle}',
              style: theme.textTheme.bodyMedium?.copyWith(color: muted),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 24),
            const SeekBar(),
            const SizedBox(height: 8),
            const TransportControls(large: true),
            const SizedBox(height: 8),
            // At the foot of the sheet, where the thumb is.
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FavouriteButton(track: current.listed, iconSize: 28),
                const SizedBox(width: 32),
                IconButton(
                  tooltip: 'Add to playlist',
                  iconSize: 28,
                  icon: const Icon(Icons.playlist_add),
                  // Playlists are kept on the server.
                  onPressed: ref.watch(onlineProvider)
                      ? () {
                          // This sheet makes way for the list of playlists,
                          // and for the message that says where the track
                          // went, which it would otherwise cover.
                          final navigator = Navigator.of(context);
                          final behind = navigator.context;
                          navigator.pop();
                          showAddToPlaylist(behind, track: current.listed);
                        }
                      : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
