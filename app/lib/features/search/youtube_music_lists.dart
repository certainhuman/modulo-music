import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/drag_shelf.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/playlist_actions.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/search/found_tracks.dart';
import 'package:modulo/features/search/from_links.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/widgets/art_flight.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/widgets/toasts.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/features/search/album_cover.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/features/library/favorite_button.dart';

/// Where adding an album or saving a playlist from YouTube Music has got
/// to.
sealed class LinkAdd {
  const LinkAdd();
}

class LinkAdding extends LinkAdd {
  const LinkAdding();
}

/// An album added to the library.
class AlbumAdded extends LinkAdd {
  const AlbumAdded(this.albumId);

  final String albumId;
}

/// A playlist saved as one of the person's own.
class PlaylistSaved extends LinkAdd {
  const PlaylistSaved(this.playlistId);

  final String playlistId;
}

/// What became of albums and playlists from YouTube Music added or saved
/// here, by their link, so that their rows and pages say so, and a
/// playlist is not saved twice by a second tap.
class LinkAdds extends Notifier<Map<String, LinkAdd>> {
  @override
  Map<String, LinkAdd> build() {
    ref.watch(serverApiProvider);
    return const {};
  }

  void set(String link, LinkAdd? add) {
    final adds = {...state};
    if (add == null) {
      adds.remove(link);
    } else {
      adds[link] = add;
    }
    state = adds;
  }
}

final linkAddsProvider = NotifierProvider<LinkAdds, Map<String, LinkAdd>>(
  LinkAdds.new,
);

/// Adds the album at [link] to the library, the audio fetched from YouTube
/// itself, and says so, with a way to open it.
Future<void> addAlbumFromLink(
  BuildContext context,
  WidgetRef ref, {
  required String link,
  required String title,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final adds = ref.read(linkAddsProvider.notifier);
  final found = ref.read(foundTracksProvider.notifier);
  final editor = ref.read(libraryEditorProvider);
  final api = ref.read(serverApiProvider);
  adds.set(link, const LinkAdding());
  try {
    final added = await api.addLink(link);
    found.learnAdded(added);
    editor.added(added.albumId);
    adds.set(link, AlbumAdded(added.albumId));
    sayAdded(messenger, ref, title, added.albumId);
  } on ServerException catch (error) {
    adds.set(link, null);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('Could not add "$title". ${error.message}')),
      );
  }
}

/// Saves the playlist at [link] as one of the person's own, its songs each
/// brought in as itself, and says so, with a way to open it.
Future<void> savePlaylistFromLink(
  BuildContext context,
  WidgetRef ref, {
  required String link,
  required String title,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final adds = ref.read(linkAddsProvider.notifier);
  final found = ref.read(foundTracksProvider.notifier);
  final playlists = ref.read(playlistEditorProvider);
  adds.set(link, const LinkAdding());
  try {
    final saved = await playlists.saveFromLink(link);
    found.learnSongs(saved.tracks, saved.sources);
    final playlist = saved.playlist!;
    adds.set(link, PlaylistSaved(playlist.id));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        actionToast(
          'Saved "${playlist.name}" to your playlists',
          label: 'Open',
          onPressed: () => openInLibrary(ref, PlaylistPlace(playlist.id)),
        ),
      );
  } on ServerException catch (error) {
    adds.set(link, null);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('Could not save "$title". ${error.message}')),
      );
  }
}

/// Plays what the page at [place] has on it, from its song [startAt]. Each
/// song stands for itself in the queue until it plays, when the server adds
/// it as a song on its own: nothing of the page comes into the catalog that
/// is not played, nor into the library (see docs/persistence.md).
Future<void> playFromLink(
  BuildContext context,
  WidgetRef ref,
  LinkPlace place,
  LinkPreview preview, {
  int startAt = 0,
  bool shuffle = false,
}) async {
  if (preview.tracks.isEmpty) return;
  final items = linkItems(place, preview);
  if (shuffle) {
    items.shuffle();
    startAt = 0;
  }
  await ref
      .read(playbackProvider.notifier)
      .playList(items, startAt: startAt.clamp(0, items.length - 1));
}

/// The songs of the page at [place], as the queue holds them: see
/// [playFromLink].
List<QueueItem> linkItems(LinkPlace place, LinkPreview preview) => [
  for (final song in preview.tracks)
    QueueItem.fromLink(preview, song, playedFrom: playedFromTag(place)),
];

