import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/features/search/album_preview_page.dart';
import 'package:modulo/features/search/search.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/widgets/art_placeholder.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/format.dart';

/// Finds albums and songs on MusicBrainz, to look at, play and add to the
/// library.
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  late final _text = TextEditingController(text: ref.read(searchProvider).text);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Searching and adding both happen on the server.
    if (!ref.watch(onlineProvider)) {
      return const EmptyState(
        icon: Icons.cloud_off,
        title: 'Search needs the server',
        message:
            'Music is found and added on the server. What is saved on this '
            'device is in the library.',
      );
    }

    // An album found, looked at without adding it, in place of the results.
    final preview = ref.watch(
      openPreviewsProvider.select((open) => open[Destination.search]),
    );
    if (preview != null) {
      return AlbumPreviewPage(
        key: ValueKey(preview),
        musicbrainzId: preview,
        section: Destination.search,
        backTooltip: 'Back to search',
      );
    }

    final request = ref.watch(searchProvider);
    final search = ref.read(searchProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: TextField(
              controller: _text,
              // Ready to type on arrival, but not when coming back to
              // results, where the keyboard would cover them.
              autofocus: request.text.isEmpty,
              textInputAction: TextInputAction.search,
              onSubmitted: search.submit,
              decoration: InputDecoration(
                hintText: 'Album, song or artist',
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
                suffixIcon: ListenableBuilder(
                  listenable: _text,
                  builder: (context, _) => _text.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: 'Clear',
                          icon: const Icon(Icons.close),
                          onPressed: _text.clear,
                        ),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<SearchKind>(
            showSelectedIcon: false,
            segments: [
              for (final kind in SearchKind.values)
                ButtonSegment(value: kind, label: Text(kind.label)),
            ],
            selected: {request.kind},
            onSelectionChanged: (selection) => search.show(selection.single),
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: request.text.isEmpty
              ? const EmptyState(
                  icon: Icons.search,
                  title: 'Find music to add',
                  message:
                      'Search for an album, a song or an artist. A title '
                      'with its artist finds the right one fastest.',
                )
              : switch (request.kind) {
                  SearchKind.albums => _Results(
                    results: ref.watch(albumSearchProvider(request.text)),
                    onRetry: () =>
                        ref.invalidate(albumSearchProvider(request.text)),
                    tile: (album) => _AlbumTile(album: album),
                  ),
                  SearchKind.tracks => _Results(
                    results: ref.watch(trackSearchProvider(request.text)),
                    onRetry: () =>
                        ref.invalidate(trackSearchProvider(request.text)),
                    tile: (track) => _TrackTile(track: track),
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
  });

  final AsyncValue<SearchResults<T>> results;
  final VoidCallback onRetry;
  final Widget Function(T result) tile;

  @override
  Widget build(BuildContext context) {
    return results.when(
      // A search takes seconds, so asking again must be seen to do
      // something rather than leave the old answer up.
      skipLoadingOnRefresh: false,
      loading: () => const _Searching(),
      error: (error, _) => ErrorState(message: '$error', onRetry: onRetry),
      data: (results) => results.items.isEmpty
          ? const EmptyState(
              icon: Icons.search_off,
              title: 'Nothing found',
              message: 'Check the spelling, or try fewer words.',
            )
          : ListView(
              children: [
                if (results.isPartial) const _PartialNote(),
                for (final result in results.items) tile(result),
              ],
            ),
    );
  }
}

class _Searching extends StatelessWidget {
  const _Searching();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(
            'Asking MusicBrainz. This can take a few seconds.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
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
              'Too many matches to check them all. If what you want is not '
              'here, add the artist\'s name.',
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
    final albumId = libraryIdOf(ref, album.musicbrainzId, album.catalogId);
    return ListTile(
      leading: const ArtPlaceholder(icon: Icons.album),
      title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [album.artist, ?album.year, ?album.kind].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: AddOrOpen(
        musicbrainzId: album.musicbrainzId,
        title: album.title,
        albumId: albumId,
        addLabel: 'Add',
      ),
      // In the library if it is there, and otherwise without adding it.
      onTap: () => openAlbum(
        ref,
        Destination.search,
        musicbrainzId: album.musicbrainzId,
        libraryId: albumId,
      ),
    );
  }
}

class _TrackTile extends ConsumerWidget {
  const _TrackTile({required this.track});

  final TrackSearchResult track;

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
    final isCurrent = ref.watch(
      playbackProvider.select(
        (state) =>
            state.current != null &&
            (state.current!.recording == track.musicbrainzId ||
                state.current!.track.title == track.title &&
                    state.current!.track.artist == track.artist),
      ),
    );
    final album = track.album;
    final duration = track.duration;
    final albumId = album == null
        ? null
        : libraryIdOf(ref, album.musicbrainzId, album.catalogId);
    return ListTile(
      selected: isCurrent,
      leading: starting
          ? SizedBox.square(
              dimension: 40,
              child: Center(
                child: SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    semanticsLabel: 'Starting ${track.title}',
                  ),
                ),
              ),
            )
          : const ArtPlaceholder(icon: Icons.music_note),
      title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          track.artist,
          if (album != null) 'on ${album.title}',
          if (duration != null) formatDuration(duration),
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      // A song comes with its album: that is what gets added.
      trailing: album == null
          ? null
          : AddOrOpen(
              musicbrainzId: album.musicbrainzId,
              title: album.title,
              albumId: albumId,
              addLabel: 'Add album',
            ),
      // Plays straight away where the server can stream; otherwise the
      // song is reached through its album.
      onTap: streaming
          ? () => _play(context, ref)
          : album == null
          ? null
          : () => openAlbum(
              ref,
              Destination.search,
              musicbrainzId: album.musicbrainzId,
              libraryId: albumId,
            ),
    );
  }
}

