import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/album_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/widgets/art_placeholder.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';

/// The album open in the library, or `null` while the album list shows.
///
/// Held in a provider rather than in the page so that it survives switching
/// tabs and resizing between the desktop and mobile shells.
class OpenAlbum extends Notifier<String?> {
  @override
  String? build() => null;

  void open(String albumId) => state = albumId;

  void close() => state = null;
}

final openAlbumProvider = NotifierProvider<OpenAlbum, String?>(OpenAlbum.new);

class LibraryPage extends ConsumerWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final openAlbum = ref.watch(openAlbumProvider);
    return PopScope(
      // The system back gesture returns to the album list first.
      canPop: openAlbum == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(openAlbumProvider.notifier).close();
      },
      child: openAlbum == null
          ? const _AlbumList()
          // Keyed so that going straight from one album to another, as
          // search does, starts a fresh page.
          : AlbumPage(key: ValueKey(openAlbum), albumId: openAlbum),
    );
  }
}

class _AlbumList extends ConsumerWidget {
  const _AlbumList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    return ref
        .watch(albumsProvider)
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          // Offline with no saved copy of the library is not a fault to
          // report: there is simply nothing here, and the banner above
          // already says why and offers to try again.
          error: (error, _) => online
              ? ErrorState(
                  message: '$error',
                  onRetry: () => ref.invalidate(albumsProvider),
                )
              : const _NothingSaved(),
          data: (albums) => _Albums(albums: albums),
        );
  }
}

class _NothingSaved extends StatelessWidget {
  const _NothingSaved();

  @override
  Widget build(BuildContext context) {
    return const EmptyState(
      icon: Icons.cloud_off,
      title: 'Nothing is saved on this device',
      message:
          'Albums you download while connected can be played without the '
          'server.',
    );
  }
}

class _Albums extends ConsumerWidget {
  const _Albums({required this.albums});

  final List<Album> albums;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    final downloads = ref.watch(downloadsProvider);
    // Offline, only what has audio on this device is worth listing.
    final shown = online
        ? albums
        : [
            for (final album in albums)
              if (downloads.album(album.id).saved > 0) album,
          ];

    if (shown.isEmpty) {
      return online
          ? const EmptyState(
              icon: Icons.library_music_outlined,
              title: 'Your library is empty',
              message:
                  'Find albums to add under Search. Music in the server\'s '
                  'folder shows up here too.',
            )
          : const _NothingSaved();
    }
    return RefreshIndicator(
      onRefresh: () => ref.refresh(albumsProvider.future),
      child: ListView.builder(
        itemCount: shown.length,
        itemBuilder: (context, index) => _AlbumTile(
          album: shown[index],
          download: downloads.album(shown[index].id),
        ),
      ),
    );
  }
}

class _AlbumTile extends ConsumerWidget {
  const _AlbumTile({required this.album, required this.download});

  final Album album;
  final AlbumDownload download;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return ListTile(
      leading: const ArtPlaceholder(icon: Icons.album),
      title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [album.artist, ?album.year].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: switch (download) {
        AlbumDownload(isComplete: true) => Icon(
          Icons.download_done,
          size: 20,
          semanticLabel: 'Saved on this device',
          color: theme.colorScheme.onSurfaceVariant,
        ),
        AlbumDownload(isWanted: true) => Icon(
          Icons.downloading,
          size: 20,
          semanticLabel: 'Partly saved on this device',
          color: theme.colorScheme.onSurfaceVariant,
        ),
        _ => null,
      },
      onTap: () => ref.read(openAlbumProvider.notifier).open(album.id),
    );
  }
}
