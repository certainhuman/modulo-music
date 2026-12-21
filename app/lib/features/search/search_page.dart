import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/song_pick.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/search/album_cover.dart';
import 'package:modulo/features/search/found_tracks.dart';
import 'package:modulo/features/search/from_links.dart';
import 'package:modulo/features/search/search.dart';
import 'package:modulo/features/search/shared_link_card.dart';
import 'package:modulo/features/search/youtube_music_lists.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/widgets/art_flight.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/shell/page_title.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/widgets/settling_width.dart';
import 'package:modulo/features/artist/artist_actions.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/features/library/song_menu.dart';

/// The least the search field is given beside the chips, in a window on its
/// side, at the text's usual size: room for a few words.
const _fieldAtLeast = 240.0;

/// Finds albums, songs and artists on MusicBrainz, and what YouTube Music
/// has that it lacks, playlists among them, to look at, play and add to
/// the library.
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  /// How long typing pauses before what is typed is searched for: long
  /// enough not to ask MusicBrainz, which takes a question a second, about
  /// every few letters on the way to a word.
  static const _typing = Duration(milliseconds: 600);

  /// The fewest letters searched for as they are typed; the keyboard's
  /// search key searches for any.
  static const _fewestTyped = 2;

  late final _text = TextEditingController(text: ref.read(searchProvider).text);
  final _field = FocusNode(debugLabel: 'Search field');
  Timer? _typed;

  @override
  void initState() {
    super.initState();
    if (ref.read(searchFieldRequestsProvider)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _takeKeyboard());
    }
  }

  @override
  void dispose() {
    _typed?.cancel();
    _text.dispose();
    _field.dispose();
    super.dispose();
  }

  /// Searches for what is typed once typing pauses, and clears what was
  /// found as soon as the field is emptied.
  void _changed(String text) {
    _typed?.cancel();
    final words = text.trim();
    final search = ref.read(searchProvider.notifier);
    if (words.isEmpty) return search.clear();
    if (words.length < _fewestTyped) return;
    _typed = Timer(_typing, () {
      // Not once Search is out of sight, as when left meanwhile.
      if (mounted && TickerMode.valuesOf(context).enabled) search.find(words);
    });
  }

  void _submitted(String text) {
    _typed?.cancel();
    ref.read(searchProvider.notifier).submit(text);
  }

  void _clear() {
    _typed?.cancel();
    _text.clear();
    ref.read(searchProvider.notifier).clear();
    _field.requestFocus();
  }

  /// Puts the cursor in the field, with what was searched for last chosen
  /// to type over, as a keyboard shortcut asked.
  void _takeKeyboard() {
    if (!mounted) return;
    ref.read(searchFieldRequestsProvider.notifier).done();
    _field.requestFocus();
    _text.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _text.text.length,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Searched for from elsewhere, as from the library's search, or
    // cleared by leaving Search.
    ref
      ..listen(searchProvider.select((request) => request.text), (_, text) {
        if (_text.text.trim() != text) {
          _typed?.cancel();
          _text.text = text;
        }
      })
      // Left with words typed and not yet searched for, as the search is
      // left with what was: they go too.
      ..listen(selectedDestinationProvider, (before, now) {
        if (before == Destination.search &&
            now != Destination.search &&
            ref
                .read(pageStacksProvider.notifier)
                .of(Destination.search)
                .isEmpty) {
          _typed?.cancel();
          _text.clear();
        }
      });
    ref.listen(searchFieldRequestsProvider, (_, asked) {
      // Once Search is what shows: asked from another section, it is
      // still out of the keyboard's reach until the next frame.
      if (asked) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _takeKeyboard());
      }
    });

    // Searching and adding both happen on the server.
    if (!ref.watch(onlineProvider)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageTitle('Search'),
          Expanded(
            child: EmptyState(
              icon: Icons.cloud_off,
              title: 'Search needs the server',
              // A web browser keeps no downloads.
              message: ref.watch(downloadsAvailableProvider)
                  ? 'Your downloads are in the library.'
                  : 'What was saved is in your library.',
              actionLabel: 'Open your library',
              onAction: () => goToLibrary(ref),
            ),
          ),
        ],
      );
    }

    final request = ref.watch(searchProvider);
    final search = ref.read(searchProvider.notifier);
    // On its side, the field and the chips share one line.
    final oneLine = onItsSide(MediaQuery.sizeOf(context));
    final field = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: TextField(
        controller: _text,
        focusNode: _field,
        // Ready to type on arrival, but not when coming back to
        // results, where the keyboard would cover them.
        autofocus: request.text.isEmpty,
        textInputAction: TextInputAction.search,
        onChanged: _changed,
        onSubmitted: _submitted,
        decoration: InputDecoration(
          hintText: 'What do you want to listen to?',
          prefixIcon: const Icon(Icons.search),
          border: const OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.pill)),
            borderSide: BorderSide.none,
          ),
          enabledBorder: const OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.pill)),
            borderSide: BorderSide.none,
          ),
          focusedBorder: const OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.pill)),
            borderSide: BorderSide(color: Palette.text, width: 1.5),
          ),
          suffixIcon: ListenableBuilder(
            listenable: _text,
            builder: (context, _) => _text.text.isEmpty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: 'Clear',
                    icon: const Icon(Icons.close),
                    onPressed: _clear,
                  ),
          ),
        ),
      ),
    );
    final chips = FilterChips<SearchKind>(
      values: SearchKind.values,
      selected: request.kind,
      label: (kind) => kind.label,
      onSelected: search.show,
      padding: oneLine
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: Space.lg),
      oneLine: oneLine,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PageTitle('Search'),
        if (oneLine)
          Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              4,
              PageTitle.endRoom(context, 16),
              4,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) => Row(
                children: [
                  Expanded(child: field),
                  const SizedBox(width: Space.sm),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: math.max(
                        0,
                        constraints.maxWidth -
                            MediaQuery.textScalerOf(context)
                                .scale(_fieldAtLeast) -
                            Space.sm,
                      ),
                    ),
                    child: chips,
                  ),
                ],
              ),
            ),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: field,
          ),
          chips,
          const SizedBox(height: 8),
        ],
        Expanded(
          child: request.text.isEmpty
              ? _Recent(
                  onSearch: (words) {
                    _text.text = words;
                    _submitted(words);
                  },
                )
              : canAddFromLink(request.text)
              ? LinkResult(link: request.text.trim())
              : switch (request.kind) {
                  SearchKind.all => _AllResults(text: request.text),
                  SearchKind.albums => _Results(
                    results: ref.watch(albumSearchProvider(request.text)),
                    onRetry: () =>
                        ref.invalidate(albumSearchProvider(request.text)),
                    tile: (album) => _AlbumTile(album: album),
                    // Below MusicBrainz's: what YouTube Music has and it
                    // lacks, or names otherwise.
                    more: (results) => YoutubeMusicAlbumsSection(
                      albums: results.youtubeMusicAlbums,
                    ),
                    hasMore: (results) => results.youtubeMusicAlbums.isNotEmpty,
                  ),
                  SearchKind.tracks => _FoundTracks(text: request.text),
                  SearchKind.artists => _Results(
                    results: ref.watch(artistSearchProvider(request.text)),
                    onRetry: () =>
                        ref.invalidate(artistSearchProvider(request.text)),
                    tile: (artist) => _ArtistTile(artist: artist),
                  ),
                  SearchKind.playlists => _Results(
                    results: ref.watch(playlistSearchProvider(request.text)),
                    onRetry: () =>
                        ref.invalidate(playlistSearchProvider(request.text)),
                    tile: (playlist) =>
                        YoutubeMusicPlaylistTile(playlist: playlist),
                    asking: 'YouTube Music',
                  ),
                },
        ),
      ],
    );
  }
}