/// Albums YouTube Music has that MusicBrainz did not find, under the
/// MusicBrainz albums of a search.
class YoutubeMusicAlbumsSection extends StatelessWidget {
  const YoutubeMusicAlbumsSection({super.key, required this.albums});

  final List<YoutubeMusicAlbum> albums;

  @override
  Widget build(BuildContext context) {
    if (albums.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('From YouTube Music'),
        for (final album in albums) YoutubeMusicAlbumTile(album: album),
      ],
    );
  }
}

/// The place an album from YouTube Music opens.
LinkPlace albumPlace(YoutubeMusicAlbum album) => LinkPlace(
  link: album.link,
  title: album.title,
  artist: album.artist,
  picture: album.picture,
  year: album.year,
  kind: album.kind,
);

/// The place a playlist from YouTube Music opens.
LinkPlace playlistPlace(YoutubeMusicPlaylist playlist) => LinkPlace(
  link: playlist.link,
  title: playlist.title,
  artist: playlist.owner,
  picture: playlist.picture,
  kind: 'Playlist',
  isPlaylist: true,
);

/// An album from YouTube Music: tapped, its songs; its "+" adds it to the
/// library.
class YoutubeMusicAlbumTile extends ConsumerWidget {
  const YoutubeMusicAlbumTile({super.key, required this.album});

  final YoutubeMusicAlbum album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final picture = album.picture;
    final row = ListTile(
      leading: ArtTakeoff(
        size: 52,
        picture: (size, standIn) => ArtImage(
          source: picture == null ? null : ArtSource.remote(picture),
          size: size,
          standIn: standIn,
        ),
      ),
      title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [album.artist, ?album.year, album.kind].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: _AddAlbum(link: album.link, title: album.title),
      onTap: () {
        ArtTakeoff.from(context);
        openPlace(ref, albumPlace(album));
      },
    );
    return switch (youtubeMusicAlbumPlayable(context, ref, album)) {
      final playable? => PlayableDrag(playable: playable, child: row),
      null => row,
    };
  }
}

/// Plays an album from YouTube Music from its start: as the catalog has it,
/// if it has it as [albumId], or else as its page does, each song streamed.
/// Says why not if it cannot.
Future<void> playYoutubeMusicAlbum(
  Acting acting,
  YoutubeMusicAlbum album, {
  String? albumId,
}) async {
  if (albumId != null) {
    return playCatalogAlbum(acting, albumId, title: album.title);
  }
  final container = acting.container;
  void say(String message) => acting.messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  try {
    final preview = await container
        .read(serverApiProvider)
        .previewLink(album.link);
    if (preview.tracks.isEmpty) {
      say('Nothing on "${album.title}" can be played now.');
    } else {
      await container
          .read(playbackProvider.notifier)
          .playList(linkItems(albumPlace(album), preview), startAt: 0);
    }
  } on ServerException catch (error) {
    say('Could not play "${album.title}". ${error.message}');
  }
}

/// An album from YouTube Music, to pick up, its songs fetched when it is
/// dropped as [playYoutubeMusicAlbum] plays them: as the catalog has it, if
/// it has it by now, or else as its page does, which streams, so only while
/// the server can.
Playable? youtubeMusicAlbumPlayable(
  BuildContext context,
  WidgetRef ref,
  YoutubeMusicAlbum album,
) {
  final container = ProviderScope.containerOf(context, listen: false);
  final added = ref.watch(
    linkAddsProvider.select(
      (adds) => switch (adds[album.link]) {
        AlbumAdded(:final albumId) => albumId,
        _ => null,
      },
    ),
  );
  if (added ?? album.catalogId case final albumId?) {
    return Playable.catalogAlbum(container, albumId, title: album.title);
  }
  if (!ref.watch(onlineProvider) || !ref.watch(canStreamProvider)) return null;
  final picture = album.picture;
  return Playable(
    title: album.title,
    items: () async => linkItems(
      albumPlace(album),
      await container.read(serverApiProvider).previewLink(album.link),
    ),
    art: picture == null ? null : ArtSource.remote(picture),
  );
}

/// An album from YouTube Music, as a cover on a shelf. One the catalog has
/// already opens as the catalog has it. On an artist's page its play button
/// plays it, as their releases from MusicBrainz do.
class YoutubeMusicAlbumCover extends ConsumerWidget {
  const YoutubeMusicAlbumCover({
    super.key,
    required this.album,
    this.onArtistsPage = false,
    this.titleLines = 1,
  });

