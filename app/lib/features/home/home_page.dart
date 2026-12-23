import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/playlist_actions.dart';
import 'package:modulo/features/library/song_menu.dart' show songPlayable;
import 'package:modulo/features/search/album_cover.dart';
import 'package:modulo/features/search/from_links.dart'
    show linkPreviewProvider;
import 'package:modulo/features/year/year.dart';
import 'package:modulo/features/year/year_arrival.dart';
import 'package:modulo/features/year/year_story.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/home/shortcuts.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/not_saved.dart';
import 'package:modulo/widgets/pull_to_refresh.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/shell/page_title.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/features/artist/artist_actions.dart';

/// What the server suggests to the signed-in person. From the server when
/// it can be reached, and otherwise as it last said.
final recommendationsProvider = FutureProvider<List<RecommendationSection>>(
  (ref) => ref.watch(libraryRepositoryProvider).recommendations(shownBy: ref),
);

/// Albums added to the library most lately.
const _recentlyAdded = 12;
const _maxShortcuts = 8;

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
    final shortcuts = _shortcuts(context, ref, sections, added);
    // Without the server, what is not on this device is grayed out.
    final playable = ref.watch(playableNowProvider);
    final notHere = notHereBadge(
      downloads: ref.watch(downloadsAvailableProvider),
    );
    // The year just over, where the server looks back at years: a row
    // until it has been opened, then, through its December, a shortcut.
    final year = ref.watch(yearOnHomeProvider);
    final rows = <Widget>[
      if (year case (:final year, as: YearArrival.row, :final today))
        YearReady(year: year, today: today),
      if (shortcuts.isNotEmpty) ShortcutGrid(shortcuts: shortcuts),
      // What is new first: it changes most.
      for (final section in sections.where((s) => s.kind == 'new_releases'))
        _SuggestionRow(section: section),
      if (added.isNotEmpty)
        Shelf(
          title: 'Recently added',
          count: added.take(_recentlyAdded).length,
          tile: (index) {
            final album = added[index];
            final here = playable.album(album.id);
            return CoverTile(
              art: ArtSource.album(album.id),
              drag: Playable.album(ProviderScope.containerOf(context), album),
              title: album.title,
              detail: album.artist,
              titleLines: 1,
              dimmed: !here,
              badge: here ? null : notHere,
              menu: (context) => albumMenu(context, ref, album),
              menuTooltip: 'Album options',
              onPlay: here ? () => playAlbum(context, ref, album) : null,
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
      for (final section in sections.where(
        (s) => s.kind != 'jump_back_in' && s.kind != 'new_releases',
      ))
        if (section.artists.isNotEmpty)
          _ArtistRow(section: section)
        else
          _SuggestionRow(section: section),
    ];

    // On its side there is no title over the first row: in a wide window
    // it keeps clear of the account button over the page's corner.
    final corner = PageTitle.endRoom(context, Space.lg) - Space.lg;
    if (onItsSide(MediaQuery.sizeOf(context)) &&
        corner > 0 &&
        rows.isNotEmpty) {
      rows[0] = Padding(
        padding: EdgeInsetsDirectional.only(end: corner),
        child: rows[0],
      );
    }

    final content = PullToRefresh(
      onRefresh: () {
        ref.invalidate(albumsProvider);
        ref.invalidate(yearsProvider);
        return ref.refresh(recommendationsProvider.future);
      },
      child: switch (recommendations) {
        AsyncError(:final error) when rows.isEmpty => LoadFailure(
          error: error,
          onRetry: () => ref.invalidate(recommendationsProvider),
        ),
        AsyncLoading() when rows.isEmpty => const SkeletonFill(
          child: SkeletonShelves(),
        ),
        _ when rows.isEmpty => ListView(
          children: [
            const SizedBox(height: 32),
            EmptyState(
              icon: Icons.home_outlined,
              title: 'Nothing here yet',
              message:
                  'Add albums, play music or follow artists, and this page '
                  'fills up.',
              actionLabel: 'Find music',
              onAction: () => goToSearch(ref),
            ),
          ],
        ),
        _ => ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: rows,
        ),
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageTitle(greetingAt(DateTime.now())),
        Expanded(child: content),
      ],
    );
  }
}