/// The outcome of one search: waiting, failed, nothing, or a list.
class _Results<T> extends StatelessWidget {
  const _Results({
    required this.results,
    required this.onRetry,
    required this.tile,
    this.more,
    this.hasMore,
    this.asking = 'MusicBrainz',
  });

  final AsyncValue<SearchResults<T>> results;
  final VoidCallback onRetry;
  final Widget Function(T result) tile;

  /// Who is asked, to say while waiting.
  final String asking;

  /// Under the list: results from elsewhere.
  final Widget Function(SearchResults<T> results)? more;
  final bool Function(SearchResults<T> results)? hasMore;

  @override
  Widget build(BuildContext context) {
    return results.when(
      // A search takes seconds, so asking again must be seen to do
      // something rather than leave the old answer up.
      skipLoadingOnRefresh: false,
      loading: () => _Searching(asking: asking),
      error: (error, _) => ErrorState(message: '$error', onRetry: onRetry),
      data: (results) =>
          results.items.isEmpty && !(hasMore?.call(results) ?? false)
          ? const EmptyState(
              icon: Icons.search_off,
              title: 'Nothing found',
              message: 'Check the spelling, or try fewer words.',
            )
          : ListView(
              children: [
                if (results.isPartial) const _PartialNote(),
                for (final result in results.items) tile(result),
                ?more?.call(results),
              ],
            ),
    );
  }
}

