import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/artist/more_by.dart';
import 'package:modulo/features/search/search_page.dart';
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

/// An album as adding it would bring it in, by its MusicBrainz release
/// group.
final albumPreviewProvider = FutureProvider.family<AlbumPreview, String>(
  (ref, musicbrainzId) =>
      ref.watch(serverApiProvider).albumPreview(musicbrainzId),
);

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
              message:
                  'An album not in the library is looked up on the server.',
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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final album = this.album;
    final theme = Theme.of(context);
    final length = album?.tracks.fold<Duration>(
      Duration.zero,
      (total, track) => total + (track.duration ?? Duration.zero),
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
        // Once it is added, the catalog's page for it takes this one's
        // place.
        if (album != null && ref.watch(onlineProvider)) ...[
          AddOrOpen(
            musicbrainzId: musicbrainzId,
            title: album.title,
            catalogId: null,
            addLabel: 'Add to library',
          ),
          Text('Not in your library', style: theme.textTheme.bodySmall),
        ],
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
    return TrackRow(
      enabled: online && streaming,
      current: isCurrent,
      playing: isCurrent && playing,
      busy: starting,
      busyLabel: 'Starting ${track.title}',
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