/// The places at the top of Home, up to eight: the year just over, while
/// it is the December it arrived in and it has been opened; favorite songs,
/// music played lately, playlists, then the albums added lately; each once.
List<Shortcut> _shortcuts(
  BuildContext context,
  WidgetRef ref,
  List<RecommendationSection> sections,
  List<Album> added,
) {
  final favorites = ref.watch(favoritesProvider).value ?? const [];
  final playlists = ref.watch(playlistsProvider).value ?? const [];
  final playable = ref.watch(playableNowProvider);
  final streaming = ref.watch(canStreamProvider);
  final notHere = notHereWords(
    downloads: ref.watch(downloadsAvailableProvider),
  );
  final shortcuts = <Shortcut>[];
  // The same album, whether or not its MusicBrainz ID came with it.
  Object sameness(Place place) =>
      place is AlbumPlace ? (AlbumPlace, place.catalogId) : place;
  void add(Shortcut shortcut) {
    final it = sameness(shortcut.place);
    if (!shortcuts.any((known) => sameness(known.place) == it)) {
      shortcuts.add(shortcut);
    }
  }

  Shortcut album(String id, String title, String? musicbrainzId) => Shortcut(
    title: title,
    art: CoverArt(ArtSource.album(id)),
    place: AlbumPlace(catalogId: id, musicbrainzId: musicbrainzId),
    play: () => playCatalogAlbum(actingOf(context), id, title: title),
    notHere: playable.album(id) ? null : notHere,
    drag: Playable.catalogAlbum(
      ProviderScope.containerOf(context),
      id,
      title: title,
    ),
  );

  Shortcut song(YoutubeMusicSong song) {
    final preview = streaming
        ? ref.watch(linkPreviewProvider(song.link)).value
        : null;
    final track = preview?.tracks
        .where((track) => track.source == song.videoId)
        .firstOrNull;
    final page = track == null ? null : preview;
    final artist = switch (track?.artist) {
      final name? when name.isNotEmpty => name,
      _ => song.artist,
    };
    final picture =
        page?.picture ??
        track?.picture ??
        song.picture ??
        'https://i.ytimg.com/vi/${song.videoId}/hqdefault.jpg';
    final item = QueueItem.youtubeMusic(
      YoutubeMusicSong(
        videoId: song.videoId,
        title: track?.title ?? song.title,
        artist: artist,
        album: page?.kind == 'Album' ? page?.title : song.album,
        duration: track?.duration ?? song.duration,
        picture: picture,
      ),
    );
    return Shortcut(
      title: item.track.title,
      art: CoverArt(ArtSource.remote(picture)),
      place: LinkPlace(
        link: song.link,
        title: page?.title ?? item.track.title,
        artist: artist,
        picture: picture,
        year: page?.year,
        kind: page?.kind ?? 'Single',
      ),
      play: () =>
          ref.read(playbackProvider.notifier).playList([item], startAt: 0),
      notHere: streaming ? null : notHere,
      drag: songPlayable(item, trackId: song.trackId),
    );
  }

  if (ref.watch(yearOnHomeProvider) case (
    :final year,
    as: YearArrival.shortcut,
    today: _,
  )) {
    add(
      Shortcut(
        title: yearName(year),
        art: const MosaicArt([]),
        // Where it is kept, once December is over.
        place: const ListeningPlace(),
        picture: (size) => YearMark(year: year, size: size, radius: 0),
        open: (context) => showYearStory(context, year),
      ),
    );
  }
  if (favorites.isNotEmpty) {
    add(
      Shortcut(
        title: 'Favorite songs',
        art: const FavoritesArt(),
        place: const FavoritesPlace(),
        play: () => ref.read(playbackProvider.notifier).playList([
          for (final listed in favorites) QueueItem.listed(listed),
        ], startAt: 0),
        notHere:
            playable.anyOf([for (final listed in favorites) listed.track.id])
            ? null
            : notHere,
      ),
    );
  }
  for (final section in sections.where((s) => s.kind == 'jump_back_in')) {
    final recent =
        [
          for (final suggestion in section.albums)
            if (suggestion.catalogId case final id?)
              (
                at: suggestion.lastPlayed ?? 0,
                make: () =>
                    album(id, suggestion.title, suggestion.musicbrainzId),
              ),
          for (final suggestion in section.youtubeSongs)
            (at: suggestion.lastPlayed ?? 0, make: () => song(suggestion)),
        ].indexed.toList()..sort((a, b) {
          final byPlay = b.$2.at.compareTo(a.$2.at);
          return byPlay == 0 ? a.$1.compareTo(b.$1) : byPlay;
        });
    for (final (_, entry) in recent) {
      if (shortcuts.length >= _maxShortcuts) break;
      add(entry.make());
    }
  }
  for (final playlist in playlists.take(4)) {
    add(
      Shortcut(
        title: playlist.name,
        art: playlist.art,
        place: PlaylistPlace(playlist.id),
        play: () => playPlaylist(
          context,
          ref,
          PlaylistPlace(playlist.id),
          name: playlist.name,
        ),
        notHere: playable.playlist(playlist.id) ? null : notHere,
      ),
    );
  }
  for (final recent in added) {
    add(album(recent.id, recent.title, recent.musicbrainzId));
  }
  return shortcuts.take(_maxShortcuts).toList();
}

/// A section of suggested albums: from the catalog, or to be added.
class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({required this.section});

  final RecommendationSection section;

  @override
  Widget build(BuildContext context) {
    final albums = section.albums;
    return Shelf(
      title: section.title,
      count: albums.length,
      tile: (index) {
        final album = albums[index];
        return AlbumCover(
          title: album.title,
          detail: switch (album.released) {
            final released? => '${album.artist} · $released',
            null => album.artist,
          },
          musicbrainzId: album.musicbrainzId,
          catalogId: album.catalogId,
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
    return Shelf(
      title: section.title,
      count: artists.length,
      tile: (index) {
        final artist = artists[index];
        final place = ArtistPlace(
          name: artist.name,
          catalogId: artist.catalogId,
          musicbrainzId: artist.musicbrainzId,
        );
        return CoverTile(
          art: ArtSource.artist(artist.musicbrainzId),
          icon: Icons.person,
          circle: true,
          title: artist.name,
          titleLines: 1,
          menu: (context) => artistMenu(context, ref, place),
          menuTooltip: 'Artist options',
          onTap: () => openPlace(ref, place),
        );
      },
    );
  }
}
