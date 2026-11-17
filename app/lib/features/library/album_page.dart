import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/features/library/favourite_button.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/format.dart';

/// One album's track list. Tapping a track plays the album from there.
class AlbumPage extends ConsumerStatefulWidget {
  const AlbumPage({super.key, required this.albumId});

  final String albumId;

  @override
  ConsumerState<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends ConsumerState<AlbumPage> {
  @override
  void initState() {
    super.initState();
    // An album that was open before is shown at once as it was then, and
    // asked for again behind that: its tracks may have gained audio since.
    final album = albumProvider(widget.albumId);
    if (ref.read(album).hasValue) {
      Future.microtask(() {
        if (mounted) ref.invalidate(album);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final albumId = widget.albumId;
    final album = ref.watch(albumProvider(albumId));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(album: album.value),
        Expanded(
          child: album.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => ErrorState(
              message: '$error',
              onRetry: () => ref.invalidate(albumProvider(albumId)),
            ),
            data: (album) => _TrackList(album: album),
          ),
        ),
      ],
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.album});

  /// `null` while the album is loading or failed to load.
  final AlbumDetail? album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final detail = album;
    final album_ = detail?.album;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back to albums',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => ref.read(openAlbumProvider.notifier).close(),
          ),
          const SizedBox(width: 4),
          if (album_ != null)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    album_.title,
                    style: theme.textTheme.titleLarge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    [album_.artist, ?album_.year, ?album_.kind].join(' · '),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          if (detail != null) _FetchControl(album: detail),
          if (detail != null) _DownloadControl(album: detail),
          if (detail != null) _AlbumMenu(album: detail),
        ],
      ),
    );
  }
}

/// What else can be done with the album.
class _AlbumMenu extends ConsumerWidget {
  const _AlbumMenu({required this.album});

  final AlbumDetail album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<VoidCallback>(
      tooltip: 'Album options',
      // All of it needs the server.
      enabled: ref.watch(onlineProvider),
      onSelected: (run) => run(),
      itemBuilder: (context) => [
        PopupMenuItem(
          value: () => upgradeAlbum(context, ref, album),
          child: const Text('Find better audio for the album'),
        ),
      ],
    );
  }
}

/// Has the server fetch audio for the album's tracks that have none, and
/// shows how that is going. Takes no space when there is nothing to fetch
/// or nowhere to fetch it from.
class _FetchControl extends ConsumerWidget {
  const _FetchControl({required this.album});

  final AlbumDetail album;

  Future<void> _request(BuildContext context, WidgetRef ref) async {
    final albumId = album.album.id;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(serverApiProvider).requestAlbumFetch(albumId);
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
      return;
    }
    // Start following it.
    if (context.mounted) ref.invalidate(albumFetchProvider(albumId));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final missing = album.tracks
        .where((entry) => !entry.track.isPlayable)
        .length;
    // Fetching is the server's doing, so there is nothing to offer offline.
    if (missing == 0 || !ref.watch(onlineProvider)) {
      return const SizedBox.shrink();
    }
    final albumId = album.album.id;

    // Each time a track stops waiting, it may have audio now: look again.
    ref.listen(albumFetchProvider(albumId), (previous, next) {
      final before = previous?.value?.waiting;
      final after = next.value?.waiting;
      if (before != null && after != null && after < before) {
        ref.invalidate(albumProvider(albumId));
      }
    });

    final fetch = ref.watch(albumFetchProvider(albumId)).value;
    if (fetch == null || !fetch.isAvailable) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final waiting = fetch.waiting;
    if (waiting > 0) {
      // Kept short: on a phone it shares a line with the album's title. The
      // tracks below say which is waiting and which is being fetched.
      return Tooltip(
        message: waiting == 1
            ? 'The server is getting audio for 1 track'
            : 'The server is getting audio for $waiting tracks',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('$waiting to go', style: theme.textTheme.bodySmall),
              const SizedBox(width: 12),
              const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Tooltip(
        message: missing == 1
            ? 'Have the server fetch audio for the track without any'
            : 'Have the server fetch audio for the $missing tracks without any',
        child: FilledButton.tonalIcon(
          onPressed: () => _request(context, ref),
          icon: const Icon(Icons.cloud_download_outlined),
          label: const Text('Get audio'),
        ),
      ),
    );
  }
}

/// Saves the album's audio to this device, shows how that is going, and
/// removes it again.
class _DownloadControl extends ConsumerWidget {
  const _DownloadControl({required this.album});

  final AlbumDetail album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // An album the server has no audio for has nothing to download.
    if (!album.tracks.any((entry) => entry.track.isPlayable)) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final downloads = ref.watch(downloadsProvider);
    final online = ref.watch(onlineProvider);
    final controller = ref.read(downloadsProvider.notifier);
    final status = downloads.album(album.album.id);

