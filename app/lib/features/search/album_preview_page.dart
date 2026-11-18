import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/widgets/album_heading.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/linked_text.dart';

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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(musicbrainzId: musicbrainzId, album: album.value),
        Expanded(
          child: !ref.watch(onlineProvider) && !album.hasValue
              ? const EmptyState(
                  icon: Icons.cloud_off,
                  title: 'This album needs the server',
                  message:
                      'An album not in the library is looked up on the '
                      'server.',
                )
              : album.when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (error, _) => ErrorState(
                    message: '$error',
                    onRetry: () =>
                        ref.invalidate(albumPreviewProvider(musicbrainzId)),
                  ),
                  data: (album) => _TrackList(album: album),
                ),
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
    return AlbumHeading(
      art: ArtSource.releaseGroup(musicbrainzId),
      title: album?.title,
      subtitle: album == null
          ? null
          : joinParts([
              creditParts(album.artists, printed: album.artist),
              [if (album.year case final year?) LinkPart(year)],
              [if (album.kind case final kind?) LinkPart(kind)],
            ]),
      buttons: [
        // Once it is added, the catalog's page for it takes this one's
        // place.
        if (album != null && ref.watch(onlineProvider))
          AddOrOpen(
            musicbrainzId: musicbrainzId,
            title: album.title,
            catalogId: null,
            addLabel: 'Add to library',
          ),
      ],
    );
  }
}

class _TrackList extends StatelessWidget {
  const _TrackList({required this.album});

  final AlbumPreview album;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final discs = {for (final track in album.tracks) track.disc};
    final rows = <Widget>[];
    int? disc;
    for (final (index, track) in album.tracks.indexed) {
      if (discs.length > 1 && track.disc != disc) {
        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(
              'Disc ${track.disc}',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        );
      }
      disc = track.disc;
      rows.add(_TrackTile(album: album, index: index));
    }
    return ListView(children: rows);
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
    final theme = Theme.of(context);
    final track = album.tracks[index];
    final starting = ref.watch(
      startingProvider.select((id) => id == track.musicbrainzId),
    );
    final isCurrent = ref.watch(
      playbackProvider.select((state) {
        final current = state.current;
        // Before the server has added it, and after.
        return current != null &&
            (current.recording == track.musicbrainzId ||
                current.track.musicbrainzId == track.musicbrainzId);
      }),
    );
    final online = ref.watch(onlineProvider);
    final streaming = ref.watch(canStreamProvider);
    final duration = track.duration;
    return ListTile(
      enabled: online && streaming,
      selected: isCurrent,
      leading: SizedBox(
        width: 32,
        child: Center(
          child: switch ((starting, isCurrent)) {
            (true, _) => SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                semanticsLabel: 'Starting ${track.title}',
              ),
            ),
            (false, true) => Icon(
              Icons.graphic_eq,
              color: theme.colorScheme.primary,
            ),
            (false, false) => Text('${track.position}'),
          },
        ),
      ),
      title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      // The artist is only worth a line when it differs from the album's.
      subtitle: track.artist == album.artist
          ? null
          : LinkedText(creditParts(track.artists, printed: track.artist)),
      trailing: Text(
        [
          if (streaming) 'Stream' else 'No audio',
          if (duration != null) formatDuration(duration),
        ].join('  '),
      ),
      onTap: () => _play(context, ref),
    );
  }
}
