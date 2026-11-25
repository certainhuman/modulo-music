import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/favourite_downloads.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/skeleton.dart';

/// The page of the signed-in person's favourite songs, newest first.
/// Tapping one plays them all from there.
class FavouritesPage extends ConsumerWidget {
  const FavouritesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    final favourites = ref.watch(favouritesProvider);
    final tracks = favourites.value;
    final player = ref.read(playbackProvider.notifier);
    final items = tracks == null
        ? null
        : [
            for (final listed in tracks)
              QueueItem.listed(
                listed,
                playedFrom: playedFromTag(const FavouritesPlace()),
              ),
          ];
    void playFrom(int index) => player.playList(items!, startAt: index);
    final favouritesSetting = ref.read(downloadFavouritesProvider.notifier);
    Widget filling(Widget child) =>
        SliverFillRemaining(hasScrollBody: false, child: child);
    return CollectionPage(
      art: const FavouritesArt(),
      title: 'Favourite songs',
      onRefresh: () => ref.refresh(favouritesProvider.future),
      slivers: [
        SliverToBoxAdapter(
          child: CollectionHeader(
            art: const FavouritesArt(),
            eyebrow: 'Playlist',
            title: 'Favourite songs',
            details: [?tracks == null ? null : trackCount(tracks.length)],
            actions: [
              if (items != null)
                ...listActions(
                  play: ListPlayButton(
                    name: 'favourite songs',
                    isOurs: (item) =>
                        isPlayedFrom(item, const FavouritesPlace()),
                    onPlay: items.isEmpty ? null : () => playFrom(0),
                  ),
                  onShuffle: items.isEmpty
                      ? null
                      : () => player.playShuffled(items),
                  // As the setting does: every favourite, as they come and
                  // go.
                  download: DownloadButton(
                    status: ref.watch(
                      downloadsProvider.select(
                        (downloads) => downloads.favouritesDownload,
                      ),
                    ),
                    noun: 'favourites',
                    onDownload: online
                        ? () => favouritesSetting.set(true)
                        : null,
                    onRemove: () => favouritesSetting.set(false),
                  ),
                  menu: ListMenuButton(
                    tooltip: 'Playlist options',
                    items: (context) => queueEntries(
                      context,
                      ref,
                      what: 'favourite songs',
                      items: () => items,
                    ),
                  ),
                ),
            ],
          ),
        ),
        switch (tracks) {
          // Offline with no saved copy is not a fault to report: the banner
          // above already says why there is nothing.
          null when favourites.hasError => filling(
            online
                ? ErrorState(
                    message: '${favourites.error}',
                    onRetry: () => ref.invalidate(favouritesProvider),
                  )
                : const _NoFavourites(),
          ),
          null => const SliverToBoxAdapter(child: SkeletonRows()),
          [] => filling(const _NoFavourites()),
          final tracks => SliverList.builder(
            // The heads of the columns first, on a wide screen.
            itemCount: tracks.length + 1,
            itemBuilder: (context, index) => index == 0
                ? const TrackListHeader(album: true)
                : ListedTrackTile(
                    listed: tracks[index - 1],
                    onPlay: () => playFrom(index - 1),
                  ),
          ),
        },
        const SliverToBoxAdapter(child: SizedBox(height: 32)),
      ],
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
