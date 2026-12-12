import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/artist/more_by.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/features/search/search.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/features/search/found_tracks.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/features/library/favorite_button.dart';

/// An album as adding it would bring it in, by its MusicBrainz release
/// group.
final albumPreviewProvider = FutureProvider.family<AlbumPreview, String>(
  (ref, musicbrainzId) =>
      ref.watch(serverApiProvider).albumPreview(musicbrainzId),
);

/// Plays the album with the MusicBrainz release group [musicbrainzId] from
/// its start, without opening it: as the catalog has it, if it has it by
/// now, or else streamed as adding it would bring it in, as its page plays
/// it. [title] is what it is called, to say why not if it cannot be played.
Future<void> playReleaseGroup(
  Acting acting,
  String musicbrainzId, {
  required String title,
}) async {
  final container = acting.container;
  void say(String message) => acting.messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  try {
    final album = await container.read(
      albumPreviewProvider(musicbrainzId).future,
    );
    if (album.catalogId case final id?) {
      await playCatalogAlbum(acting, id, title: title);
    } else if (album.tracks.isEmpty) {
      say('Nothing on "$title" can be played now.');
    } else {
      await container.read(playbackProvider.notifier).playPreview(album);
    }
  } on ServerException catch (error) {
    say('Could not play "$title". ${error.message}');
  }
}

/// The songs of the album with the MusicBrainz release group
/// [musicbrainzId], as the queue holds them and [playReleaseGroup] plays
/// them: as the catalog has it, if it has it by now, or else as adding it
/// would bring it in.
Future<List<QueueItem>> releaseGroupItems(
  ProviderContainer container,
  String musicbrainzId,
) async {
  final album = await container.read(
    albumPreviewProvider(musicbrainzId).future,
  );
  if (album.catalogId case final id?) {
    return albumItems(await container.read(albumProvider(id).future));
  }
  return PlaybackController.previewItems(album);
}

/// An album not in the library: its tracks, which play by streaming where
/// the server can, and a button to add it.
class AlbumPreviewPage extends ConsumerWidget {
  const AlbumPreviewPage({super.key, required this.musicbrainzId});

