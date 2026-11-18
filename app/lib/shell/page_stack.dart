import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/artist/artist_screen.dart';
import 'package:modulo/features/library/album_page.dart';
import 'package:modulo/features/library/favourites_view.dart';
import 'package:modulo/features/library/playlists_view.dart';
import 'package:modulo/features/search/album_preview_page.dart';
import 'package:modulo/features/search/search.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/features/settings/settings_page.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/destination.dart';

/// A page that can be opened on top of a section: an album, an artist or a
/// playlist.
@immutable
sealed class Place {
  const Place();
}

/// An album, in the library or not. At least one of the two is set.
final class AlbumPlace extends Place {
  const AlbumPlace({this.catalogId, this.musicbrainzId})
    : assert(catalogId != null || musicbrainzId != null);

  /// The album in the library.
  final String? catalogId;

  /// Its MusicBrainz release group, by which an album not in the library
  /// is looked at.
  final String? musicbrainzId;

  @override
  bool operator ==(Object other) =>
      other is AlbumPlace &&
      other.catalogId == catalogId &&
      other.musicbrainzId == musicbrainzId;

  @override
  int get hashCode => Object.hash(AlbumPlace, catalogId, musicbrainzId);
}

/// An artist. At least one of the two IDs is set.
final class ArtistPlace extends Place {
  const ArtistPlace({required this.name, this.catalogId, this.musicbrainzId})
    : assert(catalogId != null || musicbrainzId != null);

  /// The artist of a credit, if it leads anywhere.
  static ArtistPlace? of(ArtistCredit credit) => credit.canOpen
      ? ArtistPlace(
          name: credit.name,
          catalogId: credit.artistId,
          musicbrainzId: credit.musicbrainzId,
        )
      : null;

  /// Shown while the page loads, and for an artist only the library knows.
  final String name;
  final String? catalogId;

  /// What their page in MusicBrainz is found by. `null` for an artist only
  /// the library knows, as of music from the server's own folder.
  final String? musicbrainzId;

  // The same artist whatever name they were credited by.
  @override
  bool operator ==(Object other) =>
      other is ArtistPlace &&
      (musicbrainzId != null
          ? other.musicbrainzId == musicbrainzId
          : other.musicbrainzId == null && other.catalogId == catalogId);

  @override
  int get hashCode => Object.hash(ArtistPlace, musicbrainzId ?? catalogId);
}

/// The signed-in person's favourite songs.
final class FavouritesPlace extends Place {
  const FavouritesPlace();

  @override
  bool operator ==(Object other) => other is FavouritesPlace;

  @override
  int get hashCode => (FavouritesPlace).hashCode;
}

/// Settings: the account, the server, downloads, and for administrators,
/// accounts and where audio comes from.
final class SettingsPlace extends Place {
  const SettingsPlace();

  @override
  bool operator ==(Object other) => other is SettingsPlace;

  @override
  int get hashCode => (SettingsPlace).hashCode;
}

final class PlaylistPlace extends Place {
  const PlaylistPlace(this.id);

  final String id;

  @override
  bool operator ==(Object other) => other is PlaylistPlace && other.id == id;

  @override
  int get hashCode => Object.hash(PlaylistPlace, id);
}

/// What each section has opened on top of itself, most recent last. Each
/// section keeps its own, so going elsewhere and back finds it as it was.
/// Whoever signs in next starts afresh.
class PageStacks extends Notifier<Map<Destination, List<Place>>> {
  @override
  Map<Destination, List<Place>> build() {
    ref.watch(sessionProvider.select((session) => session.value?.identity));
    return const {};
  }

  List<Place> of(Destination section) => state[section] ?? const [];

  /// Opens [place] on top of [section]. Opening what is already on top
  /// changes nothing.
  void push(Destination section, Place place) {
    final stack = of(section);
    if (stack.lastOrNull == place) return;
    state = {
      ...state,
      section: [...stack, place],
    };
  }

