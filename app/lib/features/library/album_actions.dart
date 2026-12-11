import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/widgets/toasts.dart';
import 'package:modulo/features/share/share_links.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/collections/add_to_collection.dart';
import 'package:modulo/shell/sidebar_pins.dart';

/// What can be done with an album in the library, as a menu's entries:
/// playing it, shuffled or not, saving it on the device, going to its
/// artists, and taking it out of the library.
List<MenuEntry> albumMenu(BuildContext context, WidgetRef ref, Album album) {
  final online = ref.read(onlineProvider);
  final download = ref.read(downloadsProvider).album(album.id);
  final artists = [for (final credit in album.artists) ?ArtistPlace.of(credit)];
  final container = ProviderScope.containerOf(context, listen: false);
  return [
    MenuAction(
      'Play',
      () => playAlbum(context, ref, album),
      icon: Icons.play_arrow_outlined,
    ),
    MenuAction(
      'Shuffle',
      () => playAlbum(context, ref, album, shuffle: true),
      icon: Icons.shuffle,
    ),
    const MenuDivider(),
    MenuAction(
      'Play next',
      () => queueAlbum(context, ref, album, next: true),
      icon: playNextIcon,
    ),
    MenuAction(
      'Add to queue',
      () => queueAlbum(context, ref, album, next: false),
      icon: addToQueueIcon,
    ),
    radioMenuItem(context, ref, AlbumSeed(album.id), title: album.title),
    const MenuDivider(),
    addToPlaylistEntry(context, ref, (
      what: album.title,
      trackIds: () async => [
        for (final entry in (await container.read(
          albumProvider(album.id).future,
        )).tracks)
          entry.track.id,
      ],
    )),
    addToCollectionEntry(context, ref, (
      what: album.title,
      albumId: album.id,
      playlistId: null,
    )),
    shareLinkMenuItem(context, ref, ShareKind.album, album.id),
    ...pinEntries(context, ref, Pin(PinKind.album, album.id)),
    if (ref.read(downloadsAvailableProvider))
      if (download.isWanted)
        MenuAction(
          'Remove download',
          () => ref.read(downloadsProvider.notifier).removeAlbum(album.id),
          icon: Icons.file_download_off_outlined,
        )
      else
        MenuAction(
          'Download',
          () => _download(context, ref, album),
          icon: Icons.arrow_circle_down_outlined,
          enabled: online,
        ),
    const MenuDivider(),
    for (final artist in artists)
      MenuAction(
        artists.length == 1 ? 'Go to artist' : 'Go to ${artist.name}',
        () => openPlace(ref, artist),
        icon: Icons.person_outline,
      ),
    const MenuDivider(),
    refreshMenuItem(context, ref, album),
    // Without the server, sent once it is back.
    MenuAction(
      'Remove from library',
      () => removeFromLibrary(context, ref, album),
      icon: Icons.remove_circle_outline,
    ),
  ];
}

/// The menu entry that refreshes [album]: see [refreshAlbum].
MenuAction refreshMenuItem(BuildContext context, WidgetRef ref, Album album) =>
    MenuAction(
      'Refresh',
      () => refreshAlbum(context, ref, album),
      icon: Icons.refresh,
      // Reading it again is the server's doing.
      enabled: ref.read(onlineProvider),
    );

/// Has the server read [album] again from wherever it came from, and says
/// what changed. Its page, the lists it is in, and its cover show it at
/// once; a cover kept on the device for offline play is kept afresh.
Future<void> refreshAlbum(
  BuildContext context,
  WidgetRef ref,
  Album album,
) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String message) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  say('Refreshing "${album.title}"…');
  final RefreshedAlbum refreshed;
  try {
    refreshed = await ref.read(serverApiProvider).refreshAlbum(album.id);
  } on ServerException catch (error) {
    say('Could not refresh "${album.title}". ${error.message}');
    return;
  }
  await ref.read(libraryRepositoryProvider).songsChanged();
  ref
    ..invalidate(albumProvider(album.id))
    ..invalidate(albumsProvider)
    ..invalidate(songsProvider)
    ..invalidate(songPagesProvider);
  final cover = ArtSource.album(album.id);
  final art = ref.read(artCacheProvider)..forget(cover);
  if (ref.read(downloadsProvider).album(album.id).isWanted) {
    unawaited(art.keep(cover, 500));
  }
  say(refreshed.describe(refreshed.album.album.title));
}

/// Plays the album from its start, or shuffled, and says so if none of it
/// can be played.
Future<void> playAlbum(
  BuildContext context,
  WidgetRef ref,
  Album album, {
  bool shuffle = false,
}) => playCatalogAlbum(
  actingOf(context),
  album.id,
  title: album.title,
  shuffle: shuffle,
);

/// [playAlbum] for an album of the catalog known by its ID and [title], as
/// one of an artist's releases is.
Future<void> playCatalogAlbum(
  Acting acting,
  String albumId, {
  required String title,
  bool shuffle = false,
}) async {
  final AlbumDetail detail;
  try {
    detail = await acting.container.read(albumProvider(albumId).future);
  } on ServerException catch (error) {
    acting.messenger.showSnackBar(SnackBar(content: Text(error.message)));
    return;
  }
  final played = await acting.container
      .read(playbackProvider.notifier)
      .playWholeAlbum(detail, shuffle: shuffle);
  if (!played) {
    acting.messenger.showSnackBar(
      SnackBar(content: Text('Nothing on "$title" can be played now.')),
    );
  }
}

