import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/song_pick.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/artist/more_by.dart';
import 'package:modulo/features/collections/add_to_collection.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/features/listening/heard_words.dart';
import 'package:modulo/features/upgrades/upgrade_mark.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/features/library/refusals_note.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/not_saved.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/features/share/share_links.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/features/library/add_to_playlist.dart';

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
    final detail = album.value;
    final tracks = detail?.tracks ?? const <AlbumTrack>[];
    // Several of its songs can be picked, to be carried together.
    return SongPicking(
      count: tracks.length,
      keyAt: (index) => tracks[index].track.id,
      playableAt: (index) => Playable.song(_listed(detail!, tracks[index])),
      trackIdAt: (index) => tracks[index].track.id,
      child: _page(albumId, album),
    );
  }

  Widget _page(String albumId, AsyncValue<AlbumDetail> album) {
    final playable = ref.watch(playableNowProvider);
    // Whether "Plays" heads the column of how often each was played: once
    // any has been. The column itself is there from the start wherever the
    // server says, so the rows keep their shape when the counts come.
    final played = ref.watch(
      albumHeardProvider(albumId)
          .select((heard) => (heard.value?.plays ?? 0) > 0),
    );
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
              child: LoadFailure(
                error: error,
                onRetry: () => ref.invalidate(albumProvider(albumId)),
              ),
            ),
          ],
          data: (album) => [
            // Built from the saved list of the library's albums, which was
            // saved without that of their songs.
            if (album.tracks.isEmpty && !playable.server)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: NotSavedState(),
              ),
            SliverToBoxAdapter(
              child: RefusalsNote(
                which: (edit) =>
                    edit is LibraryChange && edit.albumId == albumId,
              ),
            ),
            // Why some are grayed out, said once.
            if (!playable.server &&
                album.tracks.any((entry) => !playable.onDevice(entry.track.id)))
              SliverToBoxAdapter(
                child: OfflineNote(
                  notHereWords(
                    downloads: ref.watch(downloadsAvailableProvider),
                  ),
                ),
              ),
            if (album.tracks.isNotEmpty)
              SliverToBoxAdapter(
                child: TrackListHeader(
                  plays: ref.watch(listeningAvailableProvider),
                  playsNamed: played,
                ),
              ),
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
    final online = ref.watch(onlineProvider);
    // Without the server, there is something to play only if a song of it
    // is on this device.
    final canPlay =
        detail == null ||
        ref.watch(
          playableNowProvider.select(
            (playable) => playable.anyOf([
              for (final entry in detail.tracks) entry.track.id,
            ]),
          ),
        );
    final removing = ref.watch(
      downloadsProvider.select(
        (downloads) => downloads.removing.contains(Downloads.albumKey(albumId)),
      ),
    );
    final heard = ref.watch(albumHeardProvider(albumId)).value;
    return CollectionHeader(
      // There from the start, for the cover that opened the page to
      // land on.
      art: CoverArt(ArtSource.album(albumId)),
      // How often it was played, once it has been: its room kept from the
      // start wherever the server says, so nothing moves when it comes.
      footnote: ref.watch(listeningAvailableProvider)
          ? (_) => HeaderHeardLine(
              heard == null || heard.plays == 0
                  ? null
                  : heardLately(heard, ref.read(clockProvider)()),
            )
          : null,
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
        if (detail != null && download != null)
          ...listActions(
            // One of its songs, however it came to play.
            play: ListPlayButton(
              name: detail.album.title,
              isOurs: (item) => isPlayedFrom(
                item,
                AlbumPlace(
                  catalogId: albumId,
                  musicbrainzId: detail.album.musicbrainzId,
                ),
              ),
              onPlay: canPlay
                  ? () => playAlbum(context, ref, detail.album)
                  : null,
            ),
            onShuffle: canPlay
                ? () => playAlbum(context, ref, detail.album, shuffle: true)
                : null,
            save: _Saved(album: detail.album),
            // Removed offline, it can be undone for a moment, here.
            download: removing
                ? _UndoRemoval(albumId: albumId)
                : DownloadButton(
                    status: download,
                    noun: 'album',
                    onDownload: online
                        ? () => downloadAlbum(actingOf(context), detail)
                        : null,
                    onRemove: () => ref
                        .read(downloadsProvider.notifier)
                        .removeUndoably(Downloads.albumKey(albumId)),
                  ),
            menu: _AlbumMenu(album: detail),
            status: _FetchStatus(album: detail),
          ),
      ],
    );
  }
}

