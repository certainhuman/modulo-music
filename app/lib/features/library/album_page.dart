import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/artist/more_by.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/features/library/favourite_button.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/features/upgrades/upgrade_mark.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';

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
    // Each time an upgrade of one of its tracks ends, that track may have
    // better audio: look again. Upgrades are the server's doing, so there
    // is nothing to follow offline.
    if (ref.watch(onlineProvider)) {
      ref.listen(albumUpgradeProvider(albumId), (previous, next) {
        final before = previous?.value?.waiting;
        final after = next.value?.waiting;
        if (before != null && after != null && after < before) {
          ref.invalidate(albumProvider(albumId));
        }
      });
    }
    return CollectionPage(
      art: CoverArt(ArtSource.album(albumId)),
      title: album.value?.album.title,
      slivers: [
        SliverToBoxAdapter(
          child: _Header(albumId: albumId, album: album.value),
        ),
        ...album.when(
          loading: () => const [
            SliverToBoxAdapter(
              child: SkeletonRows(leading: SkeletonLeading.number),
            ),
          ],
          error: (error, _) => [
            SliverFillRemaining(
              hasScrollBody: false,
              child: ErrorState(
                message: '$error',
                onRetry: () => ref.invalidate(albumProvider(albumId)),
              ),
            ),
          ],
          data: (album) => [
            const SliverToBoxAdapter(child: TrackListHeader()),
            SliverList.list(
              children: rowsByDisc(
                album.tracks,
                (entry) => entry.disc,
                (_, entry) => _TrackTile(album: album, entry: entry),
              ),
            ),
            SliverToBoxAdapter(
              child: ReleaseFooter(
                date: album.album.firstReleaseDate ?? album.album.year,
              ),
            ),
            // In a lazy list, so the artist's page is asked for only once
            // the shelf is near.
            if (moreByCredit(album.album.artists) case final credit?)
              SliverList.list(
                children: [
                  MoreByArtist(
                    credit: credit,
                    except: album.album.musicbrainzId,
                  ),
                ],
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 32)),
          ],
        ),
      ],
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.albumId, required this.album});

  final String albumId;

  /// `null` while the album is loading or failed to load.
  final AlbumDetail? album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = album;
    final album_ = detail?.album;
    final length = detail?.tracks.fold<Duration>(
      Duration.zero,
      (total, entry) => total + (entry.track.duration ?? Duration.zero),
    );
    final download = album_ == null
        ? null
        : ref.watch(
            downloadsProvider.select((downloads) => downloads.album(album_.id)),
          );
    final streaming = ref.watch(canStreamProvider);
    return CollectionHeader(
      // There from the start, for the cover that opened the page to
      // land on.
      art: CoverArt(ArtSource.album(albumId)),
      title: album_?.title,
      eyebrow: album_ == null ? null : album_.kind ?? 'Album',
      credits: album_ == null
          ? null
          : creditParts(album_.artists, printed: album_.artist),
      details: [
        ?album_?.year,
        if (detail != null) songsAndLength(detail.tracks.length, length),
        if (detail != null)
          ...albumAudioWords(
            tracks: detail.tracks.length,
            tracksWithAudio: detail.tracks
                .where((entry) => entry.track.isPlayable)
                .length,
            streaming: streaming,
            downloaded: download?.isComplete ?? false,
            partlyDownloaded: download?.isWanted ?? false,
          ),
      ],
      actions: [
        if (detail != null) ...[
          // One of its songs, however it came to play.
          ListPlayButton(
            name: detail.album.title,
            isOurs: (item) => item.albumId == albumId,
            onPlay: () => playAlbum(context, ref, detail.album),
          ),
          IconButton(
            tooltip: 'Shuffle',
            iconSize: 28,
            onPressed: () =>
                playAlbum(context, ref, detail.album, shuffle: true),
            icon: const Icon(Icons.shuffle),
          ),
          _AddToLibrary(album: detail.album),
          _DownloadControl(album: detail),
          _FetchControl(album: detail),
          _AlbumMenu(album: detail),
        ],
      ],
    );
  }
}

/// Puts an album the catalog has into the signed-in person's library, for
/// one that is not in it.
class _AddToLibrary extends ConsumerStatefulWidget {
  const _AddToLibrary({required this.album});