/// Puts the album's tracks into the queue: next, or at the end.
Future<void> queueAlbum(
  BuildContext context,
  WidgetRef ref,
  Album album, {
  required bool next,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String message) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  final AlbumDetail detail;
  try {
    detail = await ref.read(albumProvider(album.id).future);
  } on ServerException catch (error) {
    say(error.message);
    return;
  }
  await ref
      .read(playbackProvider.notifier)
      .enqueueAndSay(
        albumItems(detail),
        next: next,
        what: album.title,
        say: say,
      );
}

/// The album's tracks, as the queue holds them.
List<QueueItem> albumItems(AlbumDetail album) =>
    PlaybackController.albumItems(album);

Future<void> _download(BuildContext context, WidgetRef ref, Album album) async {
  final messenger = ScaffoldMessenger.of(context);
  final AlbumDetail detail;
  try {
    detail = await ref.read(albumProvider(album.id).future);
  } on ServerException catch (error) {
    sayRefusal(messenger, error);
    return;
  }
  if (context.mounted) await downloadAlbum(actingOf(context), detail);
}

/// Puts the album in the library if it is not there yet, and says why not
/// if the server refuses. What is downloaded, or kept or bettered on the
/// server, is in the library, so the server keeps it too (see
/// docs/persistence.md). Without the server, it is put there once the
/// server is back, and counts as there meanwhile. Returns whether it is
/// there.
Future<bool> keepInLibrary(Acting acting, Album album) async {
  final container = acting.container;
  if (container.read(inLibraryProvider).contains(album.id)) return true;
  try {
    await container.read(libraryEditorProvider).saveAlbum(album);
    return true;
  } on ServerException catch (error) {
    sayRefusal(acting.messenger, error);
    return false;
  }
}

/// Downloads the album to this device, putting it in the library first.
/// The server is asked to get audio for the tracks it has none for yet,
/// and each is downloaded as it arrives.
Future<void> downloadAlbum(Acting acting, AlbumDetail album) async {
  if (!await keepInLibrary(acting, album.album)) return;
  final container = acting.container;
  final downloads = container.read(downloadsProvider.notifier);
  await downloads.keepAlbum(album);
  if (album.tracks.every((entry) => entry.track.isPlayable)) return;
  try {
    await container.read(serverApiProvider).requestAlbumFetch(album.album.id);
  } on ServerException catch (error) {
    sayRefusal(acting.messenger, error);
    return;
  }
  container.invalidate(albumFetchProvider(album.album.id));
  downloads.followFetch(albumId: album.album.id);
}

/// Has the server keep copies of the album's tracks that stream, or get
/// audio for those without any where it cannot stream, putting it in the
/// library first.
Future<void> keepAlbumOnServer(Acting acting, Album album) async {
  if (!await keepInLibrary(acting, album)) return;
  try {
    await acting.container.read(serverApiProvider).requestAlbumFetch(album.id);
  } on ServerException catch (error) {
    sayRefusal(acting.messenger, error);
    return;
  }
  acting.container.invalidate(albumFetchProvider(album.id));
}

/// Takes the album out of the library, and its download off this device,
/// with a moment to change one's mind.
Future<void> removeFromLibrary(
  BuildContext context,
  WidgetRef ref,
  Album album,
) async {
  // What was pressed may go with the album, as its tile does.
  final acting = actingOf(context);
  final editor = ref.read(libraryEditorProvider);
  final bool hadDownload;
  try {
    hadDownload = await editor.removeAlbum(album);
  } on ServerException catch (error) {
    acting.messenger.showSnackBar(
      SnackBar(
        content: Text('Could not remove "${album.title}". ${error.message}'),
      ),
    );
    return;
  }
  sayRemoved(
    acting,
    album.id,
    hadDownload
        ? 'Removed "${album.title}" from your library and this device.'
        : 'Removed "${album.title}" from your library.',
    undo: () => editor.saveAlbum(album),
  );
}

/// Says that the album [albumId] was taken out of the library, with a way
/// to [undo] that. Put back by any other way meanwhile, as by adding it
/// again from its page, there is nothing to undo, and the toast goes.
void sayRemoved(
  Acting acting,
  String albumId,
  String message, {
  required Future<void> Function() undo,
}) {
  final (:container, :messenger) = acting;
  // Whether the toast has come up yet, behind one going; and whether it
  // is to go again as soon as it does.
  var shown = false;
  var back = false;
  late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> toast;
  // Only the toast on screen can be closed.
  void close() => shown ? toast.close() : back = true;
  toast = (messenger..hideCurrentSnackBar()).showSnackBar(
    actionToast(
      message,
      label: 'Undo',
      onPressed: () async {
        try {
          await undo();
        } on ServerException catch (error) {
          sayRefusal(messenger, error);
        }
      },
      onVisible: () {
        shown = true;
        if (back) toast.close();
      },
    ),
  );
  final inLibrary = container.listen<bool>(
    inLibraryProvider.select((ids) => ids.contains(albumId)),
    (_, inLibrary) {
      if (inLibrary) close();
    },
  );
  toast.closed.whenComplete(inLibrary.close);
}