/// In place of the download button, for a moment after the download was
/// removed offline: takes the removal back. Until then the audio stays.
class _UndoRemoval extends ConsumerWidget {
  const _UndoRemoval({required this.albumId});

  final String albumId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Tooltip(
    message: 'Keep the download',
    child: TextButton.icon(
      icon: const Icon(Icons.undo),
      label: const Text('Undo'),
      onPressed: () => ref
          .read(downloadsProvider.notifier)
          .undoRemoval(Downloads.albumKey(albumId)),
    ),
  );
}

/// Whether the album is in the signed-in person's library, which changing
/// needs the server.
class _Saved extends ConsumerStatefulWidget {
  const _Saved({required this.album});

  final Album album;

  @override
  ConsumerState<_Saved> createState() => _SavedState();
}

class _SavedState extends ConsumerState<_Saved> {
  bool _busy = false;

  Future<void> _add() async {
    setState(() => _busy = true);
    try {
      await keepInLibrary(actingOf(context), widget.album);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Only where it is known whether it is there.
    if (!ref.watch(albumsProvider).hasValue) return const SizedBox.shrink();
    final inLibrary = ref.watch(inLibraryProvider).contains(widget.album.id);
    // Without the server, the change is sent once it is back, and marked
    // until then.
    final waits = ref.watch(libraryChangeWaitsProvider(widget.album.id));
    final button = SaveButton(
      saved: inLibrary,
      busy: _busy,
      tooltip: inLibrary ? 'Remove from your library' : 'Add to your library',
      onPressed: inLibrary
          ? () => removeFromLibrary(context, ref, widget.album)
          : _add,
    );
    if (!waits) return button;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [button, const PendingMark()],
    );
  }
}

/// What else can be done with the album.
class _AlbumMenu extends ConsumerWidget {
  const _AlbumMenu({required this.album});

  final AlbumDetail album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    return ListMenuButton(
      tooltip: 'Album options',
      items: (context) => [
        ...queueEntries(
          context,
          ref,
          what: album.album.title,
          items: () => albumItems(album),
        ),
        radioMenuItem(
          context,
          ref,
          AlbumSeed(album.album.id),
          title: album.album.title,
        ),
        const MenuDivider(),
        addToPlaylistEntry(context, ref, (
          what: album.album.title,
          trackIds: () => [for (final entry in album.tracks) entry.track.id],
        )),
        addToCollectionEntry(context, ref, (
          what: album.album.title,
          albumId: album.album.id,
          playlistId: null,
        )),
        shareLinkMenuItem(context, ref, ShareKind.album, album.album.id),
        const MenuDivider(),
        // Getting audio and looking for better are the server's doing.
        // Offered where the server has somewhere to get audio from, as
        // [_FetchStatus] finds out while there are tracks without any.
        if (album.tracks.any((entry) => !entry.track.isPlayable) &&
            (ref.read(albumFetchProvider(album.album.id)).value?.isAvailable ??
                false))
          keepOnServerEntry(
            ref,
            enabled: online,
            keep: () => keepAlbumOnServer(actingOf(context), album.album),
          ),
        MenuAction(
          'Find better audio',
          () async {
            final acting = actingOf(context);
            if (await keepInLibrary(acting, album.album)) {
              await upgradeAlbum(acting, album);
            }
          },
          icon: Icons.auto_awesome_outlined,
          enabled: online,
        ),
        refreshMenuItem(context, ref, album.album),
        if (ref.read(inLibraryProvider).contains(album.album.id)) ...[
          const MenuDivider(),
          // Without the server, sent once it is back.
          MenuAction(
            'Remove from library',
            () => removeFromLibrary(context, ref, album.album),
            icon: Icons.remove_circle_outline,
          ),
        ],
      ],
    );
  }
}

