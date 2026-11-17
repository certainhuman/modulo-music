import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favourite_button.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/widgets/format.dart';

/// Something else that can be done with a track, offered in its menu.
class TrackAction {
  const TrackAction(this.label, this.run);

  final String label;
  final VoidCallback run;
}

/// The menu at the end of a track's row: adding it to a playlist, and
/// whatever [more] the place it is shown in has to offer.
class TrackMenu extends ConsumerWidget {
  const TrackMenu({super.key, required this.track, this.more = const []});

  final ListedTrack track;
  final List<TrackAction> more;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Playlists are kept on the server, so all of this needs it.
    final online = ref.watch(onlineProvider);
    return PopupMenuButton<VoidCallback>(
      tooltip: 'More',
      enabled: online,
      padding: EdgeInsets.zero,
      onSelected: (run) => run(),
      itemBuilder: (context) => [
        PopupMenuItem(
          value: () => showAddToPlaylist(context, track: track),
          child: const Text('Add to playlist'),
        ),
        PopupMenuItem(
          value: () => showUpgradeSheet(context, track),
          child: const Text('Find better audio'),
        ),
        for (final action in more)
          PopupMenuItem(value: action.run, child: Text(action.label)),
      ],
    );
  }
}

/// A row for a track shown away from its album: in favourites or in a
/// playlist.
class ListedTrackTile extends ConsumerWidget {
  const ListedTrackTile({
    super.key,
    required this.listed,
    required this.onPlay,
    this.more = const [],
    this.handle,
  });

  final ListedTrack listed;

  /// Plays the list this row is in, from this row.
  final VoidCallback onPlay;

  /// Further things to offer in the row's menu.
  final List<TrackAction> more;

  /// A drag handle, where rows can be reordered.
  final Widget? handle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final track = listed.track;
    final isCurrent = ref.watch(
      playbackProvider.select((state) => state.current?.track.id == track.id),
    );
    final saved = ref.watch(
      downloadsProvider.select((downloads) => downloads.isSaved(track.id)),
    );
    final online = ref.watch(onlineProvider);
    final streaming = ref.watch(canStreamProvider);
    final duration = track.duration;
    final status = switch (track.isPlayable) {
      false when streaming => 'Stream',
      false => 'No audio',
      // Offline, audio that is only on the server cannot be played.
      true when !online && !saved => 'Not saved',
      true => duration == null ? '' : formatDuration(duration),
    };

    return ListTile(
      enabled: saved || (online && (track.isPlayable || streaming)),
      selected: isCurrent,
      leading: isCurrent
          ? Icon(Icons.graphic_eq, color: theme.colorScheme.primary)
          : const Icon(Icons.music_note),
      title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [track.artist, ?listed.album?.title].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (status.isNotEmpty) Text(status),
          FavouriteButton(track: listed),
          TrackMenu(track: listed, more: more),
          ?handle,
        ],
      ),
      onTap: onPlay,
    );
  }
}
