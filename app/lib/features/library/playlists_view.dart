import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/playlist_actions.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/playlist_sharing.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/features/share/share_links.dart';
import 'package:modulo/widgets/actions_menu.dart';

/// Runs a change to a playlist and says so if the server refuses it.
Future<void> _attempt(
  BuildContext context,
  Future<void> Function() change,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await change();
  } on ServerException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(error.message)));
  }
}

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
    await _attempt(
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
    // its tracks stand, dragged or not, and as it is listed until they come.
    final listed = entries == null
        ? ref
              .watch(playlistsProvider)
              .value
              ?.where((playlist) => playlist.id == _id)
              .firstOrNull
        : null;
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

    return CollectionPage(
      art: art,
      title: detail?.playlist.name,
      slivers: [
        SliverToBoxAdapter(
          child: _Header(
            detail: detail,
            playlistId: _id,
            art: art,
            items: items,
          ),
        ),
        switch (entries) {
          null when answer.hasError => filling(
            ErrorState(
              message: '${answer.error}',
              onRetry: () => ref.invalidate(playlistProvider(_id)),
            ),
          ),
          null => const SliverToBoxAdapter(child: SkeletonRows()),
          [] => filling(
            const EmptyState(
              icon: Icons.queue_music,
              title: 'Nothing in this playlist yet',
              message:
                  'Add tracks from the menu at the end of a track, in an '
                  'album or in your favorites.',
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
                  return ListedTrackTile(
                    key: ValueKey(entry.entryId),
                    listed: entry.listed,
                    onPlay: () => playFrom(index),
                    more: [
                      if (canEdit)
                        TrackAction(
                          'Remove from this playlist',
                          () => _attempt(
                            context,
                            () => ref
                                .read(playlistEditorProvider)
                                .remove(_id, entry.entryId),
                          ),
                          icon: Icons.remove_circle_outline,
                        ),
                    ],
                    // Reordering is a change on the server, and not for those
                    // it is shared with to listen to.
                    handle: online && canEdit ? DragHandle(index: index) : null,
                  );
                },
              ),
            ],
          ),
        },
        const SliverToBoxAdapter(child: SizedBox(height: 32)),
      ],
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({
    required this.detail,
    required this.playlistId,
    required this.art,
    required this.items,
  });

  /// `null` while the playlist is loading or failed to load.
  final PlaylistDetail? detail;
  final String playlistId;
  final CollectionArt art;

  /// Its tracks as the queue holds them, in the order shown; `null` while
  /// it is loading.
  final List<QueueItem>? items;

  Future<void> _rename(BuildContext context, WidgetRef ref, String now) async {
    final name = await askPlaylistName(
      context,
      title: 'Rename playlist',
      action: 'Rename',
      initial: now,
    );
    if (name == null || name == now || !context.mounted) return;
    await _attempt(
      context,
      () => ref.read(playlistEditorProvider).rename(playlistId, name),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, String name) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "$name"?'),
        content: const Text(
          'The playlist is deleted for good. Its tracks stay in the library.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: dangerButton(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return;
    await _attempt(context, () async {
      await ref.read(playlistEditorProvider).delete(playlistId);
      ref.read(pageStacksProvider.notifier).forget(PlaylistPlace(playlistId));
    });
  }

  Future<void> _copy(BuildContext context, WidgetRef ref, String now) async {
    final name = await askPlaylistName(
      context,
      title: 'Save a copy',
      action: 'Save',
      initial: now,
    );
    if (name == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    await _attempt(context, () async {
      await ref.read(playlistEditorProvider).copy(playlistId, name: name);
      messenger.showSnackBar(
        SnackBar(content: Text('Saved "$name" among your playlists.')),
      );
    });
  }

  /// Stops seeing a playlist shared with the person: asking first when
  /// [ask], as its tick does, which is easily touched.
  Future<void> _leave(
    BuildContext context,
    WidgetRef ref,
    String name, {
    bool ask = false,
  }) async {
    final me = ref.read(sessionProvider).value?.user.id;
    if (me == null) return;
    if (ask) {
      final sure = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Stop seeing "$name"?'),
          content: const Text(
            'It goes from your playlists until it is shared with you again.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Stop seeing it'),
            ),
          ],
        ),
      );
      if (sure != true || !context.mounted) return;
    }
    await _attempt(context, () async {
      await ref.read(playlistEditorProvider).leave(playlistId, me);
      ref.read(pageStacksProvider.notifier).forget(PlaylistPlace(playlistId));
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = this.detail;
    final playlist = detail?.playlist;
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
            // out of their playlists, asking first.
            save: SaveButton(
              saved: true,
              tooltip: playlist.isOwner
                  ? 'Delete "${playlist.name}"'
                  : 'Stop seeing "${playlist.name}"',
              onPressed: !online
                  ? null
                  : playlist.isOwner
                  ? () => _delete(context, ref, playlist.name)
                  : () => _leave(context, ref, playlist.name, ask: true),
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
                shareLinkMenuItem(context, ref, ShareKind.playlist, playlistId),
                const MenuDivider(),
                if (playlist.isOwner) ...[
                  MenuAction(
                    'Rename',
                    () => _rename(context, ref, playlist.name),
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
                    () => _delete(context, ref, playlist.name),
                    icon: Icons.delete_outline,
                    enabled: online,
                  ),
                ] else ...[
                  MenuAction(
                    'Save a copy',
                    () => _copy(context, ref, playlist.name),
                    icon: Icons.copy_all_outlined,
                    enabled: online,
                  ),
                  MenuAction(
                    'Stop seeing it',
                    () => _leave(context, ref, playlist.name),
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