  final String musicbrainzId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final album = ref.watch(albumPreviewProvider(musicbrainzId));
    Widget filling(Widget child) =>
        SliverFillRemaining(hasScrollBody: false, child: child);
    return CollectionPage(
      art: CoverArt(ArtSource.releaseGroup(musicbrainzId)),
      title: album.value?.title,
      slivers: [
        SliverToBoxAdapter(
          child: _Header(musicbrainzId: musicbrainzId, album: album.value),
        ),
        if (!ref.watch(onlineProvider) && !album.hasValue)
          filling(
            const EmptyState(
              icon: Icons.cloud_off,
              title: 'This album needs the server',
              message: 'Albums outside your library load from the server.',
            ),
          )
        else
          ...album.when(
            loading: () => const [
              SliverToBoxAdapter(
                child: SkeletonRows(leading: SkeletonLeading.number),
              ),
            ],
            error: (error, _) => [
              filling(
                ErrorState(
                  message: '$error',
                  onRetry: () =>
                      ref.invalidate(albumPreviewProvider(musicbrainzId)),
                ),
              ),
            ],
            data: (album) => [
              const SliverToBoxAdapter(child: TrackListHeader()),
              SliverList.list(
                children: rowsByDisc(
                  album.tracks,
                  (track) => track.disc,
                  (index, _) => _TrackTile(album: album, index: index),
                ),
              ),
              SliverToBoxAdapter(
                child: ReleaseFooter(
                  date: album.firstReleaseDate ?? album.year,
                ),
              ),
              if (moreByCredit(album.artists) case final credit?)
                SliverList.list(
                  children: [
                    MoreByArtist(credit: credit, except: musicbrainzId),
                  ],
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 32)),
            ],
          ),
      ],
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.musicbrainzId, required this.album});

  final String musicbrainzId;

  /// `null` while it is loading or failed to load.
  final AlbumPreview? album;

  /// Plays it from the start, or shuffled, once the server has made sure
  /// it can, and says why not if it cannot.
  Future<void> _play(
    BuildContext context,
    WidgetRef ref,
    AlbumPreview album, {
    bool shuffle = false,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(playbackProvider.notifier)
          .playPreview(album, shuffle: shuffle);
    } on ServerException catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Could not play "${album.title}". ${error.message}'),
          ),
        );
    }
  }

  /// Adds the album to the library, which brings it into the catalog whole,
  /// and then, if asked, does [then] with it as the library has it. This
  /// page gives way to the library's for it as soon as it is added, so
  /// what follows does not need the page.
  static Future<void> _add(
    Acting acting,
    AlbumPreview album, {
    Future<void> Function(Acting acting, AlbumDetail added)? then,
  }) async {
    final container = acting.container;
    final String albumId;
    try {
      albumId = await container
          .read(albumImportsProvider.notifier)
          .add(album.musicbrainzId, catalogId: album.catalogId);
      if (then == null) return;
      await then(acting, await container.read(albumProvider(albumId).future));
    } on ServerException catch (error) {
      sayRefusal(acting.messenger, error);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final album = this.album;
    final length = album?.tracks.fold<Duration>(
      Duration.zero,
      (total, track) => total + (track.duration ?? Duration.zero),
    );
    final online = ref.watch(onlineProvider);
    final canPlay =
        online &&
        ref.watch(canStreamProvider) &&
        (album?.tracks.isNotEmpty ?? false);
    final adding = ref.watch(
      albumImportsProvider.select(
        (imports) => imports[musicbrainzId] is ImportRunning,
      ),
    );
    return CollectionHeader(
      art: CoverArt(ArtSource.releaseGroup(musicbrainzId)),
      title: album?.title,
      eyebrow: album == null ? null : album.kind ?? 'Album',
      credits: album == null
          ? null
          : creditParts(album.artists, printed: album.artist),
      details: [
        ?album?.year,
        if (album != null) songsAndLength(album.tracks.length, length),
      ],
      actions: [
        if (album != null)
          ...listActions(
            play: ListPlayButton(
              name: album.title,
              isOurs: (item) =>
                  isPlayedFrom(item, AlbumPlace(musicbrainzId: musicbrainzId)),
              onPlay: canPlay ? () => _play(context, ref, album) : null,
            ),
            onShuffle: canPlay
                ? () => _play(context, ref, album, shuffle: true)
                : null,
            // Once it is added, the library's page for it takes this one's
            // place.
            save: SaveButton(
              saved: false,
              busy: adding,
              tooltip: 'Add to your library',
              onPressed: online ? () => _add(actingOf(context), album) : null,
            ),
            download: DownloadButton(
              status: const AlbumDownload(
                wanted: 0,
                saved: 0,
                inProgress: false,
                failed: false,
              ),
              noun: 'album',
              onDownload: online && !adding
                  ? () => _add(actingOf(context), album, then: downloadAlbum)
                  : null,
              onRemove: () {},
            ),
            menu: ListMenuButton(
              tooltip: 'Album options',
              items: (context) => [
                ...queueEntries(
                  context,
                  ref,
                  what: album.title,
                  items: () => PlaybackController.previewItems(album),
                ),
                radioMenuItem(
                  context,
                  ref,
                  RecentSeed([
                    for (final track in album.tracks) track.musicbrainzId,
                  ]),
                  title: album.title,
                ),
                const MenuDivider(),
                // Keeping its audio and bettering it keep the album, so
                // they add it first.
                keepOnServerEntry(
                  ref,
                  enabled: online && !adding,
                  keep: () => _add(
                    actingOf(context),
                    album,
                    then: (acting, added) =>
                        keepAlbumOnServer(acting, added.album),
                  ),
                ),
                MenuAction(
                  'Find better audio',
                  () => _add(actingOf(context), album, then: upgradeAlbum),
                  icon: Icons.auto_awesome_outlined,
                  enabled: online && !adding,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _TrackTile extends ConsumerWidget {
  const _TrackTile({required this.album, required this.index});

  final AlbumPreview album;
  final int index;

  /// Plays the album from this track, once the server has made sure it
  /// can, and says why not if it cannot.
  Future<void> _play(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(playbackProvider.notifier)
          .playPreview(album, startAt: index);
    } on ServerException catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Could not play "${album.tracks[index].title}". ${error.message}',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = album.tracks[index];
    final starting = ref.watch(
      startingProvider.select((id) => id == track.musicbrainzId),
    );
    final (isCurrent, playing) = ref.watch(
      playbackProvider.select((state) {
        final current = state.current;
        // Before the server has added it, and after.
        final isCurrent =
            current != null &&
            (current.recording == track.musicbrainzId ||
                current.track.musicbrainzId == track.musicbrainzId);
        return (isCurrent, state.playing);
      }),
    );
    final online = ref.watch(onlineProvider);
    final streaming = ref.watch(canStreamProvider);
    final duration = track.duration;
    // As the queue would hold it.
    final item = QueueItem.upcoming(
      track.upcoming,
      albumTitle: album.title,
      albumMusicbrainzId: album.musicbrainzId,
    );
    final trackId = ref.watch(
      foundTracksProvider.select((found) => knownTrackId(found, item)),
    );
    // On its album's page, so not going there.
    List<MenuEntry> menu(BuildContext context) => songMenu(context, ref, item);
    return TrackRow(
      drag: songPlayable(item, trackId: trackId),
      enabled: online && streaming,
      current: isCurrent,
      playing: isCurrent && playing,
      busy: starting,
      busyLabel: 'Starting ${track.title}',
      // Hearting it adds it as a song on its own, as playing it does.
      favorite: FoundFavoriteButton(
        trackId: trackId,
        title: track.title,
        obtain: () async => ListedTrack(track: await bringInSong(ref, item)),
      ),
      menu: RowMenuButton(entries: menu),
      contextMenu: menu,
      leading: TrackNumber(track.position),
      title: track.title,
      // The artist is only worth a line when it differs from the album's.
      subtitle: track.artist == album.artist
          ? null
          : LinkedText(creditParts(track.artists, printed: track.artist)),
      status: streaming ? null : 'No audio',
      availability: streaming ? Availability.streams : Availability.none,
      duration: duration == null ? null : formatDuration(duration),
      onTap: () => _play(context, ref),
    );
  }
}
