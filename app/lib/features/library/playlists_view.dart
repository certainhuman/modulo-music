import 'package:flutter_riverpod/flutter_riverpod.dart';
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
import 'package:modulo/widgets/art_placeholder.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';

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

/// The signed-in person's playlists, and a way to make another.
class PlaylistsView extends ConsumerWidget {
  const PlaylistsView({super.key});

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final name = await askPlaylistName(
      context,
      title: 'New playlist',
      action: 'Create',
    );
    if (name == null || !context.mounted) return;
    await _attempt(
      context,
      () => ref.read(playlistEditorProvider).create(name),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    final answer = ref.watch(playlistsProvider);
    final playlists = answer.value;
    if (playlists == null) {
      return answer.hasError
          ? (online
                ? ErrorState(
                    message: '${answer.error}',
                    onRetry: () => ref.invalidate(playlistsProvider),
                  )
                : const _NoPlaylists())
          : const SkeletonFill(child: SkeletonRows(trailing: false));
    }

    return RefreshIndicator(
      onRefresh: () => ref.refresh(playlistsProvider.future),
      child: ListView(
        children: [
          ListTile(
            leading: const ArtPlaceholder(icon: Icons.favorite),
            title: const Text('Favourite songs'),
            subtitle: switch (ref.watch(favouritesProvider).value?.length) {
              null => null,
              final count => Text(trackCount(count)),
            },
            onTap: () => openPlace(ref, const FavouritesPlace()),
          ),
          // Playlists are kept on the server, so making one needs it.
          if (online)
            ListTile(
              leading: const ArtPlaceholder(icon: Icons.add),
              title: const Text('New playlist'),
              onTap: () => _create(context, ref),
            ),
          for (final playlist in playlists.where((p) => p.isOwner))
            _PlaylistTile(playlist: playlist),
          if (playlists.any((playlist) => !playlist.isOwner)) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                'Shared with you',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            for (final playlist in playlists.where((p) => !p.isOwner))
              _PlaylistTile(playlist: playlist),
          ],
          if (playlists.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'Playlists you make are kept here. Add tracks to one from '
                'the menu at the end of a track.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PlaylistTile extends ConsumerWidget {
  const _PlaylistTile({required this.playlist});

  final Playlist playlist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: CollectionArtView(art: playlist.art, size: 48),
      title: Text(playlist.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          if (!playlist.isOwner) 'From ${playlist.owner}',
          trackCount(playlist.trackCount),
        ].join(' · '),
      ),
      onTap: () => openPlace(ref, PlaylistPlace(playlist.id)),
    );
  }
}

class _NoPlaylists extends StatelessWidget {
  const _NoPlaylists();

  @override
  Widget build(BuildContext context) {
    return const EmptyState(
      icon: Icons.cloud_off,
      title: 'No playlists are downloaded to this device',
      message: 'Playlists you have opened while connected show up here.',
    );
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
    void playFrom(int index) => ref.read(playbackProvider.notifier).playList([
      for (final entry in entries!)
        QueueItem.listed(entry.listed, playedFrom: 'playlist:$_id'),
    ], startAt: index);
    Widget filling(Widget child) =>
        SliverFillRemaining(hasScrollBody: false, child: child);

    return CollectionPage(
      art: art,
      title: detail?.playlist.name,
      slivers: [
        SliverToBoxAdapter(
          child: _Header(
            playlist: detail?.playlist,
            playlistId: _id,
            art: art,
            onPlay: entries == null || entries.isEmpty
                ? null
                : () => playFrom(0),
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
                  'album or in your favourites.',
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

enum _PlaylistAction { radio, rename, share, delete, copy, leave }

class _Header extends ConsumerWidget {
  const _Header({
    required this.playlist,
    required this.playlistId,
    required this.art,
    required this.onPlay,
  });

  /// `null` while the playlist is loading or failed to load.
  final Playlist? playlist;
  final String playlistId;
  final CollectionArt art;

  /// Plays it from the top; `null` for an empty playlist.
  final VoidCallback? onPlay;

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

  Future<void> _leave(BuildContext context, WidgetRef ref) async {
    final me = ref.read(sessionProvider).value?.user.id;
    if (me == null) return;
    await _attempt(context, () async {
      await ref.read(playlistEditorProvider).leave(playlistId, me);
      ref.read(pageStacksProvider.notifier).forget(PlaylistPlace(playlistId));
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playlist = this.playlist;
    final onPlay = this.onPlay;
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
        if (onPlay != null && playlist != null)
          ListPlayButton(
            name: playlist.name,
            isOurs: (item) => item.playedFrom == 'playlist:$playlistId',
            onPlay: onPlay,
          ),
        if (playlist != null)
          PopupMenuButton<_PlaylistAction>(
            tooltip: 'Playlist options',
            icon: const Icon(Icons.more_horiz),
            iconSize: 28,
            // All of these are changes on the server.
            enabled: ref.watch(onlineProvider),
            onSelected: (action) => switch (action) {
              _PlaylistAction.radio => startRadioAndSay(
                context,
                ref,
                PlaylistSeed(playlistId),
                title: playlist.name,
              ),
              _PlaylistAction.rename => _rename(context, ref, playlist.name),
              _PlaylistAction.share => showShareDialog(context, playlist),
              _PlaylistAction.delete => _delete(context, ref, playlist.name),
              _PlaylistAction.copy => _copy(context, ref, playlist.name),
              _PlaylistAction.leave => _leave(context, ref),
            },
            itemBuilder: (context) => [
              if (onPlay != null)
                const PopupMenuItem(
                  value: _PlaylistAction.radio,
                  child: Text('Start radio'),
                ),
              if (playlist.isOwner) ...const [
                PopupMenuItem(
                  value: _PlaylistAction.rename,
                  child: Text('Rename'),
                ),
                PopupMenuItem(
                  value: _PlaylistAction.share,
                  child: Text('Share…'),
                ),
                PopupMenuItem(
                  value: _PlaylistAction.delete,
                  child: Text('Delete'),
                ),
              ] else ...const [
                PopupMenuItem(
                  value: _PlaylistAction.copy,
                  child: Text('Save a copy'),
                ),
                PopupMenuItem(
                  value: _PlaylistAction.leave,
                  child: Text('Stop seeing it'),
                ),
              ],
            ],
          ),
      ],
    );
  }
}