  final YoutubeMusicAlbum album;

  /// On the artist's own page, as their releases from MusicBrainz are: the
  /// year, and what kind it is unless an album, rather than whose.
  final bool onArtistsPage;
  final int titleLines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final picture = album.picture;
    final catalogId = album.catalogId;
    final added = ref.watch(
      linkAddsProvider.select(
        (adds) => switch (adds[album.link]) {
          AlbumAdded(:final albumId) => albumId,
          _ => null,
        },
      ),
    );
    final inLibrary =
        catalogId != null && ref.watch(inLibraryProvider).contains(catalogId);
    final albumId = added ?? catalogId;
    final canPlay =
        onArtistsPage &&
        (albumId != null ||
            (ref.watch(onlineProvider) && ref.watch(canStreamProvider)));
    return CoverTile(
      art: picture == null ? null : ArtSource.remote(picture),
      drag: youtubeMusicAlbumPlayable(context, ref, album),
      title: album.title,
      titleLines: titleLines,
      detail: [
        ?album.year,
        if (!onArtistsPage)
          album.artist
        else if (album.kind != 'Album')
          album.kind,
      ].join(' · '),
      badge: added != null || inLibrary ? inLibraryBadge : null,
      // As the catalog has it, once it is there; until then, playing it
      // where the server streams, and adding it.
      menu: (context) => albumId != null
          ? releaseMenu(context, ref, title: album.title, catalogId: albumId)
          : [
              MenuAction(
                'Play',
                () => playYoutubeMusicAlbum(actingOf(context), album),
                icon: Icons.play_arrow_outlined,
                enabled:
                    ref.read(onlineProvider) && ref.read(canStreamProvider),
              ),
              const MenuDivider(),
              MenuAction(
                'Add to library',
                () => addAlbumFromLink(
                  context,
                  ref,
                  link: album.link,
                  title: album.title,
                ),
                icon: Icons.add_circle_outline,
                enabled: ref.read(onlineProvider),
              ),
            ],
      menuTooltip: 'Album options',
      onPlay: canPlay
          ? () => playYoutubeMusicAlbum(
              actingOf(context),
              album,
              albumId: albumId,
            )
          : null,
      onTap: () => openPlace(
        ref,
        catalogId == null
            ? albumPlace(album)
            : AlbumPlace(catalogId: catalogId),
      ),
    );
  }
}

/// A playlist from YouTube Music: tapped, its songs; its button saves it
/// as one of the person's playlists.
class YoutubeMusicPlaylistTile extends ConsumerWidget {
  const YoutubeMusicPlaylistTile({super.key, required this.playlist});

  final YoutubeMusicPlaylist playlist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final picture = playlist.picture;
    return ListTile(
      leading: ArtTakeoff(
        size: 52,
        picture: (size, standIn) => ArtImage(
          source: picture == null ? null : ArtSource.remote(picture),
          size: size,
          icon: Icons.queue_music,
          standIn: standIn,
        ),
      ),
      title: Text(playlist.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        playlistDetails(playlist),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: _SavePlaylist(link: playlist.link, title: playlist.title),
      onTap: () {
        ArtTakeoff.from(context);
        openPlace(ref, playlistPlace(playlist));
      },
    );
  }
}

/// Who made a playlist, and how many songs it has or plays it has had.
String playlistDetails(YoutubeMusicPlaylist playlist) => [
  playlist.owner,
  if (playlist.songs case final songs?) songs == 1 ? '1 song' : '$songs songs',
  if (playlist.views case final views?)
    views == 1 ? '1 play' : '${formatCount(views)} plays',
].where((part) => part.isNotEmpty).join(' · ');

/// A count as YouTube writes it: 950, 1.3K, 36K, 2.1M.
String formatCount(int count) {
  String scaled(double value, String unit) {
    final text = value >= 10
        ? value.round().toString()
        : value.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '');
    return '$text$unit';
  }

  if (count >= 1000000) return scaled(count / 1000000, 'M');
  if (count >= 1000) return scaled(count / 1000, 'K');
  return '$count';
}

/// The button at the end of an album from YouTube Music: adds it, shows
/// that going on, and once it is in the library opens it.
class _AddAlbum extends ConsumerWidget {
  const _AddAlbum({required this.link, required this.title});

