import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/features/search/youtube_music_lists.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';

/// An artist's page, from MusicBrainz, by their MusicBrainz ID.
final artistPageProvider = FutureProvider.family<ArtistPage, String>(
  (ref, musicbrainzId) =>
      ref.watch(serverApiProvider).artistPage(musicbrainzId),
);

/// What YouTube Music has of an artist's that MusicBrainz does not list, by
/// their ID in the catalog.
final artistOnYoutubeMusicProvider =
    FutureProvider.family<ArtistOnYoutubeMusic, String>(
      (ref, artistId) =>
          ref.watch(serverApiProvider).artistOnYoutubeMusic(artistId),
    );

/// What YouTube Music has of the catalog artist [artistId]'s, while online:
/// nothing until the server says, or if it cannot.
({List<YoutubeMusicAlbum> albums, bool asking}) _onYoutubeMusic(
  WidgetRef ref,
  String? artistId,
) {
  if (artistId == null || !ref.watch(onlineProvider)) {
    return (albums: const [], asking: false);
  }
  final found = ref.watch(artistOnYoutubeMusicProvider(artistId));
  return (albums: found.value?.albums ?? const [], asking: found.isLoading);
}

/// The sections an artist's releases are shown in, in order.
enum ReleaseSection {
  albums('Albums'),
  singles('Singles and EPs'),
  live('Live'),
  compilations('Compilations'),
  other('Other releases');

  const ReleaseSection(this.title);

  final String title;

  static ReleaseSection of(ArtistRelease release) {
    final secondary = release.secondaryKinds;
    if (secondary.contains('Live')) return live;
    if (secondary.contains('Compilation')) return compilations;
    // Soundtracks, remixes, demos, interviews, ...
    if (secondary.isNotEmpty) return other;
    return switch (release.kind) {
      'Album' => albums,
      'Single' || 'EP' => singles,
      _ => other,
    };
  }
}

/// Who an artist is, everything they have released, and their songs most
/// played here. For an artist MusicBrainz does not know, or while the server
/// cannot be reached, what the library has of theirs.
class ArtistScreen extends ConsumerWidget {
  const ArtistScreen({super.key, required this.place});

  final ArtistPlace place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final musicbrainzId = place.musicbrainzId;
    if (musicbrainzId == null) return _FromLibrary(place: place);
    // Offline, the page is shown as it was if it was seen before, and the
    // server is not asked for it otherwise.
    final online = ref.watch(onlineProvider);
    final provider = artistPageProvider(musicbrainzId);
    if (!online && !ref.watch(provider.exists)) {
      return _FromLibrary(place: place);
    }
    final page = ref.watch(provider);
    if (!online && !page.hasValue) return _FromLibrary(place: place);
    return page.when(
      loading: () => _Scaffold(
        name: place.name,
        musicbrainzId: musicbrainzId,
        heading: _Heading(name: place.name, musicbrainzId: musicbrainzId),
        slivers: const [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [SkeletonRows(count: 5), SkeletonShelves(count: 1)],
            ),
          ),
        ],
      ),
      error: (error, _) => _Scaffold(
        name: place.name,
        musicbrainzId: musicbrainzId,
        heading: _Heading(name: place.name, musicbrainzId: musicbrainzId),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: ErrorState(
              message: '$error',
              onRetry: () => ref.invalidate(artistPageProvider(musicbrainzId)),
            ),
          ),
        ],
      ),
      data: (page) => _Discography(page: page),
    );
  }
}

class _Discography extends ConsumerStatefulWidget {
  const _Discography({required this.page});

  final ArtistPage page;

  @override
  ConsumerState<_Discography> createState() => _DiscographyState();
}

class _DiscographyState extends ConsumerState<_Discography> {
  /// The kind of release shown; their albums unless chosen otherwise.
  ReleaseSection? _section;

  /// Whether every release of that kind is shown, rather than a shelf.
  bool _all = false;