class _Searching extends StatelessWidget {
  const _Searching({this.asking = 'MusicBrainz'});

  /// Who is asked.
  final String asking;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SkeletonFill(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.lg,
              Space.sm,
              Space.lg,
              Space.sm,
            ),
            child: Text(
              'Searching $asking. This can take a few seconds.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SkeletonRows(count: 8, trailing: false),
        ],
      ),
    );
  }
}

/// Says that the results may be missing the best match, and what to do
/// about it.
class _PartialNote extends StatelessWidget {
  const _PartialNote();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 18, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              "Too many matches. If yours isn't here, add the artist's "
              'name.',
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _AlbumTile extends ConsumerWidget {
  const _AlbumTile({required this.album});

  final AlbumSearchResult album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalogId = catalogIdOf(ref, album.musicbrainzId, album.catalogId);
    final row = ListTile(
      leading: ArtTakeoff(
        size: 52,
        picture: (size, standIn) => ArtImage(
          source: ArtSource.releaseGroup(album.musicbrainzId),
          size: size,
          standIn: standIn,
        ),
      ),
      title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      // On a phone, as in a song's row, plain words: a finger meant to open
      // the album cannot open its artist's page instead.
      subtitle: PlainNames(
        plain: isPhone(context),
        child: LinkedText(
          joinParts([
            creditParts(album.artists, printed: album.artist),
            [if (album.year case final year?) LinkPart(year)],
            [if (album.kind case final kind?) LinkPart(kind)],
          ]),
        ),
      ),
      trailing: AddOrOpen(
        musicbrainzId: album.musicbrainzId,
        title: album.title,
        catalogId: catalogId,
      ),
      // The catalog's page for it if it is there, and otherwise as adding
      // it would bring it in.
      onTap: () {
        ArtTakeoff.from(context);
        openPlace(
          ref,
          AlbumPlace(catalogId: catalogId, musicbrainzId: album.musicbrainzId),
        );
      },
    );
    return switch (releasePlayable(
      context,
      ref,
      title: album.title,
      catalogId: catalogId,
      musicbrainzId: album.musicbrainzId,
    )) {
      final playable? => PlayableDrag(playable: playable, child: row),
      null => row,
    };
  }
}

/// The songs a search found, several of which can be picked to be carried
/// together, where the server can stream them.
class _FoundTracks extends ConsumerWidget {
  const _FoundTracks({required this.text});

