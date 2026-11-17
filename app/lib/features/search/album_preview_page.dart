import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/format.dart';

/// The album being looked at without adding it, by the section showing it,
/// as its MusicBrainz release group. Each section keeps its own, so going
/// elsewhere and back finds it as it was. Whoever signs in next starts
/// afresh.
class OpenPreviews extends Notifier<Map<Destination, String>> {
  @override
  Map<Destination, String> build() {
    ref.watch(sessionProvider.select((session) => session.value?.token));
    return const {};
  }

  void open(Destination section, String musicbrainzId) =>
      state = {...state, section: musicbrainzId};

  void close(Destination section) => state = {...state}..remove(section);
}

final openPreviewsProvider =
    NotifierProvider<OpenPreviews, Map<Destination, String>>(OpenPreviews.new);

/// An album as adding it would bring it in, by its MusicBrainz release
/// group.
final albumPreviewProvider = FutureProvider.family<AlbumPreview, String>(
  (ref, musicbrainzId) =>
      ref.watch(serverApiProvider).albumPreview(musicbrainzId),
);

/// Opens an album found in [section]: in the library if it is there, and
/// otherwise in [section] itself, as adding it would bring it in.
void openAlbum(
  WidgetRef ref,
  Destination section, {
  required String musicbrainzId,
  required String? libraryId,
}) {
  if (libraryId != null) {
    openInLibrary(ref, libraryId);
  } else {
    ref.read(openPreviewsProvider.notifier).open(section, musicbrainzId);
  }
}

/// An album not in the library: its tracks, which play by streaming where
/// the server can, and a button to add it.
class AlbumPreviewPage extends ConsumerWidget {
  const AlbumPreviewPage({
    super.key,
    required this.musicbrainzId,
    required this.section,
    required this.backTooltip,
  });

  final String musicbrainzId;

  /// The section showing it, which going back returns to.
  final Destination section;
  final String backTooltip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final album = ref.watch(albumPreviewProvider(musicbrainzId));
    void close() => ref.read(openPreviewsProvider.notifier).close(section);
    return PopScope(
      // The system back gesture goes back to what was there before.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) close();
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(
            musicbrainzId: musicbrainzId,
            album: album.value,
            backTooltip: backTooltip,
            onBack: close,
          ),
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
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({
    required this.musicbrainzId,
    required this.album,
    required this.backTooltip,
    required this.onBack,
  });

  final String musicbrainzId;

  /// `null` while it is loading or failed to load.
  final AlbumPreview? album;
  final String backTooltip;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final album = this.album;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: backTooltip,
            icon: const Icon(Icons.arrow_back),
            onPressed: onBack,
          ),
          const SizedBox(width: 4),
          if (album != null) ...[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    album.title,
                    style: theme.textTheme.titleLarge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    [album.artist, ?album.year, ?album.kind].join(' · '),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (ref.watch(onlineProvider))
              AddOrOpen(
                musicbrainzId: musicbrainzId,
                title: album.title,
                albumId: libraryIdOf(ref, musicbrainzId, album.catalogId),
                addLabel: 'Add to library',
              ),
          ],
        ],
      ),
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
          : Text(track.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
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
