import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/collections/collection_sharing.dart';
import 'package:modulo/features/collections/collections_state.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/skeleton.dart';

/// One collection: its albums and playlists as rows, in its order. Tapping
/// one opens it; whoever may change the collection drags them by their
/// handles, takes them out from their menus, and adds more at the end. Its
/// owner says who may see it, in place under its header.
class CollectionView extends ConsumerStatefulWidget {
  const CollectionView({super.key, required this.collectionId});

  final String collectionId;

  @override
  ConsumerState<CollectionView> createState() => _CollectionViewState();
}

class _CollectionViewState extends ConsumerState<CollectionView> {
  /// The order as the person has just dragged it, shown until the server's
  /// answer replaces it.
  List<CollectionItem>? _dragged;

  /// Whether who may see it is open under the header.
  bool _sharing = false;

  String get _id => widget.collectionId;

  @override
  void initState() {
    super.initState();
    // One open before is shown at once as it was then, and asked for again
    // behind that: it may have been changed elsewhere.
    final collection = collectionProvider(_id);
    if (ref.read(collection).hasValue) {
      Future.microtask(() {
        if (mounted) ref.invalidate(collection);
      });
    }
  }

  Future<void> _move(List<CollectionItem> items, int from, int to) async {
    if (to == from) return;
    final moved = items[from];
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _dragged = [...items]
        ..removeAt(from)
        ..insert(to, moved);
    });
    // The server counts among everything in it, which may be more than
    // the person sees: the place before the one it now follows.
    await attemptCollectionChange(
      messenger,
      () => ref.read(collectionEditorProvider).move(_id, moved.id, to),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(collectionProvider(_id), (_, next) {
      if (!next.isLoading && _dragged != null) setState(() => _dragged = null);
    });
    final online = ref.watch(onlineProvider);
    final answer = ref.watch(collectionProvider(_id));
    final detail = answer.value;
    final items = _dragged ?? detail?.items;
    final listed = ref
        .watch(collectionsProvider)
        .value
        ?.where((collection) => collection.id == _id)
        .firstOrNull;
    final collection = detail?.collection ?? listed;
    final art = detail != null && items != null
        ? detail.artOf(items)
        : listed?.art ?? const StackedArt([]);
    final canEdit = online && (collection?.canEdit ?? false);
    Widget filling(Widget child) =>
        SliverFillRemaining(hasScrollBody: false, child: child);

    return CollectionPage(
      art: art,
      title: collection?.name,
      onRefresh: () => ref.refresh(collectionProvider(_id).future),
      slivers: [
        SliverToBoxAdapter(
          child: _Header(
            collectionId: _id,
            collection: collection,
            detail: detail,
            art: art,
            onShare: () => setState(() => _sharing = !_sharing),
          ),
        ),
        if (_sharing && collection != null && collection.isOwner && online)
          SliverToBoxAdapter(
            child: CollectionSharing(
              collection: collection,
              onDone: () => setState(() => _sharing = false),
            ),
          ),
        switch (items) {
          null when answer.hasError => filling(
            ErrorState(
              message: '${answer.error}',
              onRetry: () => ref.invalidate(collectionProvider(_id)),
            ),
          ),
          null => const SliverToBoxAdapter(child: SkeletonRows()),
          [] when !canEdit => filling(
            const EmptyState(
              icon: collectionIcon,
              title: 'Nothing in this collection yet',
              message: "Add albums and playlists from their ⋯ menu.",
            ),
          ),
          final items => SliverReorderableList(
            itemCount: items.length,
            onReorderItem: (from, to) => _move(items, from, to),
            proxyDecorator: (child, index, animation) => Material(
              color: Palette.raised,
              elevation: 6,
              borderRadius: BorderRadius.circular(Radii.cover),
              child: child,
            ),
            itemBuilder: (context, index) => _ItemRow(
              key: ValueKey(items[index].id),
              collectionId: _id,
              item: items[index],
              index: index,
              canEdit: canEdit,
            ),
          ),
        },
        if (canEdit && items != null)
          SliverToBoxAdapter(
            child: _AddInPlace(collectionId: _id, items: items),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: Space.xxl)),
      ],
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({
    required this.collectionId,
    required this.collection,
    required this.detail,
    required this.art,
    required this.onShare,
  });

  final String collectionId;

  /// `null` while it is loading or failed to load.
  final Collection? collection;
  final CollectionDetail? detail;
  final CollectionArt art;
  final VoidCallback onShare;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final collection = this.collection;
    final online = ref.watch(onlineProvider);
    final place = CollectionPlace(collectionId);
    final canPlay = detail?.items.isNotEmpty ?? false;
    Future<void> play({bool shuffle = false}) => playCollection(
      actingOf(context),
      collectionId,
      name: collection?.name ?? '',
      shuffle: shuffle,
    );
    final sharing = collection != null && collection.isOwner
        ? sharingLine(collection)
        : null;
    return CollectionHeader(
      art: art,
      eyebrow: collection == null ? null : 'Collection',
      title: collection?.name,
      details: [
        if (collection != null && !collection.isOwner)
          'From ${collection.owner}',
        if (collection != null) collection.contents,
        ?sharing,
      ],
      actions: [
        if (collection != null)
          ...listActions(
            play: ListPlayButton(
              name: collection.name,
              isOurs: (item) => isPlayedFrom(item, place),
              onPlay: canPlay ? () => unawaited(play()) : null,
            ),
            onShuffle: canPlay ? () => unawaited(play(shuffle: true)) : null,
            // Theirs, or shared with them: the tick takes it out, asking
            // first.
            save: SaveButton(
              saved: true,
              tooltip: collection.isOwner
                  ? 'Delete "${collection.name}"'
                  : 'Remove "${collection.name}"',
              onPressed: !online
                  ? null
                  : collection.isOwner
                  ? () => deleteCollection(context, ref, collection)
                  : () => leaveCollection(context, ref, collection),
            ),
            download: switch (detail) {
              final detail? => DownloadButton(
                status: ref.watch(
                  downloadsProvider.select(
                    (downloads) => downloads.collection(collectionId),
                  ),
                ),
                noun: 'collection',
                onDownload: online
                    ? () => downloadCollection(actingOf(context), detail)
                    : null,
                onRemove: () => ref
                    .read(downloadsProvider.notifier)
                    .removeCollection(collectionId),
              ),
              null => null,
            },
            menu: ListMenuButton(
              tooltip: 'Collection options',
              items: (context) => [
                ...queueEntries(
                  context,
                  ref,
                  what: collection.name,
                  items: () => collectionSongs(
                    ProviderScope.containerOf(context, listen: false),
                    collectionId,
                  ),
                  enabled: canPlay,
                ),
                const MenuDivider(),
                if (collection.isOwner) ...[
                  MenuAction(
                    'Rename',
                    () => renameCollection(context, ref, collection),
                    icon: Icons.edit_outlined,
                    enabled: online,
                  ),
                  MenuAction(
                    'Share',
                    onShare,
                    icon: Icons.group_add_outlined,
                    enabled: online,
                  ),
                  MenuAction(
                    'Delete',
                    () => deleteCollection(context, ref, collection),
                    icon: Icons.delete_outline,
                    enabled: online,
                  ),
                ] else
                  MenuAction(
                    'Remove',
                    () => leaveCollection(context, ref, collection),
                    icon: Icons.visibility_off_outlined,
                    enabled: online,
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Keeps the collection on this device: each album and playlist in it,
/// the server being asked to get audio for what has none yet.
Future<void> downloadCollection(
  Acting acting,
  CollectionDetail collection,
) async {
  final container = acting.container;
  final downloads = container.read(downloadsProvider.notifier);
  await downloads.keepCollection(collection);
  final api = container.read(serverApiProvider);
  for (final item in collection.items) {
    try {
      switch (item) {
        case CollectionItem(:final album?)
            when (album.tracksWithAudio ?? 0) < (album.trackCount ?? 0):
          await api.requestAlbumFetch(album.id);
          downloads.followFetch(albumId: album.id);
        case CollectionItem(:final playlist?):
          final detail = await container.read(
            playlistProvider(playlist.id).future,
          );
          if (detail.entries.every((entry) => entry.listed.track.isPlayable)) {
            continue;
          }
          await api.requestPlaylistFetch(playlist.id);
          downloads.followFetch(playlistId: playlist.id);
      }
    } on ServerException catch (error) {
      sayRefusal(acting.messenger, error);
      return;
    }
  }
}

Future<void> renameCollection(
  BuildContext context,
  WidgetRef ref,
  Collection collection,
) async {
  final name = await askPlaylistName(
    context,
    title: 'Rename collection',
    action: 'Rename',
    initial: collection.name,
  );
  if (name == null || name == collection.name || !context.mounted) return;
  await attemptCollectionChange(
    ScaffoldMessenger.of(context),
    () => ref.read(collectionEditorProvider).rename(collection.id, name),
  );
}

Future<void> deleteCollection(
  BuildContext context,
  WidgetRef ref,
  Collection collection,
) async {
  final sure = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Delete "${collection.name}"?'),
      content: const Text(
        "This can't be undone. Its albums and playlists stay as they are.",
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
  final container = ProviderScope.containerOf(context, listen: false);
  await attemptCollectionChange(ScaffoldMessenger.of(context), () async {
    await container.read(collectionEditorProvider).delete(collection.id);
    await container
        .read(downloadsProvider.notifier)
        .removeCollection(collection.id);
    container
        .read(pageStacksProvider.notifier)
        .forget(CollectionPlace(collection.id));
  });
}

/// Stops seeing a collection someone shared, asking first.
Future<void> leaveCollection(
  BuildContext context,
  WidgetRef ref,
  Collection collection,
) async {
  final sure = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Remove "${collection.name}"?'),
      content: Text(
        'It goes from your library. ${collection.owner} can share it again.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Remove'),
        ),
      ],
    ),
  );
  if (sure != true || !context.mounted) return;
  final me = ref.read(sessionProvider).value?.user.id;
  if (me == null) return;
  final container = ProviderScope.containerOf(context, listen: false);
  await attemptCollectionChange(ScaffoldMessenger.of(context), () async {
    await container.read(collectionEditorProvider).leave(collection.id, me);
    await container
        .read(downloadsProvider.notifier)
        .removeCollection(collection.id);
    container
        .read(pageStacksProvider.notifier)
        .forget(CollectionPlace(collection.id));
  });
}

/// What an item is, under its name: "Album · Radiohead · 1997",
/// "Playlist · From alex · 18 songs".
String itemDetail(CollectionItem item) => switch (item) {
  CollectionItem(:final album?) => [
    'Album',
    if (album.artist.isNotEmpty) album.artist,
    ?album.year,
  ].join(' · '),
  CollectionItem(:final playlist?) => [
    'Playlist',
    if (!playlist.isOwner) 'From ${playlist.owner}',
    trackCount(playlist.trackCount),
  ].join(' · '),
  _ => '',
};

/// An item's picture: an album's cover, a playlist's four.
Widget itemArt(CollectionItem item, double size) => switch (item) {
  CollectionItem(:final album?) => ArtImage(
    source: ArtSource.album(album.id),
    size: size,
  ),
  CollectionItem(:final playlist?) => CollectionArtView(
    art: playlist.art,
    size: size,
  ),
  _ => SizedBox.square(dimension: size),
};

/// The page an item opens.
Place itemPlace(CollectionItem item) => switch (item) {
  CollectionItem(:final album?) => AlbumPlace(catalogId: album.id),
  CollectionItem(:final playlist?) => PlaylistPlace(playlist.id),
  _ => throw StateError('an item of no kind'),
};

/// One of a collection's albums or playlists.
class _ItemRow extends ConsumerWidget {
  const _ItemRow({
    super.key,
    required this.collectionId,
    required this.item,
    required this.index,
    required this.canEdit,
  });

  final String collectionId;
  final CollectionItem item;
  final int index;
  final bool canEdit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    List<MenuEntry> entries(BuildContext context) => [
      MenuAction(
        'Open',
        () => openPlace(ref, itemPlace(item)),
        icon: Icons.open_in_new,
      ),
      if (canEdit)
        MenuAction(
          'Remove from this collection',
          () => attemptCollectionChange(
            ScaffoldMessenger.of(context),
            () => ref
                .read(collectionEditorProvider)
                .remove(collectionId, item.id),
          ),
          icon: Icons.remove_circle_outline,
        ),
    ];
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () => openPlace(ref, itemPlace(item)),
        onSecondaryTapUp: (details) =>
            showMenuAt(context, details.globalPosition, entries),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.lg,
            Space.xs + 2,
            Space.sm,
            Space.xs + 2,
          ),
          child: Row(
            children: [
              itemArt(item, 48),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      itemDetail(item),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              MoreButton(
                compact: true,
                tooltip: 'More',
                subject: MenuSubject(title: item.title, art: itemArt(item, 40)),
                entries: entries,
              ),
              if (canEdit) DragHandle(index: index),
            ],
          ),
        ),
      ),
    );
  }
}

