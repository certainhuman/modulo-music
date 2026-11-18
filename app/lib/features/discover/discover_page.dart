import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/search/search.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/error_state.dart';

/// Albums the signed-in person may like. From the server when it can be
/// reached, and otherwise as it last said.
final recommendationsProvider = FutureProvider<List<RecommendationSection>>(
  (ref) => ref.watch(libraryRepositoryProvider).recommendations(),
);

/// Albums to try: more by the artists someone plays, what others on the
/// server are playing, and albums by artists like theirs.
class DiscoverPage extends ConsumerWidget {
  const DiscoverPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final recommendations = ref.watch(recommendationsProvider);
    return RefreshIndicator(
      onRefresh: () => ref.refresh(recommendationsProvider.future),
      child: switch (recommendations) {
        AsyncData(:final value) when value.isEmpty => ListView(
          children: [
            Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                'Nothing to suggest yet. Play some music, or make some '
                'favourites, and suggestions will appear here.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge,
              ),
            ),
          ],
        ),
        AsyncData(:final value) => ListView(
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            for (final section in value) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Text(section.title, style: theme.textTheme.titleMedium),
              ),
              for (final album in section.albums) _SuggestionTile(album: album),
            ],
          ],
        ),
        AsyncError(:final error) => ErrorState(
          message: '$error',
          onRetry: () => ref.invalidate(recommendationsProvider),
        ),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class _SuggestionTile extends ConsumerWidget {
  const _SuggestionTile({required this.album});

  final Suggestion album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final musicbrainzId = album.musicbrainzId;
    // Added since the suggestions were made, perhaps from here.
    final catalogId = musicbrainzId == null
        ? album.catalogId
        : catalogIdOf(ref, musicbrainzId, album.catalogId);
    final online = ref.watch(onlineProvider);
    final inLibrary =
        catalogId != null && ref.watch(inLibraryProvider).contains(catalogId);
    final addedHere =
        musicbrainzId != null &&
        ref.watch(
          albumImportsProvider.select(
            (imports) => imports[musicbrainzId] != null,
          ),
        );
    final subtitle = [
      album.artist,
      ?album.year,
      if (catalogId != null && !album.playable) 'no audio yet',
    ].join(' · ');
    return ListTile(
      leading: ArtImage(
        source: switch ((catalogId, musicbrainzId)) {
          (final id?, _) => ArtSource.album(id),
          (null, final id?) => ArtSource.releaseGroup(id),
          _ => null,
        },
      ),
      title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      // The catalog's page for it if it is there, and otherwise as adding
      // it would bring it in, which needs the server.
      onTap: switch ((catalogId, musicbrainzId)) {
        (final id?, _) => () => openPlace(
          ref,
          AlbumPlace(catalogId: id, musicbrainzId: musicbrainzId),
        ),
        (null, final id?) when online => () => openPlace(
          ref,
          AlbumPlace(musicbrainzId: id),
        ),
        _ => null,
      },
      // Suggested from outside the library: added from here, then opened.
      trailing: switch (musicbrainzId) {
        final id? when online && (!inLibrary || addedHere) => AddOrOpen(
          musicbrainzId: id,
          title: album.title,
          catalogId: catalogId,
          addLabel: 'Add',
        ),
        _ => null,
      },
    );
  }
}