  final String text;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final results = ref.watch(trackSearchProvider(text));
    final found = results.value?.items ?? const <TrackSearchResult>[];
    final streaming = ref.watch(canStreamProvider);
    final container = ProviderScope.containerOf(context, listen: false);
    return SongPicking(
      // A new search starts with none picked.
      key: ValueKey(text),
      count: found.length,
      keyAt: (index) => found[index],
      playableAt: (index) => streaming
          ? _foundPlayable(
              container,
              found[index],
              trackId: _foundTrackId(container.read, found[index]),
            )
          : null,
      trackIdAt: (index) => _foundTrackId(container.read, found[index]),
      child: _Results(
        results: results,
        onRetry: () => ref.invalidate(trackSearchProvider(text)),
        tile: (track) => _TrackTile(track: track, pick: track),
        // Below MusicBrainz's: what YouTube Music has and it lacks.
        more: (results) => YoutubeMusicSection(songs: results.youtubeMusic),
        hasMore: (results) => results.youtubeMusic.isNotEmpty,
      ),
    );
  }
}

/// The catalog's track for the song [track], where it has one.
String? _foundTrackId(ProviderReader read, TrackSearchResult track) =>
    read(foundTracksProvider)[recordingKey(track.musicbrainzId)]?.trackId ??
    track.trackId;

/// The song [track] as the queue would hold it.
QueueItem _foundItem(TrackSearchResult track) {
  final album = track.album;
  return QueueItem.upcoming(
    Upcoming(
      musicbrainzId: track.musicbrainzId,
      title: track.title,
      artist: track.artist,
      artists: track.artists,
      duration: track.duration,
    ),
    albumTitle: album?.title ?? '',
    albumMusicbrainzId: album?.musicbrainzId,
  );
}

/// What the song [track] is picked up as: the song as tapping it starts
/// it. [trackId] is its track, where the catalog has it.
Playable _foundPlayable(
  ProviderContainer container,
  TrackSearchResult track, {
  String? trackId,
}) {
  final item = _foundItem(track);
  return songPlayable(
    item,
    trackId: trackId,
    items: () async => [
      await container.read(playbackProvider.notifier).readyFound(track),
    ],
    // Into a queue at once, made ready as it comes up there, as the rest
    // of an album played from a search is.
    queued: () => [item],
  );
}

class _TrackTile extends ConsumerWidget {
  const _TrackTile({required this.track, this.pick});

  final TrackSearchResult track;

  /// What names it among the songs found, where several can be picked.
  final Object? pick;

