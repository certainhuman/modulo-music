import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/collections/add_to_collection.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/playlist_sharing.dart';
import 'package:modulo/features/share/share_links.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/shell/sidebar_pins.dart';

/// The songs of a playlist, or of the favorite songs at [place], as the
/// queue holds them.
Future<List<QueueItem>> playlistSongs(
  ProviderContainer container,
  Place place,
) async => [
  for (final listed in switch (place) {
    PlaylistPlace(:final id) => [
      for (final entry in (await container.read(
        playlistProvider(id).future,
      )).entries)
        entry.listed,
    ],
    _ => await container.read(favoritesProvider.future),
  })
    QueueItem.listed(listed, playedFrom: playedFromTag(place)),
];

/// Plays a playlist, or the favorite songs at [place], from the first of
/// its songs that can be played, or [shuffle]d, without opening it: as its
/// cover's button does. [name] is what it is called, to say if none of it
/// can be.
Future<void> playPlaylist(
  BuildContext context,
  WidgetRef ref,
  Place place, {
  required String name,
  bool shuffle = false,
}) async {
  final (:container, :messenger) = actingOf(context);
  final List<QueueItem> songs;
  try {
    songs = await playlistSongs(container, place);
  } on ServerException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(error.message)));
    return;
  }
  final player = container.read(playbackProvider.notifier);
  final played = shuffle
      ? await player.playShuffled(songs)
      : await player.playFromStart(songs);
  if (!played) {
    messenger.showSnackBar(
      SnackBar(content: Text('Nothing in "$name" can be played now.')),
    );
  }
}

/// Downloads the playlist to this device: what of it the server has audio
/// for now, and the rest as it arrives, the server being asked to get it.
/// A playlist the person sees is theirs or shared with them, so kept on the
/// server already.
Future<void> downloadPlaylist(Acting acting, PlaylistDetail playlist) async {
  final downloads = acting.container.read(downloadsProvider.notifier);
  await downloads.keepPlaylist(playlist);
  if (playlist.entries.every((entry) => entry.listed.track.isPlayable)) return;
  if (await keepPlaylistOnServer(acting, playlist.playlist.id)) {
    downloads.followFetch(playlistId: playlist.playlist.id);
  }
}

/// Has the server keep copies of the playlist's tracks that stream, or get
/// audio for those without any where it cannot stream. Says why not, and
/// returns `false`, if it will not.
Future<bool> keepPlaylistOnServer(Acting acting, String playlistId) async {
  try {
    await acting.container
        .read(serverApiProvider)
        .requestPlaylistFetch(playlistId);
  } on ServerException catch (error) {
    sayRefusal(acting.messenger, error);
    return false;
  }
  acting.container.invalidate(playlistFetchProvider(playlistId));
  return true;
}

