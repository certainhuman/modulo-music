import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favourite_button.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';

/// Something else that can be done with a track, offered in its menu.
class TrackAction {
  const TrackAction(this.label, this.run);

  final String label;
  final VoidCallback run;
}

/// The menu at the end of a track's row: going to its album and artists,
/// adding it to a playlist, and whatever [more] the place it is shown in
/// has to offer.
class TrackMenu extends ConsumerWidget {
  const TrackMenu({
    super.key,
    required this.track,
    this.more = const [],
    this.onAlbum = false,
  });

  final ListedTrack track;

  /// Changes kept on the server, so offered only while it can be reached.
  final List<TrackAction> more;

  /// Whether it is shown on its album's page, so going there is no use.
  final bool onAlbum;

  /// What the menu offers, for the button and for a right click or long
  /// press on the row.
  static List<PopupMenuEntry<VoidCallback>> entries(
    BuildContext context,
    WidgetRef ref,
    ListedTrack track, {
    List<TrackAction> more = const [],
    bool onAlbum = false,
  }) {
    // Playlists are kept on the server, as is all but going elsewhere.
    final online = ref.read(onlineProvider);
    final album = track.album;
    final artists = [
      for (final credit in track.track.artists) ?ArtistPlace.of(credit),
    ];
    return [
      if (album != null && !onAlbum)
        PopupMenuItem(
          value: () => openPlace(ref, AlbumPlace(catalogId: album.id)),
          child: const Text('Go to album'),
        ),
      for (final artist in artists)
        PopupMenuItem(
          value: () => openPlace(ref, artist),
          // Which, when there are several.
          child: Text(
            artists.length == 1 ? 'Go to artist' : 'Go to ${artist.name}',
          ),
        ),
      for (final next in [true, false])
        PopupMenuItem(
          value: () {
            final messenger = ScaffoldMessenger.of(context);
            ref
                .read(playbackProvider.notifier)
                .enqueueAndSay(
                  [QueueItem.listed(track)],
                  next: next,
                  what: track.track.title,
                  say: (message) => messenger
                    ..hideCurrentSnackBar()
                    ..showSnackBar(SnackBar(content: Text(message))),
                );
          },
          child: Text(next ? 'Play next' : 'Add to queue'),
        ),
      radioMenuItem(
        context,
        ref,
        TrackSeed(track.track.id),
        title: track.track.title,
        first: QueueItem.listed(track),
      ),
      PopupMenuItem(
        enabled: online,
        value: () => showAddToPlaylist(context, track: track),
        child: const Text('Add to playlist'),
      ),
      PopupMenuItem(
        enabled: online,
        value: () => showUpgradeSheet(context, track),
        child: const Text('Find better audio'),
      ),
      for (final action in more)
        PopupMenuItem(
          enabled: online,
          value: action.run,
          child: Text(action.label),
        ),
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Rebuilt when the server comes and goes, for what needs it.
    ref.watch(onlineProvider);
    return PopupMenuButton<VoidCallback>(
      tooltip: 'More',
      padding: EdgeInsets.zero,
      icon: const Icon(Icons.more_horiz),
      style: IconButton.styleFrom(visualDensity: VisualDensity.compact),
      onSelected: (run) => run(),
      itemBuilder: (context) =>
          entries(context, ref, track, more: more, onAlbum: onAlbum),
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
    final track = listed.track;
    final (isCurrent, playing) = ref.watch(
      playbackProvider.select(
        (state) => (state.current?.track.id == track.id, state.playing),
      ),
    );
    final saved = ref.watch(
      downloadsProvider.select((downloads) => downloads.isSaved(track.id)),
    );
    final online = ref.watch(onlineProvider);
    final streaming = ref.watch(canStreamProvider);
    final duration = track.duration;
    final availability = switch (track.isPlayable) {
      _ when saved => Availability.downloaded,
      // Offline, audio that is only on the server cannot be played.
      _ when !online => Availability.notDownloaded,
      true => Availability.onServer,
      false when streaming => Availability.streams,
      false => Availability.none,
    };
    // Why a row that cannot be played is greyed out.
    final status = availability == Availability.none ? 'No audio' : null;

    return TrackRow(
      enabled: saved || (online && (track.isPlayable || streaming)),
      current: isCurrent,
      playing: isCurrent && playing,
      leading: TrackCover(switch (listed.album) {
        final album? => ArtSource.album(album.id),
        null => null,
      }),
      title: track.title,
      subtitle: LinkedText(
        joinParts([
          creditParts(track.artists, printed: track.artist),
          if (listed.album case final album?)
            [LinkPart(album.title, AlbumPlace(catalogId: album.id))],
        ]),
      ),
      // On a wide screen, the album has a column of its own.
      wideSubtitle: LinkedText(
        creditParts(track.artists, printed: track.artist),
      ),
      album: switch (listed.album) {
        final album? => LinkedText([
          LinkPart(album.title, AlbumPlace(catalogId: album.id)),
        ], maxLines: 1),
        null => null,
      },
      status: status,
      availability: availability,
      duration: duration == null ? null : formatDuration(duration),
      favourite: FavouriteButton(track: listed),
      menu: TrackMenu(track: listed, more: more),
      contextMenu: (context) =>
          TrackMenu.entries(context, ref, listed, more: more),
      handle: handle,
      onTap: onPlay,
    );
  }
}
