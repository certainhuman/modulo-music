import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/search/album_preview_page.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/destination.dart';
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
    // A suggestion, looked at without adding it, in place of the list.
    final preview = ref.watch(
      openPreviewsProvider.select((open) => open[Destination.discover]),
    );
    if (preview != null) {
      return AlbumPreviewPage(
        key: ValueKey(preview),
        musicbrainzId: preview,
        section: Destination.discover,
        backTooltip: 'Back to suggestions',
      );
    }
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
    final libraryId = musicbrainzId == null
        ? album.catalogId
        : libraryIdOf(ref, musicbrainzId, album.catalogId);
    final online = ref.watch(onlineProvider);
    final subtitle = [
      album.artist,
      ?album.year,
      if (libraryId != null && !album.playable) 'no audio yet',
    ].join(' · ');
    return ListTile(
      leading: Icon(
        libraryId == null ? Icons.album_outlined : Icons.album,
        semanticLabel: libraryId == null ? 'Not in the library' : null,
      ),
      title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      // In the library if it is there, and otherwise without adding it.
      onTap: switch ((libraryId, musicbrainzId)) {
        (final id?, _) => () => openInLibrary(ref, id),
        (null, final id?) when online => () => openAlbum(
          ref,
          Destination.discover,
          musicbrainzId: id,
          libraryId: null,
        ),
        _ => null,
      },
      // Suggested from outside the library: added from here, then opened.
      trailing: switch (musicbrainzId) {
        final id? when online && album.catalogId == null => AddOrOpen(
          musicbrainzId: id,
          title: album.title,
          albumId: libraryId,
          addLabel: 'Add',
        ),
        _ => null,
      },
    );
  }
}