  /// Goes back to what was under the page on top of [section].
  void pop(Destination section) {
    final stack = of(section);
    if (stack.isEmpty) return;
    state = {...state, section: stack.sublist(0, stack.length - 1)};
  }

  /// Goes back to [section]'s own page.
  void popToRoot(Destination section) {
    if (of(section).isEmpty) return;
    state = {...state}..remove(section);
  }

  /// Takes [place] out of every section, as when a playlist is deleted.
  void forget(Place place) {
    state = {
      for (final MapEntry(key: section, value: stack) in state.entries)
        section: [
          for (final open in stack)
            if (open != place) open,
        ],
    };
  }
}

final pageStacksProvider =
    NotifierProvider<PageStacks, Map<Destination, List<Place>>>(PageStacks.new);

/// Opens [place] on top of the section on screen.
void openPlace(WidgetRef ref, Place place) {
  final section = ref.read(selectedDestinationProvider);
  ref.read(pageStacksProvider.notifier).push(section, place);
}

/// Opens [place] in the library, whatever is on screen: what the sidebar's
/// list of the library opens.
void openInLibrary(WidgetRef ref, Place place) {
  ref.read(pageStacksProvider.notifier).push(Destination.library, place);
  ref.read(selectedDestinationProvider.notifier).select(Destination.library);
}

/// Shows Search's own page, ready to type in.
void goToSearch(WidgetRef ref) {
  ref.read(pageStacksProvider.notifier).popToRoot(Destination.search);
  ref.read(selectedDestinationProvider.notifier).select(Destination.search);
  ref.read(searchFieldRequestsProvider.notifier).request();
}

/// Shows the library's own page.
void goToLibrary(WidgetRef ref) {
  ref.read(pageStacksProvider.notifier).popToRoot(Destination.library);
  ref.read(selectedDestinationProvider.notifier).select(Destination.library);
}

/// Goes back from the page on top of the section on screen.
void goBack(WidgetRef ref) => ref
    .read(pageStacksProvider.notifier)
    .pop(ref.read(selectedDestinationProvider));

/// Shows [section]'s own page, [root], or what has been opened on top of it.
/// The root is kept while something is on top, so that coming back finds it
/// scrolled where it was.
class SectionHost extends ConsumerWidget {
  const SectionHost({super.key, required this.section, required this.root});

  final Destination section;
  final Widget root;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final top = ref.watch(
      pageStacksProvider.select((stacks) => stacks[section]?.lastOrNull),
    );
    return PopScope(
      // The system back gesture goes back a page before it leaves.
      canPop: top == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(pageStacksProvider.notifier).pop(section);
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: top != null,
            child: TickerMode(enabled: top == null, child: root),
          ),
          // Keyed so that going from one album straight to another starts
          // a fresh page.
          if (top != null) PlaceView(key: ValueKey(top), place: top),
        ],
      ),
    );
  }
}

/// The page for [place].
class PlaceView extends StatelessWidget {
  const PlaceView({super.key, required this.place});

  final Place place;

  @override
  Widget build(BuildContext context) => switch (place) {
    final AlbumPlace album => AlbumScreen(place: album),
    final ArtistPlace artist => ArtistScreen(place: artist),
    PlaylistPlace(:final id) => PlaylistPage(playlistId: id),
    FavouritesPlace() => const FavouritesPage(),
    SettingsPlace() => const SettingsPage(),
  };
}

/// An album: its page in the library if it is there, and otherwise as
/// adding it would bring it in. Adding it from here, or finding it was added
/// meanwhile, turns the one into the other.
class AlbumScreen extends ConsumerWidget {
  const AlbumScreen({super.key, required this.place});

  final AlbumPlace place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final musicbrainzId = place.musicbrainzId;
    final catalogId =
        place.catalogId ??
        catalogIdOf(
          ref,
          musicbrainzId!,
          ref.watch(albumPreviewProvider(musicbrainzId)).value?.catalogId,
        );
    return catalogId != null
        ? AlbumPage(key: ValueKey(catalogId), albumId: catalogId)
        : AlbumPreviewPage(musicbrainzId: musicbrainzId!);
  }
}