/// Runs a change to a playlist and says so if the server refuses it.
Future<void> attemptPlaylistChange(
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

/// Asks for a new name for the playlist [id], now called [now], and gives
/// it that.
Future<void> renamePlaylist(
  BuildContext context,
  WidgetRef ref,
  String id,
  String now,
) async {
  final name = await askPlaylistName(
    context,
    title: 'Rename playlist',
    action: 'Rename',
    initial: now,
  );
  if (name == null || name == now || !context.mounted) return;
  await attemptPlaylistChange(
    context,
    () => ref.read(playlistEditorProvider).rename(id, name),
  );
}

/// Deletes the playlist [id], called [name], once the person is sure.
Future<void> deletePlaylist(
  BuildContext context,
  WidgetRef ref,
  String id,
  String name,
) async {
  final sure = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Delete "$name"?'),
      content: const Text(
        "This can't be undone. Its songs stay in your library.",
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
  await attemptPlaylistChange(context, () async {
    await ref.read(playlistEditorProvider).delete(id);
    ref.read(pageStacksProvider.notifier).forget(PlaylistPlace(id));
  });
}

/// Saves a copy of the playlist [id], shared with the person, among their
/// own, by a name they choose.
Future<void> copyPlaylist(
  BuildContext context,
  WidgetRef ref,
  String id,
  String now,
) async {
  final name = await askPlaylistName(
    context,
    title: 'Save a copy',
    action: 'Save',
    initial: now,
  );
  if (name == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  await attemptPlaylistChange(context, () async {
    await ref.read(playlistEditorProvider).copy(id, name: name);
    messenger.showSnackBar(
      SnackBar(content: Text('Saved "$name" to your playlists.')),
    );
  });
}

/// Stops seeing the playlist [id], called [name], shared with the person:
/// asking first when [ask], as its tick does, which is easily touched.
Future<void> leavePlaylist(
  BuildContext context,
  WidgetRef ref,
  String id,
  String name, {
  bool ask = false,
}) async {
  final me = ref.read(sessionProvider).value?.user.id;
  if (me == null) return;
  if (ask) {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove "$name"?'),
        content: const Text(
          "It's removed from your playlists until it's shared with you "
          'again.',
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
  }
  await attemptPlaylistChange(context, () async {
    await ref.read(playlistEditorProvider).leave(id, me);
    ref.read(pageStacksProvider.notifier).forget(PlaylistPlace(id));
  });
}

/// What can be done with a playlist where it is listed, without opening
/// it: playing it, queueing it, sharing and downloading it, and changing
/// it if it is the person's, or keeping a copy if it is shared with them.
List<MenuEntry> playlistMenu(
  BuildContext context,
  WidgetRef ref,
  Playlist playlist,
) {
  final online = ref.read(onlineProvider);
  final id = playlist.id;
  final place = PlaylistPlace(id);
  final name = playlist.name;
  final container = ProviderScope.containerOf(context, listen: false);
  final download = ref.read(downloadsProvider).playlist(id);
  return [
    MenuAction(
      'Play',
      () => playPlaylist(context, ref, place, name: name),
      icon: Icons.play_arrow_outlined,
    ),
    MenuAction(
      'Shuffle',
      () => playPlaylist(context, ref, place, name: name, shuffle: true),
      icon: Icons.shuffle,
    ),
    const MenuDivider(),
    ...queueEntries(
      context,
      ref,
      what: name,
      items: () => playlistSongs(container, place),
    ),
    radioMenuItem(context, ref, PlaylistSeed(id), title: name),
    const MenuDivider(),
    addToCollectionEntry(context, ref, (
      what: name,
      albumId: null,
      playlistId: id,
    )),
    shareLinkMenuItem(context, ref, ShareKind.playlist, id),
    ...pinEntries(context, ref, Pin(PinKind.playlist, id)),
    if (ref.read(downloadsAvailableProvider))
      if (download.isWanted)
        MenuAction(
          'Remove download',
          () => ref.read(downloadsProvider.notifier).removePlaylist(id),
          icon: Icons.file_download_off_outlined,
        )
      else
        MenuAction(
          'Download',
          () async {
            final acting = actingOf(context);
            try {
              await downloadPlaylist(
                acting,
                await container.read(playlistProvider(id).future),
              );
            } on ServerException catch (error) {
              sayRefusal(acting.messenger, error);
            }
          },
          icon: Icons.arrow_circle_down_outlined,
          enabled: online,
        ),
    const MenuDivider(),
    if (playlist.isOwner) ...[
      MenuAction(
        'Rename',
        () => renamePlaylist(context, ref, id, name),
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
        () => deletePlaylist(context, ref, id, name),
        icon: Icons.delete_outline,
        enabled: online,
      ),
    ] else ...[
      MenuAction(
        'Save a copy',
        () => copyPlaylist(context, ref, id, name),
        icon: Icons.copy_all_outlined,
        enabled: online,
      ),
      // One seen through a collection is not among theirs to remove.
      if (!playlist.throughCollection)
        MenuAction(
          'Remove',
          () => leavePlaylist(context, ref, id, name, ask: true),
          icon: Icons.visibility_off_outlined,
          enabled: online,
        ),
    ],
  ];
}

/// What can be done with the favorite songs where they are listed, without
/// opening them: playing and queueing them.
List<MenuEntry> favoritesMenu(BuildContext context, WidgetRef ref) {
  const place = FavoritesPlace();
  const name = 'Favorite songs';
  final container = ProviderScope.containerOf(context, listen: false);
  return [
    MenuAction(
      'Play',
      () => playPlaylist(context, ref, place, name: name),
      icon: Icons.play_arrow_outlined,
    ),
    MenuAction(
      'Shuffle',
      () => playPlaylist(context, ref, place, name: name, shuffle: true),
      icon: Icons.shuffle,
    ),
    const MenuDivider(),
    ...queueEntries(
      context,
      ref,
      what: 'favorite songs',
      items: () => playlistSongs(container, place),
    ),
    const MenuDivider(),
    ...pinEntries(context, ref, const Pin.favorites()),
  ];
}
