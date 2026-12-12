import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/features/collections/collection_view.dart';
import 'package:modulo/features/collections/collections_state.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_placeholder.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/pull_to_refresh.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/shell/sidebar_pins.dart';

/// What can be done with a collection where it is listed, without opening
/// it.
List<MenuEntry> collectionMenu(
  BuildContext context,
  WidgetRef ref,
  Collection collection,
) {
  final online = ref.read(onlineProvider);
  final id = collection.id;
  final name = collection.name;
  final container = ProviderScope.containerOf(context, listen: false);
  final download = ref.read(downloadsProvider).collection(id);
  return [
    MenuAction(
      'Play',
      () => playCollection(actingOf(context), id, name: name),
      icon: Icons.play_arrow_outlined,
    ),
    MenuAction(
      'Shuffle',
      () => playCollection(actingOf(context), id, name: name, shuffle: true),
      icon: Icons.shuffle,
    ),
    const MenuDivider(),
    ...queueEntries(
      context,
      ref,
      what: name,
      items: () => collectionSongs(container, id),
    ),
    if (ref.read(downloadsAvailableProvider)) ...[
      const MenuDivider(),
      if (download.isWanted)
        MenuAction(
          'Remove download',
          () => ref.read(downloadsProvider.notifier).removeCollection(id),
          icon: Icons.file_download_off_outlined,
        )
      else
        MenuAction(
          'Download',
          () async {
            final acting = actingOf(context);
            try {
              await downloadCollection(
                acting,
                await container.read(collectionProvider(id).future),
              );
            } on ServerException catch (error) {
              sayRefusal(acting.messenger, error);
            }
          },
          icon: Icons.arrow_circle_down_outlined,
          enabled: online,
        ),
    ],
    ...pinEntries(context, ref, Pin(PinKind.collection, id)),
    const MenuDivider(),
    if (collection.isOwner) ...[
      MenuAction(
        'Rename',
        () => renameCollection(context, ref, collection),
        icon: Icons.edit_outlined,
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
  ];
}

/// A collection as a cover, with a button to play it.
Widget collectionCover(
  BuildContext context,
  WidgetRef ref,
  Collection collection,
) => CoverTile(
  key: ValueKey(CollectionPlace(collection.id)),
  art: null,
  picture: (size, standIn) =>
      CollectionArtView(art: collection.art, size: size, standIn: standIn),
  title: collection.name,
  detail: collection.detail,
  titleLines: 1,
  menu: (context) => collectionMenu(context, ref, collection),
  menuTooltip: 'Collection options',
  onPlay: () => unawaited(
    playCollection(actingOf(context), collection.id, name: collection.name),
  ),
  onTap: () => openPlace(ref, CollectionPlace(collection.id)),
);

/// Those of [collections] that are shown: those [matches] lets through,
/// and, with [downloads], those with something downloaded.
List<Collection> collectionsShown(
  List<Collection> collections, {
  required bool Function(Iterable<String?> text) matches,
  DownloadsState? downloads,
}) => [
  for (final collection in collections)
    if ((downloads == null || downloads.collection(collection.id).saved > 0) &&
        matches([collection.name, collection.owner]))
      collection,
];

/// Asks for a name and makes a collection of it, opening it.
Future<void> makeCollection(BuildContext context, WidgetRef ref) async {
  final name = await askPlaylistName(
    context,
    title: 'New collection',
    action: 'Create',
  );
  if (name == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final collection = await ref.read(collectionEditorProvider).create(name);
    openPlace(ref, CollectionPlace(collection.id));
  } on ServerException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(error.message)));
  }
}

/// The library's collections, each as a shelf of what is in it, under a
/// way to make another: [empty] where none are shown.
class CollectionShelves extends ConsumerWidget {
  const CollectionShelves({
    super.key,
    required this.collections,
    required this.canMake,
    required this.empty,
    this.tileWidth = 150,
  });

  final List<Collection> collections;