  /// Whether ten of their popular songs are shown, rather than five.
  bool _morePopular = false;

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    final sections = <ReleaseSection, List<ArtistRelease>>{};
    for (final release in page.releases) {
      sections.putIfAbsent(ReleaseSection.of(release), () => []).add(release);
    }
    final kinds = [
      for (final section in ReleaseSection.values)
        if (sections.containsKey(section)) section,
    ];
    final section = _section != null && sections.containsKey(_section)
        ? _section!
        : kinds.firstOrNull;
    final releases = section == null
        ? const <ArtistRelease>[]
        : sections[section]!;
    final popular = page.popular.take(_morePopular ? 10 : 5).toList();
    final youtubeMusic = _onYoutubeMusic(ref, page.catalogId);
    final player = ref.read(playbackProvider.notifier);
    void playPopular(int index) => player.playList([
      for (final listed in popular) QueueItem.listed(listed),
    ], startAt: index);
    final chips = FilterChips<ReleaseSection>(
      values: kinds,
      selected: section ?? ReleaseSection.albums,
      label: (section) => section.title,
      onSelected: (chosen) => setState(() => _section = chosen),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    );
    final showAll = TextButton(
      onPressed: () => setState(() => _all = !_all),
      child: Text(_all ? 'Show less' : 'Show all'),
    );
    return _Scaffold(
      name: page.name,
      musicbrainzId: page.musicbrainzId,
      heading: _Heading(
        name: page.name,
        musicbrainzId: page.musicbrainzId,
        actions: [
          if (page.popular.isNotEmpty)
            PlayButton(
              tooltip: 'Play their popular songs',
              onPressed: () => playPopular(0),
            ),
          _FollowButton(page: page),
          _ArtistMenu(page: page),
        ],
        details: [
          ?page.kind,
          ?page.country,
          ?_years(page.kind, page.begin, page.end),
        ],
        disambiguation: page.disambiguation,
      ),
      slivers: [
        if (popular.isNotEmpty) ...[
          const _SectionTitle('Popular here'),
          SliverList.builder(
            itemCount: popular.length,
            itemBuilder: (context, index) => ListedTrackTile(
              listed: popular[index],
              onPlay: () => playPopular(index),
            ),
          ),
          if (page.popular.length > 5)
            SliverToBoxAdapter(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: TextButton(
                    onPressed: () =>
                        setState(() => _morePopular = !_morePopular),
                    child: Text(_morePopular ? 'Show less' : 'Show more'),
                  ),
                ),
              ),
            ),
        ],
        if (section != null)
          if (_all) ...[
            SliverToBoxAdapter(
              child: SectionTitle('Discography', trailing: showAll),
            ),
            SliverToBoxAdapter(child: chips),
            CoverGrid(
              count: releases.length,
              tile: (index) => ReleaseTile(release: releases[index]),
            ),
          ] else
            SliverToBoxAdapter(
              child: Shelf(
                title: 'Discography',
                action: releases.length > 4 ? showAll : null,
                header: chips,
                count: releases.length,
                tile: (index) =>
                    ReleaseTile(release: releases[index], titleLines: 1),
              ),
            ),
        if (youtubeMusic.albums.isNotEmpty)
          _OnYoutubeMusic(albums: youtubeMusic.albums),
        if (page.releases.isEmpty &&
            youtubeMusic.albums.isEmpty &&
            !youtubeMusic.asking)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              icon: Icons.album_outlined,
              title: 'Nothing released',
              message: 'MusicBrainz lists no releases of theirs.',
            ),
          ),
        const SliverPadding(padding: EdgeInsets.only(bottom: 16)),
      ],
    );
  }

  /// "1991–2003", "Born 1970", "Since 1991".
  static String? _years(String? kind, String? begin, String? end) {
    String? year(String? date) =>
        date == null || date.length < 4 ? null : date.substring(0, 4);
    final from = year(begin);
    final to = year(end);
    return switch ((from, to)) {
      (final from?, final to?) => '$from–$to',
      (final from?, null) when kind == 'Person' => 'Born $from',
      (final from?, null) => 'Since $from',
      (null, final to?) => 'Until $to',
      (null, null) => null,
    };
  }
}

/// What the library has of an artist's, for one MusicBrainz does not know
/// or while the server cannot be reached.
class _FromLibrary extends ConsumerWidget {
  const _FromLibrary({required this.place});

  final ArtistPlace place;

  bool _theirs(ArtistCredit credit) =>
      (place.catalogId != null && credit.artistId == place.catalogId) ||
      (place.musicbrainzId != null &&
          credit.musicbrainzId == place.musicbrainzId);

