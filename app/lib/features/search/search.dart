import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/page_stack.dart';

/// What a search looks for: everything, or one kind.
enum SearchKind {
  all('All'),
  albums('Albums'),
  tracks('Songs'),
  artists('Artists'),
  playlists('Playlists');

  const SearchKind(this.label);

  final String label;
}

/// The search on screen: the words last searched for, and what kind of thing
/// is being looked for.
class SearchRequest {
  const SearchRequest({this.text = '', this.kind = SearchKind.all});

  /// Empty until something has been searched for.
  final String text;
  final SearchKind kind;
}

/// Holds the search on screen.
///
/// Held in a provider rather than in the page so that a search and its
/// results are still there under what is opened from them. Leaving Search's
/// own page for another section ends it: Search starts afresh on the way
/// back.
class Search extends Notifier<SearchRequest> {
  /// The words last searched for with the keyboard's search key, rather
  /// than as they were typed.
  String? _entered;

  @override
  SearchRequest build() {
    // A search belongs to whoever made it.
    ref.watch(serverApiProvider);
    _entered = null;
    ref
      ..listen(selectedDestinationProvider, (before, now) {
        // Left from its own page; from something opened from what it found,
        // going back on return still leads to the rest.
        if (before == Destination.search &&
            now != Destination.search &&
            ref
                .read(pageStacksProvider.notifier)
                .of(Destination.search)
                .isEmpty) {
          _entered = null;
          _show(const SearchRequest());
        }
      })
      // Something found was opened: the words found what was wanted, and
      // are kept to search for again.
      ..listen(
        pageStacksProvider.select(
          (stacks) => stacks[Destination.search]?.length ?? 0,
        ),
        (before, now) {
          if (now > (before ?? 0) && state.text.isNotEmpty) {
            ref.read(recentSearchesProvider.notifier).remember(state.text);
          }
        },
      );
    return const SearchRequest();
  }

  /// Searches for [text], and remembers it to search for again. Searching
  /// with the key for the same words again asks afresh; but not for words
  /// already found as they were typed, which is the same search.
  void submit(String text) {
    final words = text.trim();
    if (words.isEmpty) return;
    if (words == state.text && words == _entered) {
      ref.invalidate(albumSearchProvider(words));
      ref.invalidate(trackSearchProvider(words));
      ref.invalidate(artistSearchProvider(words));
      ref.invalidate(playlistSearchProvider(words));
    }
    _entered = words;
    _show(SearchRequest(text: words, kind: state.kind));
    ref.read(recentSearchesProvider.notifier).remember(words);
  }

  /// Searches for [text] as it is typed, once typing pauses: as [submit]
  /// does, but not remembering what may be half a word, nor asking again
  /// for what is already found.
  void find(String text) {
    final words = text.trim();
    if (words.isEmpty) return clear();
    if (words != state.text) {
      _show(SearchRequest(text: words, kind: state.kind));
    }
  }

  /// Forgets the words searched for, and what they found.
  void clear() {
    _entered = null;
    _show(SearchRequest(kind: state.kind));
  }

  void show(SearchKind kind) =>
      state = SearchRequest(text: state.text, kind: kind);

  /// Searches as [next] says. What is still being found for other words
  /// than those searched for before is called off, so that the server stops
  /// asking MusicBrainz for it, one question a second, and gets on to these.
  /// What was found is kept.
  void _show(SearchRequest next) {
    final before = state.text;
    state = next;
    if (before.isEmpty || before == next.text) return;
    for (final search in <FutureProvider<Object?>>[
      albumSearchProvider(before),
      trackSearchProvider(before),
      artistSearchProvider(before),
      playlistSearchProvider(before),
    ]) {
      if (ref.read(search.exists) && ref.read(search).isLoading) {
        ref.invalidate(search);
      }
    }
  }
}

final searchProvider = NotifierProvider<Search, SearchRequest>(Search.new);

/// Whether the search field has been asked to take the keyboard, as by
/// Ctrl+F, and has not yet: the search page puts the cursor in it, now or
/// as soon as it is shown.
class SearchFieldRequests extends Notifier<bool> {
  @override
  bool build() => false;

  void request() => state = true;

  /// Called by the search page once the cursor is in the field.
  void done() => state = false;
}

final searchFieldRequestsProvider = NotifierProvider<SearchFieldRequests, bool>(
  SearchFieldRequests.new,
);

/// What the signed-in person searched for lately, newest first: offered
/// again while the search field is empty. Kept on the device with what
/// else is theirs, so it goes when they sign out.
class RecentSearches extends Notifier<List<String>> {
  static const _document = 'recent-searches';
  static const _most = 10;

  @override
  List<String> build() {
    // Whoever is signed in has their own.
    ref.watch(serverApiProvider);
    _load();
    return const [];
  }