/// How many of the album's tracks the server is still getting audio for,
/// while it is. Looks again at the album each time one is done.
class _FetchStatus extends ConsumerWidget {
  const _FetchStatus({required this.album});

  final AlbumDetail album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Fetching is the server's doing, so there is nothing to follow
    // offline, nor once every track has audio.
    if (!ref.watch(onlineProvider) ||
        album.tracks.every((entry) => entry.track.isPlayable)) {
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
    return FetchProgress(fetch: ref.watch(albumFetchProvider(albumId)).value);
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
      playableNowProvider.select((playable) => playable.onDevice(track.id)),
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
    // Whether the album is on its way to this device, or this song.
    final downloading = ref.watch(
      downloadsProvider.select(
        (downloads) =>
            downloads.album(album.album.id).inProgress ||
            downloads.isQueued(track.id),
      ),
    );
    final duration = track.duration;
    final facts = ref.watch(listeningAvailableProvider);
    // How often it was played, in a column of its own wherever the server
    // says: there, empty, while that is on its way, and for one never played.
    final count = facts
        ? ref.watch(
            albumHeardProvider(album.album.id)
                .select((heard) => heard.value?.tracks[track.id]),
          )
        : null;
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
    final failure = best == null ? _whyNoAudio(fetch, upgrade) : null;
    // Where an upgrade has got to, or that it got better audio lately, in
    // place of where its audio is: for a track without any, too, as an
    // upgrade gets it some.
    final upgradeMark = upgrade == null
        ? null
        : rowUpgradeMark(
            upgrade,
            now: ref.read(clockProvider)(),
            audio: mine?.audio ?? best?.description,
          );
    final listed = _listed(album, entry);

    return TrackRow(
      drag: Playable.song(listed),
      pick: track.id,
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
      favorite: FavoriteButton(track: listed),
      // Nothing for a song never played.
      plays: facts ? (count == null ? '' : counted(count)) : null,
      // On a phone its menu is headed with its cover and how often it was
      // played, where the server says.
      menuArt: facts ? ArtSource.album(album.album.id) : null,
      menuDetail: facts ? SongHeardLine(trackId: track.id) : null,
      menu: TrackMenu(track: listed, onAlbum: true),
      contextMenu: (context) =>
          TrackMenu.entries(context, ref, listed, onAlbum: true),
      onTap: () => ref
          .read(playbackProvider.notifier)
          .playAlbum(album, startTrackId: track.id),
    );
  }
}

/// [entry] as favorites and playlists hold a track: with its album.
ListedTrack _listed(AlbumDetail album, AlbumTrack entry) => ListedTrack(
  track: entry.track,
  album: AlbumRef(id: album.album.id, title: album.album.title),
);

/// Why the server has no audio for a track, from the latest of its tries:
/// a fetch, or an upgrade, which gets audio too. Nothing while either is
/// under way, as that may yet get some. An upgrade someone stopped is no
/// failure, so a fetch that failed before it still says why.
String? _whyNoAudio(TrackFetch? fetch, UpgradeStatus? upgrade) {
  if ((upgrade?.isBusy ?? false) || (fetch?.isWaiting ?? false)) return null;
  final fetched = fetch?.state == FetchState.failed ? fetch : null;
  final upgraded = upgrade?.state == UpgradeState.failed ? upgrade : null;
  return switch ((fetched, upgraded)) {
    (null, null) => null,
    (final fetched?, null) => fetched.error,
    (null, final upgraded?) => upgraded.error,
    // Older servers do not say when a fetch failed. An upgrade is asked
    // for by someone, after a fetch as a rule, so it is taken as later.
    (final fetched?, final upgraded?) => switch ((
      fetched.finishedAt,
      upgraded.finishedAt,
    )) {
      (final fetchedAt?, final upgradedAt?)
          when fetchedAt.isAfter(upgradedAt) =>
        fetched.error,
      _ => upgraded.error,
    },
  };
}