/// The ID in the library of an album from a search result, or `null` if it
/// is not there. It may have been added since the search ran.
String? libraryIdOf(WidgetRef ref, String musicbrainzId, String? catalogId) {
  final import = ref.watch(
    albumImportsProvider.select((imports) => imports[musicbrainzId]),
  );
  return import is ImportDone ? import.albumId : catalogId;
}

void openInLibrary(WidgetRef ref, String albumId) {
  // Among the albums, so that going back from it leads to them.
  ref.read(libraryViewProvider.notifier).show(LibraryView.albums);
  ref.read(openPlaylistProvider.notifier).close();
  ref.read(openAlbumProvider.notifier).open(albumId);
  ref.read(selectedDestinationProvider.notifier).select(Destination.library);
}

/// The button at the end of a result: adds its album to the library, shows
/// that going on, and afterwards opens the album there.
class AddOrOpen extends ConsumerWidget {
  const AddOrOpen({
    super.key,
    required this.musicbrainzId,
    required this.title,
    required this.albumId,
    required this.addLabel,
  });

  final String musicbrainzId;

  /// The album's title, for messages.
  final String title;

  /// The album's ID in the library, or `null` if it is not there.
  final String? albumId;
  final String addLabel;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String message) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));

    try {
      await ref.read(albumImportsProvider.notifier).add(musicbrainzId);
    } on ServerException catch (error) {
      say('Could not add "$title". ${error.message}');
      return;
    }
    // Adding brings in what the album is, not its audio, which only matters
    // where the server cannot stream.
    say(
      ref.read(canStreamProvider)
          ? 'Added "$title" to the library.'
          : 'Added "$title". Its tracks play once the server has their audio.',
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
        child: SizedBox.square(
          dimension: 24,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            semanticsLabel: 'Adding $title',
          ),
        ),
      );
    }
    final albumId = this.albumId;
    if (albumId != null) {
      return Tooltip(
        message: 'Open "$title" in the library',
        child: TextButton(
          onPressed: () => openInLibrary(ref, albumId),
          child: const Text('Open'),
        ),
      );
    }
    return Tooltip(
      message: 'Add "$title" to the library',
      child: FilledButton.tonal(
        onPressed: () => _add(context, ref),
        child: Text(addLabel),
      ),
    );
  }
}