  /// Plays the song at once: the server adds it as a song on its own and
  /// streams it, and the rest of its album follows.
  Future<void> _play(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(playbackProvider.notifier).playFound(track);
    } on ServerException catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Could not play "${track.title}". ${error.message}'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final streaming = ref.watch(canStreamProvider);
    final starting = ref.watch(
      startingProvider.select((id) => id == track.musicbrainzId),
    );
    final (isCurrent, playing) = ref.watch(
      playbackProvider.select((state) {
        final current = state.current;
        final isCurrent =
            current != null &&
            (current.recording == track.musicbrainzId ||
                current.track.title == track.title &&
                    current.track.artist == track.artist);
        return (isCurrent, state.playing);
      }),
    );
    final album = track.album;
    final duration = track.duration;
    final albumId = album == null
        ? null
        : catalogIdOf(ref, album.musicbrainzId, album.catalogId);
    final key = recordingKey(track.musicbrainzId);
    final trackId =
        ref.watch(foundTracksProvider.select((found) => found[key]?.trackId)) ??
        track.trackId;
    // As the queue would hold it.
    final item = _foundItem(track);
    final container = ProviderScope.containerOf(context, listen: false);
    return TrackRow(
      // Picked up, it is the song as tapping it starts it.
      drag: streaming
          ? _foundPlayable(container, track, trackId: trackId)
          : null,
      pick: pick,
      current: isCurrent,
      playing: isCurrent && playing,
      busy: starting,
      busyLabel: 'Starting ${track.title}',
      // Hearting a song the catalog has not got adds it as a song on its
      // own, as playing it does.
      favorite: FoundFavoriteButton(
        trackId: trackId,
        title: track.title,
        obtain: () async {
          final added = await ref
              .read(serverApiProvider)
              .listen(track.musicbrainzId);
          ref.read(foundTracksProvider.notifier).learn(key, (
            trackId: added.id,
            albumId: null,
          ));
          return ListedTrack(track: added);
        },
      ),
      leading: TrackCover(switch (album) {
        final album? => ArtSource.releaseGroup(album.musicbrainzId),
        null => null,
      }),
      title: track.title,
      subtitle: LinkedText(
        joinParts([
          creditParts(track.artists, printed: track.artist),
          if (album != null)
            [
              const LinkPart('on '),
              LinkPart(
                album.title,
                AlbumPlace(
                  catalogId: albumId,
                  musicbrainzId: album.musicbrainzId,
                ),
              ),
            ],
          if (duration != null) [LinkPart(formatDuration(duration))],
        ]),
      ),
      // A song comes with its album: that is what gets added.
      menu: album == null
          ? null
          : AddOrOpen(
              musicbrainzId: album.musicbrainzId,
              title: album.title,
              catalogId: albumId,
            ),
      contextMenu: (context) => songMenu(
        context,
        ref,
        item,
        album: album == null
            ? null
            : AlbumPlace(
                catalogId: albumId,
                musicbrainzId: album.musicbrainzId,
              ),
        trackId: trackId,
      ),
      // Plays straight away where the server can stream; otherwise the
      // song is reached through its album.
      onTap: streaming
          ? () => _play(context, ref)
          : album == null
          ? null
          : () => openPlace(
              ref,
              AlbumPlace(
                catalogId: albumId,
                musicbrainzId: album.musicbrainzId,
              ),
            ),
    );
  }
}

class _ArtistTile extends ConsumerWidget {
  const _ArtistTile({required this.artist});

  final ArtistSearchResult artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final about = [
      if (artist.disambiguation case final words? when words.isNotEmpty) words,
      ?artist.kind,
      ?artist.country,
    ].join(' · ');
    // A photo takes a lookup on the server, where MusicBrainz is asked one
    // question a second, so only the likeliest few matches have one.
    final likely = ref.watch(
      artistSearchProvider(ref.watch(searchProvider).text).select(
        (results) => results.value?.items.take(3).contains(artist) ?? false,
      ),
    );
    final place = ArtistPlace(
      name: artist.name,
      musicbrainzId: artist.musicbrainzId,
    );
    List<MenuEntry> menu(BuildContext context) =>
        artistMenu(context, ref, place);
    final subject = MenuSubject(
      title: artist.name,
      detail: about.isEmpty ? null : Text(about),
      art: ArtImage(
        source: likely ? ArtSource.artist(artist.musicbrainzId) : null,
        size: 44,
        icon: Icons.person,
        circle: true,
      ),
    );
    return ContextMenuArea(
      entries: menu,
      subject: subject,
      longPress: false,
      child: ListTile(
        leading: ArtTakeoff(
          size: 52,
          circle: true,
          picture: (size, standIn) => ArtImage(
            source: likely ? ArtSource.artist(artist.musicbrainzId) : null,
            size: size,
            icon: Icons.person,
            circle: true,
            standIn: standIn,
          ),
        ),
        title: Text(artist.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: about.isEmpty
            ? null
            : Text(about, maxLines: 1, overflow: TextOverflow.ellipsis),
        onTap: () {
          ArtTakeoff.from(context);
          openPlace(ref, place);
        },
        onLongPress: () =>
            showMenuAt(context, centerOf(context), menu, subject: subject),
      ),
    );
  }
}

