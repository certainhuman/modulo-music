import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favourite_button.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/linked_text.dart';

/// Opens the full player over the mobile shell.
///
/// It is a bottom sheet, with the seek bar and transport at its foot, so
/// every control is within reach of the thumb of the hand holding the phone.
Future<void> showNowPlayingSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      // As tall as the cover needs, which a sheet is not by default.
      isScrollControlled: true,
      useSafeArea: true,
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
            LayoutBuilder(
              builder: (context, constraints) => ArtImage(
                source: current.art,
                // Leaves room below for every control.
                size: [
                  constraints.maxWidth,
                  280.0,
                  MediaQuery.sizeOf(context).height * 0.35,
                ].reduce((a, b) => a < b ? a : b),
                icon: Icons.music_note,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              current.track.title,
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            // The sheet goes out of the way of the page a name opens.
            LinkedText(
              playingParts(current),
              style: theme.textTheme.bodyMedium?.copyWith(color: muted),
              textAlign: TextAlign.center,
              onOpen: () => Navigator.of(context).pop(),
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