  final String link;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final add = ref.watch(linkAddsProvider.select((adds) => adds[link]));
    switch (add) {
      case LinkAdding():
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SmallSpinner(size: 24, label: 'Adding $title'),
        );
      case AlbumAdded(:final albumId):
        return IconButton(
          tooltip: 'Open "$title"',
          onPressed: () => openInLibrary(ref, AlbumPlace(catalogId: albumId)),
          icon: Icon(
            Icons.check_circle,
            color: ModuloColors.of(context).accent,
          ),
        );
      case PlaylistSaved() || null:
        return IconButton(
          tooltip: 'Add "$title" to your library',
          onPressed: () =>
              addAlbumFromLink(context, ref, link: link, title: title),
          icon: const Icon(Icons.add_circle_outline),
        );
    }
  }
}

/// The button at the end of a playlist from YouTube Music: saves it as one
/// of the person's playlists, and once saved opens it.
class _SavePlaylist extends ConsumerWidget {
  const _SavePlaylist({required this.link, required this.title});

  final String link;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final add = ref.watch(linkAddsProvider.select((adds) => adds[link]));
    switch (add) {
      case LinkAdding():
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SmallSpinner(size: 24, label: 'Saving $title'),
        );
      case PlaylistSaved(:final playlistId):
        return IconButton(
          tooltip: 'Open "$title"',
          onPressed: () => openInLibrary(ref, PlaylistPlace(playlistId)),
          icon: Icon(
            Icons.check_circle,
            color: ModuloColors.of(context).accent,
          ),
        );
      case AlbumAdded() || null:
        return IconButton(
          tooltip: 'Save "$title" to your playlists',
          onPressed: () =>
              savePlaylistFromLink(context, ref, link: link, title: title),
          icon: const Icon(Icons.playlist_add),
        );
    }
  }
}

/// An album or playlist from YouTube Music, not in the library: its songs,
/// as the server reads them from its page, which play by streaming, and a
/// button to add the album or save the playlist.
class LinkPreviewPage extends ConsumerWidget {
  const LinkPreviewPage({super.key, required this.place});