/// The ID in the catalog of an album from a search result, or `null` if it
/// is not there. It may have been added since the search ran.
String? catalogIdOf(WidgetRef ref, String musicbrainzId, String? catalogId) {
  final import = ref.watch(
    albumImportsProvider.select((imports) => imports[musicbrainzId]),
  );
  return import is ImportDone ? import.albumId : catalogId;
}

/// The button at the end of a result: adds its album to the library, shows
/// that going on, and once it is there opens it.
class AddOrOpen extends ConsumerWidget {
  const AddOrOpen({
    super.key,
    required this.musicbrainzId,
    required this.title,
    required this.catalogId,
    this.addLabel,
  });

  final String musicbrainzId;

  /// The album's title, for messages.
  final String title;

  /// The album's ID in the catalog, or `null` if it is not there: then
  /// adding it brings it in from MusicBrainz.
  final String? catalogId;

  /// The words on the button, as at the top of an album's page; in a row of
  /// results, a quiet icon instead.
  final String? addLabel;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String message) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));

    try {
      await ref
          .read(albumImportsProvider.notifier)
          .add(musicbrainzId, catalogId: catalogId);
    } on ServerException catch (error) {
      say('Could not add "$title". ${error.message}');
      return;
    }
    // Adding a new album brings in what it is, not its audio, which only
    // matters where the server cannot stream.
    say(
      catalogId != null || ref.read(canStreamProvider)
          ? 'Added "$title" to your library.'
          : 'Added "$title". Songs play once the server has their audio.',
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final adding = ref.watch(
      albumImportsProvider.select(
        (imports) => imports[musicbrainzId] is ImportRunning,
      ),
    );
    if (adding) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: SmallSpinner(size: 24, label: 'Adding $title'),
      );
    }
    final catalogId = catalogIdOf(ref, musicbrainzId, this.catalogId);
    final colors = ModuloColors.of(context);
    void open() => openPlace(
      ref,
      AlbumPlace(catalogId: catalogId, musicbrainzId: musicbrainzId),
    );
    final addLabel = this.addLabel;
    if (catalogId != null && ref.watch(inLibraryProvider).contains(catalogId)) {
      return addLabel == null
          ? IconButton(
              tooltip: 'Open "$title"',
              onPressed: open,
              icon: Icon(Icons.check_circle, color: colors.accent),
            )
          : Tooltip(
              message: 'Open "$title"',
              child: TextButton(onPressed: open, child: const Text('Open')),
            );
    }
    return addLabel == null
        ? IconButton(
            tooltip: 'Add "$title" to your library',
            onPressed: () => _add(context, ref),
            icon: const Icon(Icons.add_circle_outline),
          )
        : Tooltip(
            message: 'Add "$title" to your library',
            child: FilledButton.tonal(
              onPressed: () => _add(context, ref),
              child: Text(addLabel),
            ),
          );
  }
}

/// What was searched for lately, to search for again, while the field is
/// empty; or what search is for, when nothing has been.
class _Recent extends ConsumerWidget {
  const _Recent({required this.onSearch});

  final ValueChanged<String> onSearch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recent = ref.watch(recentSearchesProvider);
    final change = ref.read(recentSearchesProvider.notifier);
    if (recent.isEmpty) {
      return const EmptyState(
        icon: Icons.search,
        title: 'Find music to add',
        message:
            'Search for albums, songs, artists or playlists. Add the '
            'artist to a title for the best match.',
      );
    }
    return ListView(
      children: [
        SectionTitle(
          'Recent searches',
          trailing: TextButton(
            onPressed: change.clear,
            child: const Text('Clear all'),
          ),
        ),
        for (final words in recent)
          ListTile(
            leading: const Icon(Icons.history),
            title: Text(words),
            trailing: IconButton(
              tooltip: 'Remove "$words"',
              icon: const Icon(Icons.close),
              onPressed: () => change.forget(words),
            ),
            onTap: () => onSearch(words),
          ),
      ],
    );
  }
}

