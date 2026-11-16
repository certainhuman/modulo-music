import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/format.dart';

/// One album's track list. Tapping a track plays the album from there.
class AlbumPage extends ConsumerWidget {
  const AlbumPage({super.key, required this.albumId});

  final String albumId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final album = ref.watch(albumProvider(albumId));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(album: album.value?.album),
        Expanded(
          child: album.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => ErrorState(
              message: '$error',
              onRetry: () => ref.invalidate(albumProvider(albumId)),
            ),
            data: (album) => _TrackList(album: album),
          ),
        ),
      ],
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.album});

  /// `null` while the album is loading or failed to load.
  final Album? album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final album = this.album;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 16, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back to albums',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => ref.read(openAlbumProvider.notifier).close(),
          ),
          const SizedBox(width: 4),
          if (album != null)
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
        ],
      ),
    );
  }
}

class _TrackList extends StatelessWidget {
  const _TrackList({required this.album});

  final AlbumDetail album;

  @override
  Widget build(BuildContext context) {
    final discs = {for (final entry in album.tracks) entry.disc};
    final rows = <Widget>[];
    int? disc;
    for (final entry in album.tracks) {
      if (discs.length > 1 && entry.disc != disc) {
        rows.add(_DiscHeading(disc: entry.disc));
      }
      disc = entry.disc;
      rows.add(_TrackTile(album: album, entry: entry));
    }
    return ListView(children: rows);
  }
}

class _DiscHeading extends StatelessWidget {
  const _DiscHeading({required this.disc});

  final int disc;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        'Disc $disc',
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _TrackTile extends ConsumerWidget {
  const _TrackTile({required this.album, required this.entry});

  final AlbumDetail album;
  final AlbumTrack entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final track = entry.track;
    final isCurrent = ref.watch(
      playbackProvider.select((state) => state.current?.track.id == track.id),
    );
    final duration = track.duration;
    final best = track.renditions.firstOrNull;

    return ListTile(
      enabled: track.isPlayable,
      selected: isCurrent,
      leading: SizedBox(
        width: 32,
        child: Center(
          child: isCurrent
              ? Icon(Icons.graphic_eq, color: theme.colorScheme.primary)
              : Text('${entry.position}'),
        ),
      ),
      title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      // The artist is only worth a line when it differs from the album's.
      subtitle: track.artist == album.album.artist
          ? null
          : Text(track.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Text(
        [
          if (best != null) best.codec.toUpperCase() else 'No audio',
          if (duration != null) formatDuration(duration),
        ].join('  '),
      ),
      onTap: () => ref
          .read(playbackProvider.notifier)
          .playAlbum(album, startTrackId: track.id),
    );
  }
}