  final LinkPlace place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preview = ref.watch(linkPreviewProvider(place.link));
    final picture = place.picture ?? preview.value?.picture;
    final art = CoverArt(picture == null ? null : ArtSource.remote(picture));
    Widget filling(Widget child) =>
        SliverFillRemaining(hasScrollBody: false, child: child);
    return CollectionPage(
      art: art,
      title: place.title,
      slivers: [
        SliverToBoxAdapter(
          child: _Header(place: place, art: art, preview: preview.value),
        ),
        if (!ref.watch(onlineProvider) && !preview.hasValue)
          filling(
            EmptyState(
              icon: Icons.cloud_off,
              title: place.isPlaylist
                  ? 'This playlist needs the server'
                  : 'This album needs the server',
              message: 'YouTube Music loads through the server.',
            ),
          )
        else
          ...preview.when(
            loading: () => [
              SliverToBoxAdapter(
                child: SkeletonRows(
                  leading: place.isPlaylist
                      ? SkeletonLeading.cover
                      : SkeletonLeading.number,
                ),
              ),
            ],
            error: (error, _) => [
              filling(
                ErrorState(
                  message: switch (error) {
                    ServerException(:final message) => message,
                    _ => '$error',
                  },
                  onRetry: () =>
                      ref.invalidate(linkPreviewProvider(place.link)),
                ),
              ),
            ],
            data: (preview) => [
              const SliverToBoxAdapter(child: TrackListHeader()),
              SliverList.builder(
                itemCount: preview.tracks.length,
                itemBuilder: (context, index) => _LinkTrackTile(
                  place: place,
                  preview: preview,
                  index: index,
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 32)),
            ],
          ),
      ],
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.place, required this.art, this.preview});

  final LinkPlace place;
  final CollectionArt art;

  /// `null` while it is loading or failed to load.
  final LinkPreview? preview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preview = this.preview;
    final length = preview?.tracks.fold<Duration>(
      Duration.zero,
      (total, track) => total + (track.duration ?? Duration.zero),
    );
    final online = ref.watch(onlineProvider);
    final canPlay =
        online &&
        ref.watch(canStreamProvider) &&
        (preview?.tracks.isNotEmpty ?? false);
    final added = ref.watch(
      linkAddsProvider.select((adds) => adds[place.link]),
    );
    final adding = added is LinkAdding;
    final downloads = ref.read(downloadsProvider.notifier);
    final download = ref.watch(
      downloadsProvider.select(
        (state) => switch (added) {
          AlbumAdded(:final albumId) => state.album(albumId),
          PlaylistSaved(:final playlistId) => state.playlist(playlistId),
          _ => null,
        },
      ),
    );
    return CollectionHeader(
      art: art,
      title: place.title,
      eyebrow: '${place.kind} · YouTube Music',
      credits: [
        if (place.artist ?? preview?.artist case final by? when by.isNotEmpty)
          LinkPart(place.isPlaylist ? 'By $by' : by),
      ],
      details: [
        if (!place.isPlaylist) ?(place.year ?? preview?.year),
        if (preview != null) songsAndLength(preview.tracks.length, length),
      ],
      actions: [
        if (preview != null)
          ...listActions(
            play: ListPlayButton(
              name: place.title,
              isOurs: (item) => isPlayedFrom(item, place),
              onPlay: canPlay
                  ? () => playFromLink(context, ref, place, preview)
                  : null,
            ),
            onShuffle: canPlay
                ? () =>
                      playFromLink(context, ref, place, preview, shuffle: true)
                : null,
            save: SaveButton(
              saved: added is AlbumAdded || added is PlaylistSaved,
              busy: adding,
              tooltip: switch (added) {
                AlbumAdded() => 'Remove from your library',
                PlaylistSaved() => 'Delete the saved playlist',
                _ when place.isPlaylist => 'Save as playlist',
                _ => 'Add to your library',
              },
              onPressed: !online
                  ? null
                  : switch (added) {
                      AlbumAdded(:final albumId) => () => _unsaveAlbum(
                        actingOf(context),
                        albumId,
                      ),
                      PlaylistSaved(:final playlistId) => () => _deletePlaylist(
                        context,
                        ref,
                        playlistId,
                      ),
                      _ => () => _save(context, ref),
                    },
            ),
            download: DownloadButton(
              status:
                  download ??
                  const AlbumDownload(
                    wanted: 0,
                    saved: 0,
                    inProgress: false,
                    failed: false,
                  ),
              noun: place.isPlaylist ? 'playlist' : 'album',
              onDownload: online && !adding
                  ? () => _saveThen(
                      context,
                      ref,
                      album: downloadAlbum,
                      playlist: downloadPlaylist,
                    )
                  : null,
              onRemove: () => switch (added) {
                AlbumAdded(:final albumId) => downloads.removeAlbum(albumId),
                PlaylistSaved(:final playlistId) => downloads.removePlaylist(
                  playlistId,
                ),
                _ => null,
              },
            ),
            menu: ListMenuButton(
              tooltip: place.isPlaylist ? 'Playlist options' : 'Album options',
              items: (context) => [
                ...queueEntries(
                  context,
                  ref,
                  what: place.title,
                  items: () => linkItems(place, preview),
                ),
                const MenuDivider(),
                // Keeping its audio and bettering it keep it, so they save
                // it first.
                keepOnServerEntry(
                  ref,
                  enabled: online && !adding,
                  keep: () => _saveThen(
                    context,
                    ref,
                    album: (acting, album) =>
                        keepAlbumOnServer(acting, album.album),
                    playlist: (acting, playlist) =>
                        keepPlaylistOnServer(acting, playlist.playlist.id),
                  ),
                ),
                if (!place.isPlaylist)
                  MenuAction(
                    'Find better audio',
                    () => _saveThen(context, ref, album: upgradeAlbum),
                    icon: Icons.auto_awesome_outlined,
                    enabled: online && !adding,
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// Adds the album to the library, or saves the playlist as one of the
  /// person's own, as its plus does.
  Future<void> _save(BuildContext context, WidgetRef ref) => place.isPlaylist
      ? savePlaylistFromLink(context, ref, link: place.link, title: place.title)
      : addAlbumFromLink(context, ref, link: place.link, title: place.title);

  /// Saves it if it is not yet, then does [album] with the album as the
  /// library has it, or [playlist] with the playlist as saved.
  Future<void> _saveThen(
    BuildContext context,
    WidgetRef ref, {
    Future<void> Function(Acting acting, AlbumDetail album)? album,
    Future<void> Function(Acting acting, PlaylistDetail playlist)? playlist,
  }) async {
    final acting = actingOf(context);
    final container = acting.container;
    if (container.read(linkAddsProvider)[place.link] == null) {
      await _save(context, ref);
    }
    try {
      switch (container.read(linkAddsProvider)[place.link]) {
        case AlbumAdded(:final albumId) when album != null:
          await album(
            acting,
            await container.read(albumProvider(albumId).future),
          );
        case PlaylistSaved(:final playlistId) when playlist != null:
          await playlist(
            acting,
            await container.read(playlistProvider(playlistId).future),
          );
        default:
      }
    } on ServerException catch (error) {
      sayRefusal(acting.messenger, error);
    }
  }

  /// Takes the album added from here out of the library again, with a
  /// moment to change one's mind.
  Future<void> _unsaveAlbum(Acting acting, String albumId) async {
    final (:container, :messenger) = acting;
    final editor = container.read(libraryEditorProvider);
    final adds = container.read(linkAddsProvider.notifier);
    try {
      await editor.remove(albumId);
    } on ServerException catch (error) {
      sayRefusal(messenger, error);
      return;
    }
    adds.set(place.link, null);
    sayRemoved(
      acting,
      albumId,
      'Removed "${place.title}" from your library.',
      undo: () async {
        await editor.save(albumId);
        adds.set(place.link, AlbumAdded(albumId));
      },
    );
  }

  /// Deletes the playlist saved from here, once the person is sure.
  Future<void> _deletePlaylist(
    BuildContext context,
    WidgetRef ref,
    String playlistId,
  ) async {
    final acting = actingOf(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "${place.title}"?'),
        content: const Text(
          "The saved playlist is deleted. This can't be undone.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await acting.container.read(playlistEditorProvider).delete(playlistId);
      acting.container.read(linkAddsProvider.notifier).set(place.link, null);
    } on ServerException catch (error) {
      sayRefusal(acting.messenger, error);
    }
  }
}

class _LinkTrackTile extends ConsumerStatefulWidget {
  const _LinkTrackTile({
    required this.place,
    required this.preview,
    required this.index,
  });

  final LinkPlace place;
  final LinkPreview preview;
  final int index;

  @override
  ConsumerState<_LinkTrackTile> createState() => _LinkTrackTileState();
}

class _LinkTrackTileState extends ConsumerState<_LinkTrackTile> {
  bool _starting = false;

  LinkTrack get _track => widget.preview.tracks[widget.index];

  Future<void> _play() async {
    setState(() => _starting = true);
    try {
      await playFromLink(
        context,
        ref,
        widget.place,
        widget.preview,
        startAt: widget.index,
      );
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final track = _track;
    final place = widget.place;
    final online = ref.watch(onlineProvider);
    final streaming = ref.watch(canStreamProvider);
    final trackId = ref
        .watch(
          foundTracksProvider.select((found) => found[linkKey(track.source)]),
        )
        ?.trackId;
    final (isCurrent, playing) = ref.watch(
      playbackProvider.select((state) {
        final current = state.current;
        final isCurrent =
            current != null &&
            (current.songSource == track.source ||
                trackId != null && current.track.id == trackId);
        return (isCurrent, state.playing);
      }),
    );
    final picture = track.picture;
    final duration = track.duration;
    // As the queue would hold it. A playlist's songs are each from an
    // album of their own, which the page does not name.
    final item = QueueItem.fromLink(widget.preview, track);
    List<MenuEntry> menu(BuildContext context) =>
        songMenu(context, ref, item, trackId: trackId);
    return TrackRow(
      drag: songPlayable(item, trackId: trackId),
      enabled: online && streaming,
      current: isCurrent,
      playing: isCurrent && playing,
      busy: _starting,
      busyLabel: 'Starting ${track.title}',
      // Hearting it adds it as a song on its own, as playing it does.
      favorite: FoundFavoriteButton(
        trackId: trackId,
        title: track.title,
        obtain: () async => ListedTrack(track: await bringInSong(ref, item)),
      ),
      menu: RowMenuButton(entries: menu),
      contextMenu: menu,
      // A playlist's songs are each from somewhere else.
      leading: place.isPlaylist
          ? TrackCover(picture == null ? null : ArtSource.remote(picture))
          : TrackNumber(track.position),
      title: track.title,
      subtitle: place.isPlaylist || track.artist != widget.preview.artist
          ? Text(track.artist, maxLines: 1, overflow: TextOverflow.ellipsis)
          : null,
      status: streaming ? null : 'No audio',
      availability: streaming ? Availability.streams : Availability.none,
      duration: duration == null ? null : formatDuration(duration),
      onTap: _starting ? null : _play,
    );
  }
}