/// Everything found at once: the likeliest match, large, then songs, then
/// shelves of albums and artists, each shown whole a chip away.
class _AllResults extends ConsumerWidget {
  const _AllResults({required this.text});

  final String text;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Asked for in this order, which the server asks MusicBrainz in, one
    // question at a time, as they come: the top result and the songs
    // first, the albums' shelf below them last.
    final artists = ref.watch(artistSearchProvider(text));
    final tracks = ref.watch(trackSearchProvider(text));
    final albums = ref.watch(albumSearchProvider(text));
    final search = ref.read(searchProvider.notifier);
    final all = [albums, tracks, artists];
    if (all.every((results) => results.isLoading)) return const _Searching();
    if (all.every((results) => results.hasError)) {
      return ErrorState(
        message: '${albums.error}',
        onRetry: () => search.submit(text),
      );
    }
    final foundAlbums = albums.value?.items ?? const <AlbumSearchResult>[];
    final foundTracks = tracks.value?.items ?? const <TrackSearchResult>[];
    final foundArtists = artists.value?.items ?? const <ArtistSearchResult>[];
    final fromYoutubeMusic =
        tracks.value?.youtubeMusic ?? const <YoutubeMusicSong>[];
    final albumsFromYoutubeMusic =
        albums.value?.youtubeMusicAlbums ?? const <YoutubeMusicAlbum>[];
    if (all.every((results) => results.hasValue) &&
        foundAlbums.isEmpty &&
        foundTracks.isEmpty &&
        foundArtists.isEmpty &&
        fromYoutubeMusic.isEmpty &&
        albumsFromYoutubeMusic.isEmpty) {
      return const EmptyState(
        icon: Icons.search_off,
        title: 'Nothing found',
        message: 'Check the spelling, or try fewer words.',
      );
    }
    // An artist of just that name, else the first album, else the first
    // artist.
    final named = foundArtists
        .where((artist) => artist.name.toLowerCase() == text.toLowerCase())
        .firstOrNull;
    final Widget? top = switch ((named, foundAlbums, foundArtists)) {
      (final artist?, _, _) => _TopArtist(artist: artist),
      (null, [final album, ...], _) => _TopAlbum(album: album),
      (null, [], [final artist, ...]) => _TopArtist(artist: artist),
      _ => null,
    };
    final songs = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          'Songs',
          trailing: foundTracks.length > 4
              ? TextButton(
                  onPressed: () => search.show(SearchKind.tracks),
                  child: const Text('Show all'),
                )
              : null,
        ),
        if (tracks.isLoading) const SkeletonRows(count: 4),
        for (final track in foundTracks.take(4)) _TrackTile(track: track),
      ],
    );
    return ListView(
      padding: const EdgeInsets.only(bottom: Space.xl),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final wide = settledWidth(context, constraints.maxWidth) >= 840;
            final topResult = top == null
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SectionTitle('Top result'),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.lg,
                        ),
                        child: top,
                      ),
                    ],
                  );
            if (!wide || topResult == null) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [?topResult, songs],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 420, child: topResult),
                Expanded(child: songs),
              ],
            );
          },
        ),
        YoutubeMusicSection(songs: fromYoutubeMusic, limit: 4),
        if (foundAlbums.isNotEmpty)
          Shelf(
            title: 'Albums',
            action: TextButton(
              onPressed: () => search.show(SearchKind.albums),
              child: const Text('Show all'),
            ),
            count: foundAlbums.length,
            tile: (index) {
              final album = foundAlbums[index];
              return AlbumCover(
                title: album.title,
                detail: [?album.year, album.artist].join(' · '),
                musicbrainzId: album.musicbrainzId,
                catalogId: album.catalogId,
              );
            },
          ),
        // Apart, as MusicBrainz may have the same album by another name.
        if (albumsFromYoutubeMusic.isNotEmpty)
          Shelf(
            title: 'Albums on YouTube Music',
            action: TextButton(
              onPressed: () => search.show(SearchKind.albums),
              child: const Text('Show all'),
            ),
            count: albumsFromYoutubeMusic.length,
            tile: (index) =>
                YoutubeMusicAlbumCover(album: albumsFromYoutubeMusic[index]),
          ),
        if (foundArtists.isNotEmpty)
          Shelf(
            title: 'Artists',
            action: TextButton(
              onPressed: () => search.show(SearchKind.artists),
              child: const Text('Show all'),
            ),
            count: foundArtists.length,
            tile: (index) =>
                _ArtistCover(artist: foundArtists[index], photo: index < 3),
          ),
      ],
    );
  }
}