  Future<void> _load() async {
    final saved = await ref.read(offlineStoreProvider).readDocument(_document);
    final words = [
      for (final item in saved?['words'] as List<dynamic>? ?? const [])
        if (item is String) item,
    ];
    // Unless something was searched for while it loaded.
    if (ref.mounted && state.isEmpty) state = words;
  }

  void remember(String words) {
    state = [
      words,
      for (final earlier in state)
        if (earlier.toLowerCase() != words.toLowerCase()) earlier,
    ].take(_most).toList();
    _save();
  }

  void forget(String words) {
    state = [
      for (final earlier in state)
        if (earlier != words) earlier,
    ];
    _save();
  }

  void clear() {
    state = const [];
    _save();
  }

  void _save() => unawaited(
    ref.read(offlineStoreProvider).writeDocument(_document, {'words': state}),
  );
}

final recentSearchesProvider = NotifierProvider<RecentSearches, List<String>>(
  RecentSearches.new,
);

// Results are kept for as long as the sign-in lasts, so that switching
// between albums and songs, or leaving the section and coming back, does not
// ask MusicBrainz for the same thing twice. It answers slowly, and the server
// may ask it only one question a second. What is still being found for words
// no longer searched for is called off: see [Search].

/// Asks for a search's results with [ask], and stops asking once the
/// search is called off.
Future<T> _searched<T>(Ref ref, Future<T> Function(Future<void> callOff) ask) {
  final callOff = Completer<void>();
  ref.onDispose(() {
    if (!callOff.isCompleted) callOff.complete();
  });
  return ask(callOff.future);
}

final albumSearchProvider =
    FutureProvider.family<SearchResults<AlbumSearchResult>, String>(
      (ref, text) => _searched(
        ref,
        (callOff) =>
            ref.watch(serverApiProvider).searchAlbums(text, callOff: callOff),
      ),
    );

final trackSearchProvider =
    FutureProvider.family<SearchResults<TrackSearchResult>, String>(
      (ref, text) => _searched(
        ref,
        (callOff) =>
            ref.watch(serverApiProvider).searchTracks(text, callOff: callOff),
      ),
    );

final artistSearchProvider =
    FutureProvider.family<SearchResults<ArtistSearchResult>, String>(
      (ref, text) => _searched(
        ref,
        (callOff) =>
            ref.watch(serverApiProvider).searchArtists(text, callOff: callOff),
      ),
    );

/// YouTube Music's playlists, asked for only once their tab is shown.
final playlistSearchProvider =
    FutureProvider.family<SearchResults<YoutubeMusicPlaylist>, String>(
      (ref, text) => _searched(
        ref,
        (callOff) => ref
            .watch(serverApiProvider)
            .searchPlaylists(text, callOff: callOff),
      ),
    );

/// Where adding an album to the library has got to.
sealed class AlbumImport {
  const AlbumImport();
}

class ImportRunning extends AlbumImport {
  const ImportRunning();
}

class ImportDone extends AlbumImport {
  const ImportDone(this.albumId);

  /// The album's ID in the library.
  final String albumId;
}

/// Adds albums found by searching to the library, and remembers which have
/// been added, by MusicBrainz ID, so that search results fetched earlier can
/// show where in the catalog they went.
class AlbumImports extends Notifier<Map<String, AlbumImport>> {
  @override
  Map<String, AlbumImport> build() {
    ref.watch(serverApiProvider);
    return const {};
  }

  /// Adds the album to the library and returns its catalog ID: at once if
  /// the catalog has it already, as [catalogId], and otherwise from
  /// MusicBrainz. Throws a `ServerException` if the server could not.
  Future<String> add(String musicbrainzId, {String? catalogId}) async {
    final api = ref.read(serverApiProvider);
    _set(musicbrainzId, const ImportRunning());
    final String albumId;
    try {
      if (catalogId != null) {
        await api.saveAlbum(catalogId);
        albumId = catalogId;
      } else {
        albumId = (await api.importAlbum(musicbrainzId)).id;
      }
    } catch (_) {
      if (_stillSignedInTo(api)) _set(musicbrainzId, null);
      rethrow;
    }
    if (_stillSignedInTo(api)) {
      _set(musicbrainzId, ImportDone(albumId));
      ref.read(libraryEditorProvider).added(albumId);
    }
    return albumId;
  }

  /// Whether the sign-in that started an import is still the current one.
  /// If not, its outcome is no business of whoever is signed in now.
  bool _stillSignedInTo(Object api) =>
      ref.mounted && identical(ref.read(serverApiProvider), api);

  void _set(String musicbrainzId, AlbumImport? import) {
    final imports = {...state};
    if (import == null) {
      imports.remove(musicbrainzId);
    } else {
      imports[musicbrainzId] = import;
    }
    state = imports;
  }
}

final albumImportsProvider =
    NotifierProvider<AlbumImports, Map<String, AlbumImport>>(AlbumImports.new);
