import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';

/// The page of the signed-in person's favourite songs.
class FavouritesPage extends ConsumerWidget {
  const FavouritesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final count = ref.watch(favouritesProvider).value?.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Back',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => goBack(ref),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Favourite songs', style: theme.textTheme.titleLarge),
                    if (count != null)
                      Text(
                        trackCount(count),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const Expanded(child: FavouritesView()),
      ],
    );
  }
}

/// The signed-in person's favourite tracks, newest first. Tapping one plays
/// them all from there.
class FavouritesView extends ConsumerWidget {
  const FavouritesView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    final favourites = ref.watch(favouritesProvider);
    final tracks = favourites.value;
    if (tracks == null) {
      return favourites.hasError
          // Offline with no saved copy is not a fault to report: the banner
          // above already says why there is nothing.
          ? (online
                ? ErrorState(
                    message: '${favourites.error}',
                    onRetry: () => ref.invalidate(favouritesProvider),
                  )
                : const _NoFavourites())
          : const Center(child: CircularProgressIndicator());
    }
    if (tracks.isEmpty) return const _NoFavourites();

    return RefreshIndicator(
      onRefresh: () => ref.refresh(favouritesProvider.future),
      child: ListView.builder(
        itemCount: tracks.length,
        itemBuilder: (context, index) => ListedTrackTile(
          listed: tracks[index],
          onPlay: () => ref.read(playbackProvider.notifier).playList([
            for (final listed in tracks) QueueItem.listed(listed),
          ], startAt: index),
        ),
      ),
    );
  }
}

class _NoFavourites extends StatelessWidget {
  const _NoFavourites();

  @override
  Widget build(BuildContext context) {
    return const EmptyState(
      icon: Icons.favorite_border,
      title: 'No favourites yet',
      message: 'Tap the heart on a track and it is kept here.',
    );
  }
}