  /// Whether a new one can be made here: with the server, and nothing
  /// filtered for.
  final bool canMake;
  final Widget empty;
  final double tileWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    if (collections.isEmpty && !canMake) return empty;
    return PullToRefresh(
      onRefresh: () async {
        for (final collection in collections) {
          ref.invalidate(collectionProvider(collection.id));
        }
        ref.invalidate(collectionsProvider);
        await ref.read(collectionsProvider.future);
      },
      child: ListView(
        padding: const EdgeInsets.only(bottom: Space.xl),
        children: [
          if (canMake)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.sm),
              child: ListTile(
                dense: true,
                leading: const ArtPlaceholder(icon: Icons.add),
                title: Text(
                  'New collection',
                  style: theme.textTheme.titleSmall,
                ),
                onTap: () => makeCollection(context, ref),
              ),
            ),
          if (collections.isEmpty)
            Padding(
              padding: const EdgeInsets.all(Space.xl),
              child: Text(
                'Group albums and playlists into collections, and share '
                'them. Add them from their ⋯ menu.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: ModuloColors.of(context).textSecondary,
                ),
              ),
            ),
          for (final collection in collections)
            _CollectionShelf(
              key: ValueKey(collection.id),
              collection: collection,
              tileWidth: tileWidth,
            ),
        ],
      ),
    );
  }
}

/// One collection as a shelf: its name, whose it is or what it holds, and
/// its albums and playlists as covers.
class _CollectionShelf extends ConsumerWidget {
  const _CollectionShelf({
    super.key,
    required this.collection,
    required this.tileWidth,
  });

  final Collection collection;
  final double tileWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final answer = ref.watch(collectionProvider(collection.id));
    final items = answer.value?.items;
    final place = CollectionPlace(collection.id);
    // Without the server, what is not on this device is grayed out, and
    // one whose contents were never saved says so.
    final playable = ref.watch(playableNowProvider);
    final notHere = notHereBadge(
      downloads: ref.watch(downloadsAvailableProvider),
    );
    final notSaved =
        items == null &&
        answer.hasError &&
        (!playable.server || answer.error is ServerUnreachableException);
    return Shelf(
      title: collection.name,
      tileWidth: tileWidth,
      action: TextButton(
        onPressed: () => openPlace(ref, place),
        child: Text('Open', semanticsLabel: 'Open "${collection.name}"'),
      ),
      header: Padding(
        padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.xs),
        child: Text(collection.detail, style: theme.textTheme.bodySmall),
      ),
      count: switch (items) {
        null => 1,
        [] => 1,
        final items => items.length,
      },
      tile: (index) => switch (items) {
        // Nothing of it saved: nothing to open, nor to wait for.
        null when notSaved => CoverTile(
          art: null,
          picture: (size, standIn) =>
              CollectionArtView(art: collection.art, size: size),
          title: 'Not saved for offline',
          titleLines: 1,
          dimmed: true,
          badge: notHere,
          onTap: null,
        ),
        // A cover-shaped gap while it loads, or the way in while empty.
        null => SkeletonFill(child: SizedBox.square(dimension: tileWidth)),
        [] => CoverTile(
          art: null,
          picture: (size, standIn) =>
              CollectionArtView(art: collection.art, size: size),
          title: 'Empty',
          detail: collection.canEdit ? 'Add from a ⋯ menu' : '',
          titleLines: 1,
          onTap: () => openPlace(ref, place),
        ),
        final items => CoverTile(
          key: ValueKey(items[index].id),
          art: null,
          picture: (size, standIn) => SizedBox.square(
            dimension: size,
            child: itemArt(items[index], size),
          ),
          drag: switch (items[index].album) {
            final album? => Playable.album(
              ProviderScope.containerOf(context),
              album,
            ),
            null => null,
          },
          title: items[index].title,
          dimmed: !itemHere(playable, items[index]),
          badge: itemHere(playable, items[index]) ? null : notHere,
          detail: switch (items[index]) {
            CollectionItem(:final album?) => album.artist,
            CollectionItem(:final playlist?) =>
              playlist.isOwner ? 'Playlist' : 'From ${playlist.owner}',
            _ => '',
          },
          titleLines: 1,
          onTap: () => openPlace(ref, itemPlace(items[index])),
        ),
      },
    );
  }
}
