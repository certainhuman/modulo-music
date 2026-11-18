import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/favourites_view.dart';
import 'package:modulo/features/library/playlists_view.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';

/// Where the library is looking stays put through switching sections and
/// resizing between the desktop and mobile shells, which is why it is held
/// in providers rather than in the page. It starts afresh for whoever signs
/// in next.
void _startAfreshOnSignIn(Ref ref) =>
    ref.watch(sessionProvider.select((session) => session.value?.token));

/// The lists the library can show.
enum LibraryView {
  albums('Albums'),
  favourites('Favourites'),
  playlists('Playlists');

  const LibraryView(this.label);

  final String label;
}

class SelectedLibraryView extends Notifier<LibraryView> {
  @override
  LibraryView build() {
    _startAfreshOnSignIn(ref);
    return LibraryView.albums;
  }

  void show(LibraryView view) => state = view;
}

final libraryViewProvider = NotifierProvider<SelectedLibraryView, LibraryView>(
  SelectedLibraryView.new,
);

/// The library's lists, with a switch between them.
class LibraryPage extends ConsumerWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(libraryViewProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: SegmentedButton<LibraryView>(
            showSelectedIcon: false,
            segments: [
              for (final view in LibraryView.values)
                ButtonSegment(value: view, label: Text(view.label)),
            ],
            selected: {view},
            onSelectionChanged: (selection) =>
                ref.read(libraryViewProvider.notifier).show(selection.single),
          ),
        ),
        Expanded(
          child: switch (view) {
            LibraryView.albums => const _AlbumList(),
            LibraryView.favourites => const FavouritesView(),
            LibraryView.playlists => const PlaylistsView(),
          },
        ),
      ],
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
      leading: ArtImage(source: ArtSource.album(album.id)),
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
      onTap: () => openPlace(
        ref,
        AlbumPlace(catalogId: album.id, musicbrainzId: album.musicbrainzId),
      ),
    );
  }
}
