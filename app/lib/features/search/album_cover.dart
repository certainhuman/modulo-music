import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/search/album_preview_page.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/share/share_links.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/features/search/search.dart';
import 'package:modulo/widgets/actions_menu.dart';

/// What can be done with an album that may not be in the catalog, where it
/// is a cover: all the library's menu has, where it is in the library;
/// otherwise playing it, queueing it and adding it, and, where the catalog
/// has it, radio, playlists and a link. [catalogId] or [musicbrainzId] is
/// given.
List<MenuEntry> releaseMenu(
  BuildContext context,
  WidgetRef ref, {
  required String title,
  String? catalogId,
  String? musicbrainzId,
}) {
  final inLibrary =
      catalogId != null && ref.read(inLibraryProvider).contains(catalogId);
  if (inLibrary) {
    final album = ref
        .read(albumsProvider)
        .value
        ?.where((album) => album.id == catalogId)
        .firstOrNull;
    if (album != null) return albumMenu(context, ref, album);
  }
  final online = ref.read(onlineProvider);
  // One the catalog does not have plays only where the server can stream.
  final streams = online && ref.read(canStreamProvider);
  final container = ProviderScope.containerOf(context, listen: false);
  Future<void> add() async {
    final acting = actingOf(context);
    try {
      if (musicbrainzId != null) {
        await container
            .read(albumImportsProvider.notifier)
            .add(musicbrainzId, catalogId: catalogId);
      } else {
        await container.read(libraryEditorProvider).save(catalogId!);
      }
    } on ServerException catch (error) {
      sayRefusal(acting.messenger, error);
    }
  }

  final addEntry = [
    const MenuDivider(),
    if (!inLibrary)
      MenuAction(
        'Add to library',
        add,
        icon: Icons.add_circle_outline,
        enabled: online,
      ),
  ];
  if (catalogId != null) {
    Future<AlbumDetail> detail() =>
        container.read(albumProvider(catalogId).future);
    return [
      MenuAction(
        'Play',
        () => playCatalogAlbum(actingOf(context), catalogId, title: title),
        icon: Icons.play_arrow_outlined,
      ),
      MenuAction(
        'Shuffle',
        () => playCatalogAlbum(
          actingOf(context),
          catalogId,
          title: title,
          shuffle: true,
        ),
        icon: Icons.shuffle,
      ),
      const MenuDivider(),
      ...queueEntries(
        context,
        ref,
        what: title,
        items: () async => albumItems(await detail()),
      ),
      radioMenuItem(context, ref, AlbumSeed(catalogId), title: title),
      const MenuDivider(),
      addToPlaylistEntry(context, ref, (
        what: title,
        trackIds: () async => [
          for (final entry in (await detail()).tracks) entry.track.id,
        ],
      )),
      shareLinkMenuItem(context, ref, ShareKind.album, catalogId),
      ...addEntry,
    ];
  }
  final id = musicbrainzId!;
  return [
    MenuAction(
      'Play',
      () => playReleaseGroup(actingOf(context), id, title: title),
      icon: Icons.play_arrow_outlined,
      enabled: streams,
    ),
    const MenuDivider(),
    ...queueEntries(
      context,
      ref,
      what: title,
      items: () async => PlaybackController.previewItems(
        await container.read(albumPreviewProvider(id).future),
      ),
      enabled: streams,
    ),
    ...addEntry,
  ];
}

/// An album that may not be in the catalog, to pick up, its songs fetched
/// when it is dropped as its play button would play them: as the catalog
/// has it, if it has it, or else as adding it would bring it in, which
/// streams, so only while the server can. [catalogId] or [musicbrainzId]
/// is given, as for [releaseMenu].
Playable? releasePlayable(
  BuildContext context,
  WidgetRef ref, {
  required String title,
  String? catalogId,
  String? musicbrainzId,
}) {
  final container = ProviderScope.containerOf(context, listen: false);
  if (catalogId != null) {
    return Playable.catalogAlbum(container, catalogId, title: title);
  }
  if (musicbrainzId == null || !ref.watch(canStreamProvider)) return null;
  return Playable(
    title: title,
    items: () => releaseGroupItems(container, musicbrainzId),
    art: ArtSource.releaseGroup(musicbrainzId),
  );
}

/// An album that may not be in the catalog, as a cover: one of an artist's
/// releases, one suggested, one found. Marked if it is in the library, it
/// opens as the library has it or as adding it would bring it in. Its play
/// button plays it either way: one not in the catalog streams, so only
/// while it can.
class AlbumCover extends ConsumerWidget {
  const AlbumCover({
    super.key,
    required this.title,
    this.detail = '',
    this.musicbrainzId,
    this.catalogId,
    this.titleLines = 1,
  });

  final String title;

  /// Under the title: who it is by, when it came out, what kind it is.
  final String detail;

  /// Its MusicBrainz release group, where MusicBrainz knows it.
  final String? musicbrainzId;

  /// Its ID in the catalog, if it was there when it was listed.
  final String? catalogId;

  final int titleLines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final musicbrainzId = this.musicbrainzId;
    // Added since it was listed, perhaps from here.
    final catalogId = musicbrainzId == null
        ? this.catalogId
        : catalogIdOf(ref, musicbrainzId, this.catalogId);
    final canStream = ref.watch(canStreamProvider);
    // Without the server, only what is on this device can be played: the
    // rest is grayed out, and one not in the catalog has nothing to show.
    final playable = ref.watch(playableNowProvider);
    final here = catalogId == null
        ? playable.server
        : playable.album(catalogId);
    return CoverTile(
      art: switch ((musicbrainzId, catalogId)) {
        (final id?, _) => ArtSource.releaseGroup(id),
        (null, final id?) => ArtSource.album(id),
        _ => null,
      },
      drag: releasePlayable(
        context,
        ref,
        title: title,
        catalogId: catalogId,
        musicbrainzId: musicbrainzId,
      ),
      title: title,
      titleLines: titleLines,
      detail: detail,
      dimmed: !here,
      badge: !here
          ? notHereBadge(downloads: ref.watch(downloadsAvailableProvider))
          : catalogId != null &&
                ref.watch(inLibraryProvider).contains(catalogId)
          ? inLibraryBadge
          : null,
      onPlay: switch ((catalogId, musicbrainzId)) {
        _ when !here => null,
        (final id?, _) => () => playCatalogAlbum(
          actingOf(context),
          id,
          title: title,
        ),
        (null, final id?) when canStream => () => playReleaseGroup(
          actingOf(context),
          id,
          title: title,
        ),
        _ => null,
      },
      menu: catalogId == null && musicbrainzId == null
          ? null
          : (context) => releaseMenu(
              context,
              ref,
              title: title,
              catalogId: catalogId,
              musicbrainzId: musicbrainzId,
            ),
      menuTooltip: 'Album options',
      onTap: catalogId == null && (musicbrainzId == null || !here)
          ? null
          : () => openPlace(
              ref,
              AlbumPlace(catalogId: catalogId, musicbrainzId: musicbrainzId),
            ),
    );
  }
}
