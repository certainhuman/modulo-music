import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/album_page.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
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
          : AlbumPage(albumId: openAlbum),
    );
  }
}

class _AlbumList extends ConsumerWidget {
  const _AlbumList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref
        .watch(albumsProvider)
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => ErrorState(
            message: '$error',
            onRetry: () => ref.invalidate(albumsProvider),
          ),
          data: (albums) => albums.isEmpty
              ? const EmptyState(
                  icon: Icons.library_music_outlined,
                  title: 'Your library is empty',
                  message: 'Music added to the server will show up here.',
                )
              : RefreshIndicator(
                  onRefresh: () => ref.refresh(albumsProvider.future),
                  child: ListView.builder(
                    itemCount: albums.length,
                    itemBuilder: (context, index) =>
                        _AlbumTile(album: albums[index]),
                  ),
                ),
        );
  }
}

class _AlbumTile extends ConsumerWidget {
  const _AlbumTile({required this.album});

  final Album album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return ListTile(
      leading: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(Icons.album, color: theme.colorScheme.onSurfaceVariant),
      ),
      title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [album.artist, ?album.year].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () => ref.read(openAlbumProvider.notifier).open(album.id),
    );
  }
}
