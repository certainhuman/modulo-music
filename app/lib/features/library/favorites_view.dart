import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/song_pick.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/favorite_downloads.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/not_saved.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/skeleton.dart';

/// The page of the signed-in person's favorite songs, newest first.
/// Tapping one plays them all from there.
class FavoritesPage extends ConsumerWidget {
  const FavoritesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    final playable = ref.watch(playableNowProvider);
    final favorites = ref.watch(favoritesProvider);
    final tracks = favorites.value;
    final player = ref.read(playbackProvider.notifier);
    final items = tracks == null
        ? null
        : [
            for (final listed in tracks)
              QueueItem.listed(
                listed,
                playedFrom: playedFromTag(const FavoritesPlace()),
              ),
          ];
    void playFrom(int index) => player.playList(items!, startAt: index);
    final favoritesSetting = ref.read(downloadFavoritesProvider.notifier);
    Widget filling(Widget child) =>
        SliverFillRemaining(hasScrollBody: false, child: child);
    final shown = tracks ?? const <ListedTrack>[];
    // Several of them can be picked, to be carried together.
    return SongPicking(
      count: shown.length,
      keyAt: (index) => shown[index].track.id,
      playableAt: (index) => Playable.song(shown[index]),
      trackIdAt: (index) => shown[index].track.id,
      child: CollectionPage(
        art: const FavoritesArt(),
        title: 'Favorite songs',
        onRefresh: () => ref.refresh(favoritesProvider.future),
        slivers: [
          SliverToBoxAdapter(
            child: CollectionHeader(
              art: const FavoritesArt(),
              eyebrow: 'Playlist',
              title: 'Favorite songs',
              details: [?tracks == null ? null : trackCount(tracks.length)],
              actions: [
                if (items != null)
                  ...listActions(
                    play: ListPlayButton(
                      name: 'favorite songs',
                      isOurs: (item) =>
                          isPlayedFrom(item, const FavoritesPlace()),
                      onPlay: items.isEmpty ? null : () => playFrom(0),
                    ),
                    onShuffle: items.isEmpty
                        ? null
                        : () => player.playShuffled(items),
                    // As the setting does: every favorite, as they come and
                    // go.
                    download: DownloadButton(
                      status: ref.watch(
                        downloadsProvider.select(
                          (downloads) => downloads.favoritesDownload,
                        ),
                      ),
                      noun: 'favorites',
                      onDownload: online
                          ? () => favoritesSetting.set(true)
                          : null,
                      onRemove: () => favoritesSetting.set(false),
                    ),
                    menu: ListMenuButton(
                      tooltip: 'Playlist options',
                      items: (context) => queueEntries(
                        context,
                        ref,
                        what: 'favorite songs',
                        items: () => items,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // Why some are grayed out, said once.
          if (!playable.server &&
              (tracks ?? const []).any(
                (listed) => !playable.onDevice(listed.track.id),
              ))
            SliverToBoxAdapter(
              child: OfflineNote(
                notHereWords(downloads: ref.watch(downloadsAvailableProvider)),
              ),
            ),
          switch (tracks) {
            // Offline with no saved copy, which favorites there are is not
            // known here.
            null when favorites.hasError => filling(
              LoadFailure(
                error: favorites.error,
                onRetry: () => ref.invalidate(favoritesProvider),
              ),
            ),
            null => const SliverToBoxAdapter(child: SkeletonRows()),
            [] => filling(const _NoFavorites()),
            final tracks => SliverList.builder(
              // The heads of the columns first, on a wide screen.
              itemCount: tracks.length + 1,
              itemBuilder: (context, index) => index == 0
                  ? const TrackListHeader(album: true)
                  : ListedTrackTile(
                      listed: tracks[index - 1],
                      pick: tracks[index - 1].track.id,
                      onPlay: () => playFrom(index - 1),
                    ),
            ),
          },
          const SliverToBoxAdapter(child: SizedBox(height: 32)),
        ],
      ),
    );
  }
}

class _NoFavorites extends StatelessWidget {
  const _NoFavorites();

  @override
  Widget build(BuildContext context) {
    return const EmptyState(
      icon: Icons.favorite_border,
      title: 'No favorites yet',
      message: 'Tap the heart on a song to add it here.',
    );
  }
}