  List<Widget> _albums(
    List<Album> library,
    List<YoutubeMusicAlbum> fromYoutubeMusic,
  ) {
    final theirs = [
      for (final album in library)
        if (album.artists.any(_theirs)) album,
    ];
    final inLibrary = {for (final album in theirs) album.id};
    final elsewhere = [
      for (final album in fromYoutubeMusic)
        if (!inLibrary.contains(album.catalogId)) album,
    ];
    return [
      if (theirs.isNotEmpty) ...[
        const _SectionTitle('In your library'),
        CoverGrid(
          count: theirs.length,
          tile: (index) => _AlbumTile(album: theirs[index]),
        ),
      ] else if (elsewhere.isEmpty) ...[
        const _SectionTitle('In your library'),
        const SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyState(
            icon: Icons.album_outlined,
            title: 'No albums of theirs',
            message: 'The library has their songs only on others\' albums.',
          ),
        ),
      ],
      if (elsewhere.isNotEmpty) _OnYoutubeMusic(albums: elsewhere),
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(albumsProvider);
    final youtubeMusic = _onYoutubeMusic(ref, place.catalogId);
    return _Scaffold(
      name: place.name,
      musicbrainzId: place.musicbrainzId,
      heading: _Heading(name: place.name, musicbrainzId: place.musicbrainzId),
      slivers: switch (albums) {
        AsyncData(:final value) => _albums(value, youtubeMusic.albums),
        AsyncError(:final error) => [
          SliverFillRemaining(
            hasScrollBody: false,
            child: ErrorState(
              message: '$error',
              onRetry: () => ref.invalidate(albumsProvider),
            ),
          ),
        ],
        _ => const [SliverToBoxAdapter(child: SkeletonGrid(count: 6))],
      },
    );
  }
}

/// What YouTube Music has of an artist's: a shelf, or all of them.
class _OnYoutubeMusic extends StatefulWidget {
  const _OnYoutubeMusic({required this.albums});

  final List<YoutubeMusicAlbum> albums;

  @override
  State<_OnYoutubeMusic> createState() => _OnYoutubeMusicState();
}

class _OnYoutubeMusicState extends State<_OnYoutubeMusic> {
  /// Whether all of them are shown, rather than a shelf.
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final albums = widget.albums;
    Widget cover(int index) =>
        YoutubeMusicAlbumCover(album: albums[index], onArtistsPage: true);
    final showAll = TextButton(
      onPressed: () => setState(() => _all = !_all),
      child: Text(_all ? 'Show less' : 'Show all'),
    );
    const title = 'On YouTube Music';
    if (_all) {
      return SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(child: SectionTitle(title, trailing: showAll)),
          CoverGrid(count: albums.length, tile: cover),
        ],
      );
    }
    return SliverToBoxAdapter(
      child: Shelf(
        title: title,
        action: albums.length > 4 ? showAll : null,
        count: albums.length,
        tile: cover,
      ),
    );
  }
}

/// The page around an artist's heading and what follows it, in the colour
/// of their photo.
class _Scaffold extends StatelessWidget {
  const _Scaffold({
    required this.name,
    required this.musicbrainzId,
    required this.heading,
    required this.slivers,
  });

  final String name;
  final String? musicbrainzId;
  final Widget heading;
  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) {
    final musicbrainzId = this.musicbrainzId;
    return CollectionPage(
      art: PhotoArt(
        musicbrainzId == null ? null : ArtSource.artist(musicbrainzId),
      ),
      title: name,
      slivers: [
        SliverToBoxAdapter(child: heading),
        ...slivers,
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading({
    required this.name,
    required this.musicbrainzId,
    this.details = const [],
    this.disambiguation,
    this.actions = const [],
  });

  final String name;

  /// What can be done: play, follow.
  final List<Widget> actions;

  /// `null` for an artist only the library knows, who has no photo.
  final String? musicbrainzId;

  /// What they are, where from, and when.
  final List<String> details;
  final String? disambiguation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final musicbrainzId = this.musicbrainzId;
    final photo = musicbrainzId == null
        ? null
        : ArtSource.artist(musicbrainzId);
    final disambiguation = this.disambiguation;
    return CollectionHeader(
      art: PhotoArt(photo),
      eyebrow: 'Artist',
      title: name,
      details: details,
      footnote: (size) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (disambiguation != null && disambiguation.isNotEmpty)
            Text(
              disambiguation,
              style: theme.textTheme.bodySmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          if (photo != null) _PhotoCredit(photo: photo, size: size),
        ],
      ),
      actions: actions,
    );
  }
}

/// Whom the licence of an artist's photo asks to be named, once the photo
/// has come.
class _PhotoCredit extends ConsumerWidget {
  const _PhotoCredit({required this.photo, required this.size});