/// At the end of a collection the person may change: a field that finds
/// among their albums and playlists, and what it finds under it, each
/// with a way to add it.
class _AddInPlace extends ConsumerStatefulWidget {
  const _AddInPlace({required this.collectionId, required this.items});

  final String collectionId;

  /// What is in the collection already, which is not offered again.
  final List<CollectionItem> items;

  /// The most that is offered at once.
  static const most = 6;

  @override
  ConsumerState<_AddInPlace> createState() => _AddInPlaceState();
}

class _AddInPlaceState extends ConsumerState<_AddInPlace> {
  final _text = TextEditingController();

  /// Those being added, by album or playlist ID.
  final _adding = <String>{};

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _add({String? albumId, String? playlistId}) async {
    final id = albumId ?? playlistId!;
    setState(() => _adding.add(id));
    await attemptCollectionChange(
      ScaffoldMessenger.of(context),
      () => ref
          .read(collectionEditorProvider)
          .add(widget.collectionId, albumId: albumId, playlistId: playlistId),
    );
    if (mounted) setState(() => _adding.remove(id));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final words = _text.text.trim().toLowerCase().split(RegExp(r'\s+'))
      ..removeWhere((word) => word.isEmpty);
    bool matches(Iterable<String?> text) {
      final haystack = text.whereType<String>().join(' ').toLowerCase();
      return words.every(haystack.contains);
    }

    final inIt = {
      for (final item in widget.items) item.album?.id ?? item.playlist?.id,
    };
    final found = words.isEmpty
        ? const <CollectionItem>[]
        : [
            for (final album in ref.watch(albumsProvider).value ?? <Album>[])
              if (!inIt.contains(album.id) &&
                  matches([album.title, album.artist]))
                CollectionItem(id: album.id, album: album),
            for (final playlist
                in ref.watch(playlistsProvider).value ?? <Playlist>[])
              if (!inIt.contains(playlist.id) &&
                  matches([playlist.name, playlist.owner]))
                CollectionItem(id: playlist.id, playlist: playlist),
          ].take(_AddInPlace.most).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.lg,
            Space.sm,
            Space.lg,
            Space.xs,
          ),
          child: TextField(
            controller: _text,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Add an album or playlist',
              prefixIcon: const Icon(Icons.add, size: 20),
              suffixIcon: _text.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.close),
                      onPressed: _text.clear,
                    ),
            ),
          ),
        ),
        if (words.isNotEmpty && found.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.xl,
              Space.sm,
              Space.lg,
              Space.sm,
            ),
            child: Text(
              'Nothing in your library matches.',
              style: theme.textTheme.bodySmall,
            ),
          ),
        for (final item in found)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.lg,
              Space.xs,
              Space.lg,
              Space.xs,
            ),
            child: Row(
              children: [
                itemArt(item, 40),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                      Text(
                        itemDetail(item),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: Space.sm),
                if (_adding.contains(item.id))
                  const Padding(
                    padding: EdgeInsets.all(Space.sm),
                    child: SmallSpinner(),
                  )
                else
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => _add(
                      albumId: item.album?.id,
                      playlistId: item.playlist?.id,
                    ),
                    child: Text('Add', semanticsLabel: 'Add "${item.title}"'),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