  final Album album;

  @override
  ConsumerState<_AddToLibrary> createState() => _AddToLibraryState();
}

class _AddToLibraryState extends ConsumerState<_AddToLibrary> {
  bool _busy = false;

  Future<void> _add() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await ref.read(libraryEditorProvider).save(widget.album.id);
      messenger.showSnackBar(
        SnackBar(
          content: Text('Added "${widget.album.title}" to your library.'),
        ),
      );
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final inLibrary = ref.watch(inLibraryProvider).contains(widget.album.id);
    // Only where it is known not to be there, which needs the server.
    if (inLibrary ||
        !ref.watch(onlineProvider) ||
        !ref.watch(albumsProvider).hasValue) {
      return const SizedBox.shrink();
    }
    return FilledButton.tonal(
      onPressed: _busy ? null : _add,
      child: const Text('Add to library'),
    );
  }
}

/// What else can be done with the album.
class _AlbumMenu extends ConsumerWidget {
  const _AlbumMenu({required this.album});

  final AlbumDetail album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inLibrary = ref.watch(inLibraryProvider).contains(album.album.id);
    final online = ref.watch(onlineProvider);
    return PopupMenuButton<VoidCallback>(
      tooltip: 'Album options',
      icon: const Icon(Icons.more_horiz),
      iconSize: 28,
      onSelected: (run) => run(),
      itemBuilder: (context) => [
        PopupMenuItem(
          value: () => queueAlbum(context, ref, album.album, next: true),
          child: const Text('Play next'),
        ),
        PopupMenuItem(
          value: () => queueAlbum(context, ref, album.album, next: false),
          child: const Text('Add to queue'),
        ),
        radioMenuItem(
          context,
          ref,
          AlbumSeed(album.album.id),
          title: album.album.title,
        ),
        PopupMenuItem(
          // Looking is the server's doing, as is changing the library.
          enabled: online,
          value: () => upgradeAlbum(context, album),
          child: const Text('Find better audio for the album'),
        ),
        refreshMenuItem(context, ref, album.album),
        if (inLibrary)
          PopupMenuItem(
            enabled: online,
            value: () => removeFromLibrary(context, ref, album.album),
            child: const Text('Remove from library'),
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
              const SmallSpinner(),
            ],
          ),
        ),
      );
    }
    // Where the server can stream, what it has no audio for plays all the
    // same: asking keeps a copy on the server. Where it cannot, asking is
    // the only way to hear it.
    final streaming = ref.watch(canStreamProvider);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Tooltip(
        message: switch ((streaming, missing)) {
          (true, 1) => 'Have your server keep a copy of the track that streams',
          (true, _) =>
            'Have your server keep copies of the $missing tracks that stream',
          (false, 1) => 'Have your server get audio for the track without any',
          (false, _) =>
            'Have your server get audio for the $missing tracks without any',
        },
        child: FilledButton.tonalIcon(
          onPressed: () => _request(context, ref),
          icon: const Icon(Icons.cloud_download_outlined),
          label: Text(streaming ? 'Keep on server' : 'Get audio'),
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
    // An album the server has no audio for has nothing to download, and
    // a web browser has nowhere to keep it.
    if (!ref.watch(downloadsAvailableProvider) ||
        !album.tracks.any((entry) => entry.track.isPlayable)) {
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
          // Wraps rather than runs off a phone's screen.
          Flexible(
            child: Text(
              status.waitingForRoom
                  ? 'Saved ${status.saved} of ${status.wanted}, '
                        'the download limit is reached'
                  : status.waitingForWiFi
                  ? 'Saved ${status.saved} of ${status.wanted}, '
                        'the rest on Wi-Fi'
                  : status.paused
                  ? 'Saved ${status.saved} of ${status.wanted}, '
                        'the rest when the server is back'
                  : 'Saving ${status.saved + 1} of ${status.wanted}',
              style: theme.textTheme.bodySmall,
            ),
          ),
          const SizedBox(width: 12),
          if (status.waitingForRoom)
            const Icon(Icons.sd_storage_outlined, size: 20)
          else if (status.waitingForWiFi)
            const Icon(Icons.wifi_off, size: 20)
          else if (status.paused)
            const Icon(Icons.cloud_off, size: 20)
          else
            SmallSpinner(value: downloads.progress),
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
        iconSize: 28,
        icon: Icon(
          Availability.downloaded.icon,
          color:
              ArtColorsScope.of(context)?.accent ?? theme.colorScheme.primary,
        ),
        onPressed: () => controller.removeAlbum(album.album.id),
      );
    }
    // Downloading needs the server. A download that stopped part-way is
    // offered again rather than started over.
    return IconButton(
      tooltip: status.isWanted ? 'Finish download' : 'Download album',
      iconSize: 28,
      icon: Icon(
        status.isWanted ? Icons.sync_problem : Icons.arrow_circle_down,
      ),
      onPressed: online ? () => controller.keepAlbum(album) : null,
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
    final (isCurrent, playing) = ref.watch(
      playbackProvider.select(
        (state) => (state.current?.track.id == track.id, state.playing),
      ),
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
    // How looking for better audio for it stands: anyone's request, as the
    // album's tracks are everyone's, or else this person's own lately. The
    // album leaves out upgrades that are done, so what one got is said from
    // this person's own, as the server has the track now.
    final mine = online ? ref.watch(myUpgradeProvider(track.id)) : null;
    final upgrade = !online
        ? null
        : ref.watch(
                albumUpgradeProvider(album.album.id)
                    .select((upgrade) => upgrade.value?.tracks[track.id]),
              ) ??
              mine?.status;
    // Whether the album is on its way to this device.
    final downloading = ref.watch(
      downloadsProvider.select(
        (downloads) => downloads.album(album.album.id).inProgress,
      ),
    );
    final duration = track.duration;
    final best = track.renditions.firstOrNull;
    final availability = switch (best) {
      _ when saved => Availability.downloaded,
      // Offline, audio that is only on the server cannot be played.
      _ when !online => Availability.notDownloaded,
      null => switch (fetch?.state) {
        FetchState.queued || FetchState.running => Availability.gettingAudio,
        // Played by streaming it from a source, which also keeps it.
        FetchState.failed ||
        null => streaming ? Availability.streams : Availability.none,
      },
      _ when downloading => Availability.downloading,
      _ => Availability.onServer,
    };
    // What is under way, or why it cannot be played.
    final description = switch (best) {
      null => switch (fetch?.state) {
        FetchState.queued => 'Waiting',
        FetchState.running => 'Getting audio',
        FetchState.failed || null => streaming ? null : 'No audio',
      },
      _ => null,
    };
    final failure = fetch?.state == FetchState.failed ? fetch?.error : null;
    // Where an upgrade has got to, or that it got better audio lately, in
    // place of where its audio is.
    final upgradeMark = upgrade == null || best == null
        ? null
        : rowUpgradeMark(
            upgrade,
            now: ref.read(clockProvider)(),
            audio: mine?.audio ?? best.description,
          );
    // The track as favourites and playlists hold one: with its album.
    final listed = ListedTrack(
      track: track,
      album: AlbumRef(id: album.album.id, title: album.album.title),
    );

    return TrackRow(
      enabled: saved || (online && (track.isPlayable || streaming)),
      current: isCurrent,
      playing: isCurrent && playing,
      leading: TrackNumber(entry.position),
      title: track.title,
      subtitle: switch (failure) {
        // Why the server could not get audio for it.
        final reason? => Text(
          reason,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.colorScheme.error),
        ),
        // The artist is only worth a line when it differs from the album's.
        _ when track.artist != album.album.artist => LinkedText(
          creditParts(track.artists, printed: track.artist),
        ),
        _ => null,
      },
      status: description,
      format: best?.codec.toUpperCase(),
      availability: availability,
      mark: upgradeMark,
      progress: upgradeMark == null ? null : rowUpgradeProgress(upgrade!),
      duration: duration == null ? null : formatDuration(duration),
      favourite: FavouriteButton(track: listed),
      menu: TrackMenu(track: listed, onAlbum: true),
      contextMenu: (context) =>
          TrackMenu.entries(context, ref, listed, onAlbum: true),
      onTap: () => ref
          .read(playbackProvider.notifier)
          .playAlbum(album, startTrackId: track.id),
    );
  }
}
