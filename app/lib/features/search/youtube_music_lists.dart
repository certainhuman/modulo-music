import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/search/found_tracks.dart';
import 'package:modulo/features/search/from_links.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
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
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/widgets/track_row.dart';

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
        SnackBar(
          content: Text('Saved "${playlist.name}" to your playlists'),
          action: SnackBarAction(
            label: 'Open',
            onPressed: () => openInLibrary(ref, PlaylistPlace(playlist.id)),
          ),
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

/// Plays what the page at [place] has on it, from its song [startAt]: an
/// album's songs brought into the catalog as that album, a playlist's each
/// as itself, neither into the library, as a song from a search is.
Future<void> playFromLink(
  BuildContext context,
  WidgetRef ref,
  LinkPlace place,
  LinkPreview preview, {
  int startAt = 0,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final api = ref.read(serverApiProvider);
  final found = ref.read(foundTracksProvider.notifier);
  final playback = ref.read(playbackProvider.notifier);
  try {
    final List<ListedTrack> tracks;
    final List<String> sources;
    if (place.isPlaylist) {
      final added = await api.addPlaylistLink(place.link, save: false);
      found.learnSongs(added.tracks, added.sources);
      tracks = added.tracks;
      sources = added.sources;
    } else {
      final added = await api.addLink(place.link, library: false);
      found.learnAdded(added);
      tracks = added.tracks;
      sources = added.sources;
    }
    if (tracks.isEmpty) return;
    // Each song of the page came in, in its order, so the song tapped is
    // at its own place; else it is found by where it came from.
    final index = tracks.length == preview.tracks.length
        ? startAt
        : switch (sources.indexOf(preview.tracks[startAt].source)) {
            final at when at >= 0 && at < tracks.length => at,
            _ => 0,
          };
    await playback.playList([
      for (final track in tracks) QueueItem.listed(track),
    ], startAt: index);
  } on ServerException catch (error) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Could not play "${preview.tracks[startAt].title}". ${error.message}',
        ),
      ),
    );
  }
}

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
    return ListTile(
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
  }
}

/// An album from YouTube Music, as a cover on a shelf. One the catalog has
/// already opens as the catalog has it.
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
      linkAddsProvider.select((adds) => adds[album.link] is AlbumAdded),
    );
    final inLibrary =
        catalogId != null && ref.watch(inLibraryProvider).contains(catalogId);
    return CoverTile(
      art: picture == null ? null : ArtSource.remote(picture),
      title: album.title,
      titleLines: titleLines,
      detail: [
        ?album.year,
        if (!onArtistsPage)
          album.artist
        else if (album.kind != 'Album')
          album.kind,
      ].join(' · '),
      badge: added || inLibrary ? inLibraryBadge : null,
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
  const _AddAlbum({required this.link, required this.title, this.label});

  final String link;
  final String title;

  /// Words on the button, as at the top of a page; else a quiet icon.
  final String? label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final add = ref.watch(linkAddsProvider.select((adds) => adds[link]));
    final label = this.label;
    switch (add) {
      case LinkAdding():
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SmallSpinner(size: 24, label: 'Adding $title'),
        );
      case AlbumAdded(:final albumId):
        void open() => openInLibrary(ref, AlbumPlace(catalogId: albumId));
        return label == null
            ? IconButton(
                tooltip: 'Open "$title"',
                onPressed: open,
                icon: Icon(
                  Icons.check_circle,
                  color: ModuloColors.of(context).accent,
                ),
              )
            : Tooltip(
                message: 'Open "$title"',
                child: TextButton(onPressed: open, child: const Text('Open')),
              );
      case PlaylistSaved() || null:
        void add() => addAlbumFromLink(context, ref, link: link, title: title);
        return label == null
            ? IconButton(
                tooltip: 'Add "$title" to your library',
                onPressed: add,
                icon: const Icon(Icons.add_circle_outline),
              )
            : Tooltip(
                message: 'Add "$title" to your library',
                child: FilledButton.tonal(onPressed: add, child: Text(label)),
              );
    }
  }
}

/// The button at the end of a playlist from YouTube Music: saves it as one
/// of the person's playlists, and once saved opens it.
class _SavePlaylist extends ConsumerWidget {
  const _SavePlaylist({required this.link, required this.title, this.label});

  final String link;
  final String title;

  /// Words on the button, as at the top of a page; else a quiet icon.
  final String? label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final add = ref.watch(linkAddsProvider.select((adds) => adds[link]));
    final label = this.label;
    switch (add) {
      case LinkAdding():
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SmallSpinner(size: 24, label: 'Saving $title'),
        );
      case PlaylistSaved(:final playlistId):
        void open() => openInLibrary(ref, PlaylistPlace(playlistId));
        return label == null
            ? IconButton(
                tooltip: 'Open "$title"',
                onPressed: open,
                icon: Icon(
                  Icons.check_circle,
                  color: ModuloColors.of(context).accent,
                ),
              )
            : Tooltip(
                message: 'Open "$title"',
                child: TextButton(onPressed: open, child: const Text('Open')),
              );
      case AlbumAdded() || null:
        void save() =>
            savePlaylistFromLink(context, ref, link: link, title: title);
        return label == null
            ? IconButton(
                tooltip: 'Save "$title" to your playlists',
                onPressed: save,
                icon: const Icon(Icons.playlist_add),
              )
            : Tooltip(
                message: 'Save "$title" to your playlists',
                child: FilledButton.tonal(onPressed: save, child: Text(label)),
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
              message: 'What YouTube Music has is read on the server.',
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
    final theme = Theme.of(context);
    final length = preview?.tracks.fold<Duration>(
      Duration.zero,
      (total, track) => total + (track.duration ?? Duration.zero),
    );
    final online = ref.watch(onlineProvider);
    final streaming = ref.watch(canStreamProvider);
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
        if (preview != null && online) ...[
          if (streaming && preview.tracks.isNotEmpty)
            PlayButton(
              tooltip: 'Play ${place.title}',
              onPressed: () => playFromLink(context, ref, place, preview),
            ),
          if (place.isPlaylist)
            _SavePlaylist(
              link: place.link,
              title: place.title,
              label: 'Save as playlist',
            )
          else
            _AddAlbum(
              link: place.link,
              title: place.title,
              label: 'Add to library',
            ),
          if (ref.watch(linkAddsProvider)[place.link] == null)
            Text(
              place.isPlaylist
                  ? 'Not in your playlists'
                  : 'Not in your library',
              style: theme.textTheme.bodySmall,
            ),
        ],
      ],
    );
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
            current != null && trackId != null && current.track.id == trackId;
        return (isCurrent, state.playing);
      }),
    );
    final picture = track.picture;
    final duration = track.duration;
    return TrackRow(
      enabled: online && streaming,
      current: isCurrent,
      playing: isCurrent && playing,
      busy: _starting,
      busyLabel: 'Starting ${track.title}',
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