  final ArtSource photo;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final pixels = artSizeFor(size * MediaQuery.devicePixelRatioOf(context));
    final credit = ref.watch(artCreditProvider((photo, pixels))).value;
    if (credit == null) return const SizedBox.shrink();
    return Text(
      credit,
      style: theme.textTheme.labelSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w400,
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) =>
      SliverToBoxAdapter(child: SectionTitle(title));
}

/// One of an artist's releases, marked if it is in the library, opening as
/// the library has it or as adding it would bring it in.
class ReleaseTile extends ConsumerWidget {
  const ReleaseTile({super.key, required this.release, this.titleLines = 2});

  final ArtistRelease release;
  final int titleLines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Added since the page was made, perhaps from here.
    final catalogId = catalogIdOf(
      ref,
      release.musicbrainzId,
      release.catalogId,
    );
    return CoverTile(
      art: ArtSource.releaseGroup(release.musicbrainzId),
      title: release.title,
      titleLines: titleLines,
      detail: [
        ?release.year,
        if (ReleaseSection.of(release) == ReleaseSection.singles) ?release.kind,
      ].join(' · '),
      badge:
          catalogId != null && ref.watch(inLibraryProvider).contains(catalogId)
          ? inLibraryBadge
          : null,
      onTap: () => openPlace(
        ref,
        AlbumPlace(catalogId: catalogId, musicbrainzId: release.musicbrainzId),
      ),
    );
  }
}

/// What else can be done with an artist: their popular songs, next or
/// later.
class _ArtistMenu extends ConsumerWidget {
  const _ArtistMenu({required this.page});

  final ArtistPage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<VoidCallback>(
      tooltip: 'Artist options',
      icon: const Icon(Icons.more_horiz),
      iconSize: 28,
      onSelected: (run) => run(),
      itemBuilder: (context) => [
        radioMenuItem(
          context,
          ref,
          ArtistSeed(musicbrainzId: page.musicbrainzId),
          title: page.name,
        ),
        if (page.popular.isNotEmpty)
          for (final next in [true, false])
            PopupMenuItem(
              value: () {
                final messenger = ScaffoldMessenger.of(context);
                ref
                    .read(playbackProvider.notifier)
                    .enqueueAndSay(
                      [
                        for (final listed in page.popular)
                          QueueItem.listed(listed),
                      ],
                      next: next,
                      what: 'Popular songs by ${page.name}',
                      say: (message) => messenger
                        ..hideCurrentSnackBar()
                        ..showSnackBar(SnackBar(content: Text(message))),
                    );
              },
              child: Text(
                next
                    ? 'Play their popular songs next'
                    : 'Add their popular songs to the queue',
              ),
            ),
      ],
    );
  }
}

class _AlbumTile extends ConsumerWidget {
  const _AlbumTile({required this.album});

  final Album album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return CoverTile(
      art: ArtSource.album(album.id),
      title: album.title,
      detail: [?album.year, ?album.kind].join(' · '),
      onTap: () => openPlace(
        ref,
        AlbumPlace(catalogId: album.id, musicbrainzId: album.musicbrainzId),
      ),
    );
  }
}

/// Follows the artist, so that what they release next is shown, or stops.
class _FollowButton extends ConsumerStatefulWidget {
  const _FollowButton({required this.page});

  final ArtistPage page;

  @override
  ConsumerState<_FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends ConsumerState<_FollowButton> {
  bool _busy = false;

  Future<void> _toggle() async {
    final page = widget.page;
    final editor = ref.read(libraryEditorProvider);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      if (page.following) {
        await editor.unfollow(
          page.catalogId!,
          musicbrainzId: page.musicbrainzId,
        );
      } else {
        await editor.follow(
          catalogId: page.catalogId,
          musicbrainzId: page.musicbrainzId,
        );
      }
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Following is kept on the server.
    if (!ref.watch(onlineProvider)) return const SizedBox.shrink();
    final following = widget.page.following;
    final onPressed = _busy ? null : _toggle;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: following
          ? OutlinedButton.icon(
              onPressed: onPressed,
              icon: const Icon(Icons.check),
              label: const Text('Following'),
            )
          : FilledButton.tonalIcon(
              onPressed: onPressed,
              icon: const Icon(Icons.add),
              label: const Text('Follow'),
            ),
    );
  }
}
