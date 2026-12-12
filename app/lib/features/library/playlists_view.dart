import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/song_pick.dart';
import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/playlist_actions.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/collections/add_to_collection.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/playlist_sharing.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/not_saved.dart';
import 'package:modulo/features/library/refusals_note.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/features/share/share_links.dart';
import 'package:modulo/widgets/actions_menu.dart';

/// One playlist's tracks. Tapping a track plays the playlist from there;
/// dragging a track by its handle moves it.
class PlaylistPage extends ConsumerStatefulWidget {
  const PlaylistPage({super.key, required this.playlistId});

  final String playlistId;

  @override
  ConsumerState<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends ConsumerState<PlaylistPage> {
  /// The order as the person has just dragged it, shown until the server's
  /// answer replaces it.
  List<PlaylistEntry>? _dragged;

  String get _id => widget.playlistId;

  @override
  void initState() {
    super.initState();
    // A playlist that was open before is shown at once as it was then, and
    // asked for again behind that: it may have been changed elsewhere.
    final playlist = playlistProvider(_id);
    if (ref.read(playlist).hasValue) {
      Future.microtask(() {
        if (mounted) ref.invalidate(playlist);
      });
    }
  }

  Future<void> _move(List<PlaylistEntry> entries, int from, int to) async {
    if (to == from) return;
    final moved = entries[from];
    setState(() {
      _dragged = [...entries]
        ..removeAt(from)
        ..insert(to, moved);
    });
    await attemptPlaylistChange(
      context,
      () => ref.read(playlistEditorProvider).move(_id, moved.entryId, to),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Whatever the server answers is how it is, whatever was dragged.
    ref.listen(playlistProvider(_id), (_, next) {
      if (!next.isLoading && _dragged != null) setState(() => _dragged = null);
    });
    final online = ref.watch(onlineProvider);
    final answer = ref.watch(playlistProvider(_id));
    final detail = answer.value;
    final entries = _dragged ?? detail?.entries;
    // The covers of its first four albums, as Modulo shows a playlist: as
    // its tracks stand, dragged or not, and as it is listed until they come,
    // or where it was never saved.
    final listed = entries == null
        ? ref
              .watch(playlistsProvider)
              .value
              ?.where((playlist) => playlist.id == _id)
              .firstOrNull
        : null;
    final playable = ref.watch(playableNowProvider);
    final art = entries != null
        ? MosaicArt.first(entries.map((entry) => entry.listed.art))
        : listed?.art ?? const MosaicArt([]);
    final items = entries == null
        ? null
        : [
            for (final entry in entries)
              QueueItem.listed(
                entry.listed,
                playedFrom: playedFromTag(PlaylistPlace(_id)),
              ),
          ];
    void playFrom(int index) =>
        ref.read(playbackProvider.notifier).playList(items!, startAt: index);
    Widget filling(Widget child) =>
        SliverFillRemaining(hasScrollBody: false, child: child);

    final shown = entries ?? const <PlaylistEntry>[];
    // Several of its songs can be picked, to be carried together.
    return SongPicking(
      count: shown.length,
      keyAt: (index) => shown[index].entryId,
      playableAt: (index) => Playable.song(shown[index].listed),
      trackIdAt: (index) => shown[index].listed.track.id,
      child: CollectionPage(
        art: art,
        title: detail?.playlist.name ?? listed?.name,
        slivers: [
          SliverToBoxAdapter(
            child: _Header(
              detail: detail,
              listed: listed,
              playlistId: _id,
              art: art,
              items: items,
            ),
          ),
          SliverToBoxAdapter(
            child: RefusalsNote(
              which: (edit) => switch (edit) {
                PlaylistAdd(:final playlistId) ||
                PlaylistRemoval(:final playlistId) => playlistId == _id,
                _ => false,
              },
            ),
          ),
          // Why some are grayed out, said once.
          if (!playable.server &&
              (entries ?? const <PlaylistEntry>[]).any(
                (entry) => !playable.onDevice(entry.listed.track.id),
              ))
            SliverToBoxAdapter(
              child: OfflineNote(
                notHereWords(downloads: ref.watch(downloadsAvailableProvider)),
              ),
            ),
          switch (entries) {
            null when answer.hasError => filling(
              LoadFailure(
                error: answer.error,
                onRetry: () => ref.invalidate(playlistProvider(_id)),
              ),
            ),
            null => const SliverToBoxAdapter(child: SkeletonRows()),
            [] => filling(
              const EmptyState(
                icon: Icons.queue_music,
                title: 'Nothing in this playlist yet',
                message: "Add songs from a song's ⋯ menu.",
              ),
            ),
            final entries => SliverMainAxisGroup(
              slivers: [
                SliverToBoxAdapter(
                  child: TrackListHeader(
                    album: true,
                    handles: online && (detail?.playlist.canEdit ?? false),
                  ),
                ),
                SliverReorderableList(
                  itemCount: entries.length,
                  // `to` is the place among the rows once the dragged one is
                  // lifted out, which is also how the server counts it.
                  onReorderItem: (from, to) => _move(entries, from, to),
                  proxyDecorator: (child, index, animation) => Material(
                    color: Palette.raised,
                    elevation: 6,
                    borderRadius: BorderRadius.circular(Radii.cover),
                    child: child,
                  ),
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    final canEdit = detail?.playlist.canEdit ?? false;
                    // Added where the server could not be told, until it is.
                    final pending = isPendingEntry(entry.entryId);
                    return ListedTrackTile(
                      key: ValueKey(entry.entryId),
                      listed: entry.listed,
                      pick: entry.entryId,
                      onPlay: () => playFrom(index),
                      pending: pending,
                      more: [
                        // Without the server, sent once it is back.
                        if (canEdit)
                          TrackAction(
                            'Remove from this playlist',
                            () => attemptPlaylistChange(
                              context,
                              () => ref
                                  .read(playlistEditorProvider)
                                  .remove(
                                    _id,
                                    entry.entryId,
                                    title: entry.listed.track.title,
                                  ),
                            ),
                            icon: Icons.remove_circle_outline,
                            offline: true,
                          ),
                      ],
                      // Reordering is a change on the server, and not for those
                      // it is shared with to listen to.
                      handle: online && canEdit && !pending
                          ? DragHandle(index: index)
                          : null,
                    );
                  },
                ),
              ],
            ),
          },
          const SliverToBoxAdapter(child: SizedBox(height: 32)),
        ],
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({
    required this.detail,
    required this.listed,
    required this.playlistId,
    required this.art,
    required this.items,
  });

  /// `null` while the playlist is loading or failed to load.
  final PlaylistDetail? detail;

  /// The playlist as the list of them has it, where [detail] is not there.
  final Playlist? listed;
  final String playlistId;
  final CollectionArt art;

  /// Its tracks as the queue holds them, in the order shown; `null` while
  /// it is loading.
  final List<QueueItem>? items;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = this.detail;
    final playlist = detail?.playlist ?? listed;
    final items = this.items;
    final online = ref.watch(onlineProvider);
    final player = ref.read(playbackProvider.notifier);
    final canPlay = items != null && items.isNotEmpty;
    return CollectionHeader(
      art: art,
      eyebrow: playlist == null
          ? null
          : playlist.isOwner
          ? 'Playlist'
          : 'Shared playlist',
      title: playlist?.name,
      details: [
        if (playlist != null && !playlist.isOwner) 'From ${playlist.owner}',
        if (playlist != null) trackCount(playlist.trackCount),
      ],
      actions: [
        if (detail != null && playlist != null && items != null)
          ...listActions(
            play: ListPlayButton(
              name: playlist.name,
              isOurs: (item) => isPlayedFrom(item, PlaylistPlace(playlistId)),
              onPlay: canPlay ? () => player.playList(items, startAt: 0) : null,
            ),
            onShuffle: canPlay ? () => player.playShuffled(items) : null,
            // It is the person's, or shared with them: the tick takes it
            // out of their playlists, asking first. One seen through a
            // collection is not among them.
            save: playlist.throughCollection
                ? null
                : SaveButton(
                    saved: true,
                    tooltip: playlist.isOwner
                        ? 'Delete "${playlist.name}"'
                        : 'Remove "${playlist.name}"',
                    onPressed: !online
                        ? null
                        : playlist.isOwner
                        ? () => deletePlaylist(
                            context,
                            ref,
                            playlistId,
                            playlist.name,
                          )
                        : () => leavePlaylist(
                            context,
                            ref,
                            playlistId,
                            playlist.name,
                            ask: true,
                          ),
                  ),
            download: DownloadButton(
              status: ref.watch(
                downloadsProvider.select(
                  (downloads) => downloads.playlist(playlistId),
                ),
              ),
              noun: 'playlist',
              onDownload: online
                  ? () => downloadPlaylist(actingOf(context), detail)
                  : null,
              onRemove: () => ref
                  .read(downloadsProvider.notifier)
                  .removePlaylist(playlistId),
            ),
            menu: ListMenuButton(
              tooltip: 'Playlist options',
              items: (context) => [
                ...queueEntries(
                  context,
                  ref,
                  what: playlist.name,
                  items: () => items,
                ),
                // The rest are the server's doing.
                if (canPlay)
                  radioMenuItem(
                    context,
                    ref,
                    PlaylistSeed(playlistId),
                    title: playlist.name,
                  ),
                const MenuDivider(),
                if (detail.entries.any(
                      (entry) => !entry.listed.track.isPlayable,
                    ) &&
                    (ref
                            .read(playlistFetchProvider(playlistId))
                            .value
                            ?.isAvailable ??
                        false))
                  keepOnServerEntry(
                    ref,
                    enabled: online,
                    keep: () =>
                        keepPlaylistOnServer(actingOf(context), playlistId),
                  ),
                addToCollectionEntry(context, ref, (
                  what: playlist.name,
                  albumId: null,
                  playlistId: playlistId,
                )),
                shareLinkMenuItem(context, ref, ShareKind.playlist, playlistId),
                const MenuDivider(),
                if (playlist.isOwner) ...[
                  MenuAction(
                    'Rename',
                    () =>
                        renamePlaylist(context, ref, playlistId, playlist.name),
                    icon: Icons.edit_outlined,
                    enabled: online,
                  ),
                  MenuAction(
                    'Share…',
                    () => showShareDialog(context, playlist),
                    icon: Icons.group_add_outlined,
                    enabled: online,
                  ),
                  MenuAction(
                    'Delete',
                    () =>
                        deletePlaylist(context, ref, playlistId, playlist.name),
                    icon: Icons.delete_outline,
                    enabled: online,
                  ),
                ] else ...[
                  MenuAction(
                    'Save a copy',
                    () => copyPlaylist(context, ref, playlistId, playlist.name),
                    icon: Icons.copy_all_outlined,
                    enabled: online,
                  ),
                  if (!playlist.throughCollection)
                    MenuAction(
                      'Remove',
                      () => leavePlaylist(
                        context,
                        ref,
                        playlistId,
                        playlist.name,
                      ),
                      icon: Icons.visibility_off_outlined,
                      enabled: online,
                    ),
                ],
              ],
            ),
            status: _FetchStatus(playlist: detail),
          ),
      ],
    );
  }
}

/// How many of the playlist's tracks the server is still getting audio
/// for, while it is. Looks again at the playlist each time one is done.
class _FetchStatus extends ConsumerWidget {
  const _FetchStatus({required this.playlist});

  final PlaylistDetail playlist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(onlineProvider) ||
        playlist.entries.every((entry) => entry.listed.track.isPlayable)) {
      return const SizedBox.shrink();
    }
    final id = playlist.playlist.id;
    ref.listen(playlistFetchProvider(id), (previous, next) {
      final before = previous?.value?.waiting;
      final after = next.value?.waiting;
      if (before != null && after != null && after < before) {
        ref.invalidate(playlistProvider(id));
      }
    });
    return FetchProgress(fetch: ref.watch(playlistFetchProvider(id)).value);
  }
}
