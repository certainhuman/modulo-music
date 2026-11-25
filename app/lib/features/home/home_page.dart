import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/home/shortcuts.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/social/sends.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/shell/page_title.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/theme/tokens.dart';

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
    final shortcuts = _shortcuts(context, ref, sections, added);
    final sent = ref.watch(sendsProvider).value ?? const <Send>[];
    final rows = <Widget>[
      // What others sent first, while there is anything.
      if (sent.isNotEmpty) _SentToYou(sent: sent),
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
            return CoverTile(
              art: ArtSource.album(album.id),
              title: album.title,
              detail: album.artist,
              titleLines: 1,
              onPlay: () => playAlbum(context, ref, album),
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

    final content = RefreshIndicator(
      onRefresh: () {
        ref
          ..invalidate(albumsProvider)
          ..invalidate(sendsProvider);
        return ref.refresh(recommendationsProvider.future);
      },
      child: switch (recommendations) {
        AsyncError(:final error) when rows.isEmpty => ErrorState(
          message: '$error',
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
                  'Add some albums and play them, or follow an artist, and '
                  'what you play, what is new and what you might like show '
                  'up here.',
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

/// The places at the top of Home, up to eight: favourite songs, the albums
/// played lately, playlists, then the albums added lately; each once.
List<Shortcut> _shortcuts(
  BuildContext context,
  WidgetRef ref,
  List<RecommendationSection> sections,
  List<Album> added,
) {
  final library = {for (final album in added) album.id: album};
  final favourites = ref.watch(favouritesProvider).value ?? const [];
  final playlists = ref.watch(playlistsProvider).value ?? const [];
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

  Shortcut album(String id, String title, String? musicbrainzId) {
    final inLibrary = library[id];
    return Shortcut(
      title: title,
      art: CoverArt(ArtSource.album(id)),
      place: AlbumPlace(catalogId: id, musicbrainzId: musicbrainzId),
      play: inLibrary == null ? null : () => playAlbum(context, ref, inLibrary),
    );
  }

  if (favourites.isNotEmpty) {
    add(
      Shortcut(
        title: 'Favourite songs',
        art: const FavouritesArt(),
        place: const FavouritesPlace(),
        play: () => ref.read(playbackProvider.notifier).playList([
          for (final listed in favourites) QueueItem.listed(listed),
        ], startAt: 0),
      ),
    );
  }
  for (final section in sections.where((s) => s.kind == 'jump_back_in')) {
    for (final suggestion in section.albums) {
      if (suggestion.catalogId case final id?) {
        add(album(id, suggestion.title, suggestion.musicbrainzId));
      }
    }
  }
  for (final playlist in playlists.take(4)) {
    add(
      Shortcut(
        title: playlist.name,
        art: playlist.art,
        place: PlaylistPlace(playlist.id),
      ),
    );
  }
  for (final recent in added) {
    add(album(recent.id, recent.title, recent.musicbrainzId));
  }
  return shortcuts.take(8).toList();
}

/// A section of suggested albums: from the catalog, or to be added.
class _SuggestionRow extends ConsumerWidget {
  const _SuggestionRow({required this.section});

  final RecommendationSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inLibrary = ref.watch(inLibraryProvider);
    final albums = section.albums;
    return Shelf(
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
    return Shelf(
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

/// Songs, albums and playlists others on the server sent, the newest
/// first, each saying who from; those not yet opened are marked.
class _SentToYou extends ConsumerWidget {
  const _SentToYou({required this.sent});

  final List<Send> sent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sends = ref.read(sendsProvider.notifier);
    return Shelf(
      title: 'Sent to you',
      count: sent.length,
      tile: (index) {
        final send = sent[index];
        final album = send.album;
        return CoverTile(
          art: switch (send.kind) {
            SendKind.album => album == null ? null : ArtSource.album(album.id),
            SendKind.track => send.track?.art,
            SendKind.playlist => send.playlist?.art.sources.firstOrNull,
          },
          icon: switch (send.kind) {
            SendKind.album => Icons.album,
            SendKind.track => Icons.music_note,
            SendKind.playlist => Icons.queue_music,
          },
          title: send.title,
          detail: 'From ${send.from.username}',
          titleLines: 1,
          badge: send.seen
              ? null
              : (icon: Icons.circle, label: 'Not opened yet', muted: false),
          onTap: () => sends.open(send),
          onPlay: album == null
              ? null
              : () {
                  sends.open(send);
                  playAlbum(context, ref, album);
                },
          menu: (context) => [
            PopupMenuItem(
              value: () => unawaited(sends.dismiss(send)),
              child: const Text('Dismiss'),
            ),
          ],
        );
      },
    );
  }
}