/// The likeliest match, large: an album.
class _TopAlbum extends ConsumerWidget {
  const _TopAlbum({required this.album});

  final AlbumSearchResult album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalogId = catalogIdOf(ref, album.musicbrainzId, album.catalogId);
    final card = _TopCard(
      art: ArtTakeoff(
        size: 96,
        picture: (size, standIn) => ArtImage(
          source: ArtSource.releaseGroup(album.musicbrainzId),
          size: size,
          standIn: standIn,
        ),
      ),
      title: album.title,
      kind: [album.kind ?? 'Album', album.artist].join(' · '),
      trailing: AddOrOpen(
        musicbrainzId: album.musicbrainzId,
        title: album.title,
        catalogId: catalogId,
      ),
      onTap: () {
        ArtTakeoff.from(context);
        openPlace(
          ref,
          AlbumPlace(catalogId: catalogId, musicbrainzId: album.musicbrainzId),
        );
      },
    );
    return switch (releasePlayable(
      context,
      ref,
      title: album.title,
      catalogId: catalogId,
      musicbrainzId: album.musicbrainzId,
    )) {
      final playable? => PlayableDrag(playable: playable, child: card),
      null => card,
    };
  }
}

/// The likeliest match, large: an artist.
class _TopArtist extends ConsumerWidget {
  const _TopArtist({required this.artist});

  final ArtistSearchResult artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _TopCard(
    art: ArtTakeoff(
      size: 96,
      circle: true,
      picture: (size, standIn) => ArtImage(
        source: ArtSource.artist(artist.musicbrainzId),
        size: size,
        circle: true,
        icon: Icons.person,
        standIn: standIn,
      ),
    ),
    title: artist.name,
    kind: 'Artist',
    onTap: () {
      ArtTakeoff.from(context);
      openPlace(
        ref,
        ArtistPlace(name: artist.name, musicbrainzId: artist.musicbrainzId),
      );
    },
  );
}

class _TopCard extends StatelessWidget {
  const _TopCard({
    required this.art,
    required this.title,
    required this.kind,
    required this.onTap,
    this.trailing,
  });

  final Widget art;
  final String title;
  final String kind;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: ModuloColors.of(context).raised,
      borderRadius: BorderRadius.circular(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(Space.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              art,
              const SizedBox(height: Space.lg),
              Text(
                title,
                style: theme.textTheme.headlineMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: Space.xs),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      kind,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: ModuloColors.of(context).textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// An artist found, as a round photo on the artists shelf. A photo takes a
/// lookup on the server, so only the likeliest few have one.
class _ArtistCover extends ConsumerWidget {
  const _ArtistCover({required this.artist, required this.photo});

  final ArtistSearchResult artist;
  final bool photo;

  @override
  Widget build(BuildContext context, WidgetRef ref) => CoverTile(
    art: photo ? ArtSource.artist(artist.musicbrainzId) : null,
    icon: Icons.person,
    circle: true,
    title: artist.name,
    titleLines: 1,
    detail: 'Artist',
    onTap: () => openPlace(
      ref,
      ArtistPlace(name: artist.name, musicbrainzId: artist.musicbrainzId),
    ),
  );
}
