import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';

/// What the server suggests to the signed-in person. From the server when
/// it can be reached, and otherwise as it last said.
final recommendationsProvider = FutureProvider<List<RecommendationSection>>(
  (ref) => ref.watch(libraryRepositoryProvider).recommendations(),
);

/// Albums added to the library most lately.
const _recentlyAdded = 12;

/// Rows of covers to start from: albums played lately and added lately,
/// what artists followed have just released, albums and artists to try.
class HomePage extends ConsumerWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recommendations = ref.watch(recommendationsProvider);
    // Worked out here, from the saved copy of the library, so it shows
    // offline too.
    final added = [...?ref.watch(albumsProvider).value]
      ..sort(
        (a, b) =>
            (b.addedAt ?? DateTime(0)).compareTo(a.addedAt ?? DateTime(0)),
      );
    final sections = recommendations.value ?? const <RecommendationSection>[];
    final rows = <Widget>[
      for (final section in sections.where((s) => s.kind == 'jump_back_in'))
        _SuggestionRow(section: section),
      if (added.isNotEmpty)
        _Row(
          title: 'Recently added',
          count: added.take(_recentlyAdded).length,
          tile: (index) {
            final album = added[index];
            return CoverTile(
              art: ArtSource.album(album.id),
              title: album.title,
              detail: album.artist,
              titleLines: 1,
              onTap: () => openPlace(
                ref,
                AlbumPlace(
                  catalogId: album.id,
                  musicbrainzId: album.musicbrainzId,
                ),
              ),
            );
          },
        ),
      for (final section in sections.where((s) => s.kind != 'jump_back_in'))
        if (section.artists.isNotEmpty)
          _ArtistRow(section: section)
        else
          _SuggestionRow(section: section),
    ];

    return RefreshIndicator(
      onRefresh: () {
        ref.invalidate(albumsProvider);
        return ref.refresh(recommendationsProvider.future);
      },
      child: switch (recommendations) {
        AsyncError(:final error) when rows.isEmpty => ErrorState(
          message: '$error',
          onRetry: () => ref.invalidate(recommendationsProvider),
        ),
        AsyncLoading() when rows.isEmpty => const Center(
          child: CircularProgressIndicator(),
        ),
        _ when rows.isEmpty => ListView(
          children: const [
            SizedBox(height: 32),
            EmptyState(
              icon: Icons.home_outlined,
              title: 'Nothing here yet',
              message:
                  'Add some albums and play them, or follow an artist, and '
                  'what you play, what is new and what you might like show '
                  'up here.',
            ),
          ],
        ),
        _ => ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: rows,
        ),
      },
    );
  }
}

/// A titled row of covers that scrolls sideways.
class _Row extends StatelessWidget {
  const _Row({required this.title, required this.count, required this.tile});

  final String title;
  final int count;
  final Widget Function(int index) tile;

  static const _width = 150.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = MediaQuery.textScalerOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
          child: Semantics(
            header: true,
            child: Text(title, style: theme.textTheme.titleMedium),
          ),
        ),
        SizedBox(
          // The cover, a line of title and one of detail.
          height: _width + 8 + text.scale(20) + text.scale(16) + 8,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: count,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: (context, index) =>
                SizedBox(width: _width, child: tile(index)),
          ),
        ),
      ],
    );
  }
}

/// A section of suggested albums: from the catalog, or to be added.
class _SuggestionRow extends ConsumerWidget {
  const _SuggestionRow({required this.section});

  final RecommendationSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inLibrary = ref.watch(inLibraryProvider);
    final albums = section.albums;
    return _Row(
      title: section.title,
      count: albums.length,
      tile: (index) {
        final album = albums[index];
        final musicbrainzId = album.musicbrainzId;
        // Added since the suggestions were made, perhaps from here.
        final catalogId = musicbrainzId == null
            ? album.catalogId
            : catalogIdOf(ref, musicbrainzId, album.catalogId);
        return CoverTile(
          art: switch ((catalogId, musicbrainzId)) {
            (final id?, _) => ArtSource.album(id),
            (null, final id?) => ArtSource.releaseGroup(id),
            _ => null,
          },
          title: album.title,
          detail: switch (album.released) {
            final released? => '${album.artist} · $released',
            null => album.artist,
          },
          titleLines: 1,
          badge: catalogId != null && inLibrary.contains(catalogId)
              ? inLibraryBadge
              : null,
          onTap: catalogId == null && musicbrainzId == null
              ? () {}
              : () => openPlace(
                  ref,
                  AlbumPlace(
                    catalogId: catalogId,
                    musicbrainzId: musicbrainzId,
                  ),
                ),
        );
      },
    );
  }
}

/// A section of artists to try, each opening their page.
class _ArtistRow extends ConsumerWidget {
  const _ArtistRow({required this.section});

  final RecommendationSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final artists = section.artists;
    return _Row(
      title: section.title,
      count: artists.length,
      tile: (index) {
        final artist = artists[index];
        return CoverTile(
          art: ArtSource.artist(artist.musicbrainzId),
          icon: Icons.person,
          circle: true,
          title: artist.name,
          titleLines: 1,
          onTap: () => openPlace(
            ref,
            ArtistPlace(
              name: artist.name,
              catalogId: artist.catalogId,
              musicbrainzId: artist.musicbrainzId,
            ),
          ),
        );
      },
    );
  }
}