    if (status.inProgress) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            status.paused
                ? 'Saved ${status.saved} of ${status.wanted}, '
                      'the rest when the server is back'
                : 'Saving ${status.saved + 1} of ${status.wanted}',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(width: 12),
          if (status.paused)
            const Icon(Icons.cloud_off, size: 20)
          else
            SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                value: downloads.progress,
                strokeWidth: 2,
              ),
            ),
          IconButton(
            tooltip: 'Stop and remove download',
            icon: const Icon(Icons.close),
            onPressed: () => controller.removeAlbum(album.album.id),
          ),
        ],
      );
    }
    if (status.isComplete) {
      return IconButton(
        tooltip: 'Remove download',
        icon: Icon(Icons.download_done, color: theme.colorScheme.primary),
        onPressed: () => controller.removeAlbum(album.album.id),
      );
    }
    // Downloading needs the server. A download that stopped part-way is
    // offered again rather than started over.
    return IconButton(
      tooltip: status.isWanted ? 'Finish download' : 'Download album',
      icon: Icon(
        status.isWanted ? Icons.sync_problem : Icons.download_outlined,
      ),
      onPressed: online ? () => controller.keepAlbum(album) : null,
    );
  }
}

class _TrackList extends StatelessWidget {
  const _TrackList({required this.album});

  final AlbumDetail album;

  @override
  Widget build(BuildContext context) {
    final discs = {for (final entry in album.tracks) entry.disc};
    final rows = <Widget>[];
    int? disc;
    for (final entry in album.tracks) {
      if (discs.length > 1 && entry.disc != disc) {
        rows.add(_DiscHeading(disc: entry.disc));
      }
      disc = entry.disc;
      rows.add(_TrackTile(album: album, entry: entry));
    }
    return ListView(children: rows);
  }
}

class _DiscHeading extends StatelessWidget {
  const _DiscHeading({required this.disc});

  final int disc;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        'Disc $disc',
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _TrackTile extends ConsumerWidget {
  const _TrackTile({required this.album, required this.entry});

  final AlbumDetail album;
  final AlbumTrack entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final track = entry.track;
    final isCurrent = ref.watch(
      playbackProvider.select((state) => state.current?.track.id == track.id),
    );
    final saved = ref.watch(
      downloadsProvider.select((downloads) => downloads.isSaved(track.id)),
    );
    final online = ref.watch(onlineProvider);
    // Whether the server is fetching audio for this track, or tried to.
    final fetch = track.isPlayable || !online
        ? null
        : ref.watch(
            albumFetchProvider(album.album.id)
                .select((fetch) => fetch.value?.tracks[track.id]),
          );
    final streaming = ref.watch(canStreamProvider);
    // Whether the server is looking for better audio for it.
    final upgrading =
        online &&
        (ref.watch(
              albumUpgradeProvider(
                album.album.id,
              ).select((upgrade) => upgrade.value?.tracks[track.id]?.isWaiting),
            ) ??
            false);
    final duration = track.duration;
    final best = track.renditions.firstOrNull;
    final description = switch (best) {
      _ when upgrading => 'Upgrading',
      null => switch (fetch?.state) {
        FetchState.queued => 'Waiting',
        FetchState.running => 'Getting audio',
        FetchState.failed => 'No audio',
        // Played by streaming it from a source, which also keeps it.
        null => streaming ? 'Stream' : 'No audio',
      },
      // Offline, audio that is only on the server cannot be played.
      _ when !online && !saved => 'Not saved',
      final rendition => rendition.codec.toUpperCase(),
    };
    final failure = fetch?.state == FetchState.failed ? fetch?.error : null;
    // The track as favourites and playlists hold one: with its album.
    final listed = ListedTrack(
      track: track,
      album: AlbumRef(id: album.album.id, title: album.album.title),
    );

    return ListTile(
      enabled: saved || (online && (track.isPlayable || streaming)),
      selected: isCurrent,
      leading: SizedBox(
        width: 32,
        child: Center(
          child: isCurrent
              ? Icon(Icons.graphic_eq, color: theme.colorScheme.primary)
              : Text('${entry.position}'),
        ),
      ),
      title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: switch (failure) {
        // Why the server could not get audio for it.
        final reason? => Text(
          reason,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.colorScheme.error),
        ),
        // The artist is only worth a line when it differs from the album's.
        _ when track.artist != album.album.artist => Text(
          track.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        _ => null,
      },
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (saved)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Icon(
                Icons.download_done,
                size: 16,
                semanticLabel: 'Saved on this device',
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          Text(
            [
              description,
              if (duration != null) formatDuration(duration),
            ].join('  '),
          ),
          FavouriteButton(track: listed),
          TrackMenu(track: listed),
        ],
      ),
      onTap: () => ref
          .read(playbackProvider.notifier)
          .playAlbum(album, startTrackId: track.id),
    );
  }
}
