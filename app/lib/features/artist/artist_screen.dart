import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/search/album_preview_page.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/features/search/youtube_music_lists.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';

/// An artist's page, from MusicBrainz, by their MusicBrainz ID.
final artistPageProvider = FutureProvider.family<ArtistPage, String>(
  (ref, musicbrainzId) =>
      ref.watch(serverApiProvider).artistPage(musicbrainzId),
);

/// An artist's page from their page on YouTube Music, by their ID in the
/// catalog: for an artist MusicBrainz does not know, or lists nothing of.
final artistOnYoutubeMusicProvider =
    FutureProvider.family<ArtistOnYoutubeMusic, String>(
      (ref, artistId) =>
          ref.watch(serverApiProvider).artistOnYoutubeMusic(artistId),
    );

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

/// One of an artist's releases, as MusicBrainz or YouTube Music lists it.
sealed class _Release {
  const _Release();

  ReleaseSection get section;

  Widget tile({required int titleLines});
}

final class _FromMusicBrainz extends _Release {
  const _FromMusicBrainz(this.release);

  final ArtistRelease release;

  @override
  ReleaseSection get section => ReleaseSection.of(release);

  @override
  Widget tile({required int titleLines}) =>
      ReleaseTile(release: release, titleLines: titleLines);
}

final class _FromYoutubeMusic extends _Release {
  const _FromYoutubeMusic(this.album);

  final YoutubeMusicAlbum album;

  @override
  ReleaseSection get section =>
      album.kind == 'Album' ? ReleaseSection.albums : ReleaseSection.singles;

  @override
  Widget tile({required int titleLines}) => YoutubeMusicAlbumCover(
    album: album,
    onArtistsPage: true,
    titleLines: titleLines,
  );
}

/// What an artist's page shows: from MusicBrainz, or, for an artist it does
/// not know or lists nothing of, from YouTube Music.
class _Artist {
  const _Artist({
    required this.name,
    required this.releases,
    required this.releasesFrom,
    this.musicbrainzId,
    this.catalogId,
    this.photo,
    this.photoCredit = false,
    this.details = const [],
    this.disambiguation,
    this.following = false,
    this.popular = const [],
  });

  /// MusicBrainz's page, with its releases, or with those YouTube Music has
  /// when it lists none.
  factory _Artist.fromMusicBrainz(
    ArtistPage page, {
    ArtistOnYoutubeMusic? youtubeMusic,
  }) {
    final picture = youtubeMusic?.picture;
    return _Artist(
      name: page.name,
      musicbrainzId: page.musicbrainzId,
      catalogId: page.catalogId,
      photo: picture != null
          ? ArtSource.remote(picture)
          : ArtSource.artist(page.musicbrainzId),
      photoCredit: picture == null,
      details: [
        ?page.kind,
        ?page.country,
        ?_years(page.kind, page.begin, page.end),
      ],
      disambiguation: page.disambiguation,
      following: page.following,
      popular: page.popular,
      releases: youtubeMusic == null
          ? [for (final release in page.releases) _FromMusicBrainz(release)]
          : [
              for (final album in youtubeMusic.releases)
                _FromYoutubeMusic(album),
            ],
      releasesFrom: youtubeMusic == null ? 'MusicBrainz' : 'YouTube Music',
    );
  }

  /// YouTube Music's page, for an artist MusicBrainz does not know.
  factory _Artist.fromYoutubeMusic(ArtistOnYoutubeMusic page) {
    final picture = page.picture;
    return _Artist(
      name: page.name,
      catalogId: page.catalogId,
      photo: picture == null ? null : ArtSource.remote(picture),
      following: page.following,
      popular: page.popular,
      releases: [for (final album in page.releases) _FromYoutubeMusic(album)],
      releasesFrom: 'YouTube Music',
    );
  }

  final String name;
  final String? musicbrainzId;
  final String? catalogId;
  final ArtSource? photo;

  /// Whether the photo's license asks for its author to be named, as the
  /// photos MusicBrainz leads to do.
  final bool photoCredit;

  /// What they are, where from, and when.
  final List<String> details;
  final String? disambiguation;
  final bool following;
  final List<ListedTrack> popular;

  /// Newest first, as their source lists them.
  final List<_Release> releases;

  /// Where [releases] come from, for saying there are none.
  final String releasesFrom;

  /// Whether [credit], on one of their songs, is theirs rather than someone
  /// else's on it: by ID, or by name where no ID tells.
  bool isTheirs(ArtistCredit credit) {
    if ((credit.artistId, catalogId) case (final theirs?, final ours?)) {
      return theirs == ours;
    }
    if ((credit.musicbrainzId, musicbrainzId) case (
      final theirs?,
      final ours?,
    )) {
      return theirs == ours;
    }
    return credit.name == name;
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

/// Who an artist is, everything they have released, and their songs most
/// played here: from MusicBrainz, or, for an artist some of whose songs
/// came from YouTube Music and whom MusicBrainz does not know or lists
/// nothing of, from YouTube Music. Otherwise, or while the server cannot be
/// reached, what the library has of theirs.
class ArtistScreen extends ConsumerWidget {
  const ArtistScreen({super.key, required this.place});

  final ArtistPlace place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final musicbrainzId = place.musicbrainzId;
    final catalogId = place.catalogId;
    if (musicbrainzId == null) {
      return catalogId == null
          ? _FromLibrary(place: place)
          : _OnlyOnYoutubeMusic(place: place, catalogId: catalogId);
    }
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
      loading: () =>
          _Loading(name: place.name, photo: ArtSource.artist(musicbrainzId)),
      error: (error, _) => _Scaffold(
        name: place.name,
        photo: ArtSource.artist(musicbrainzId),
        heading: _Heading(
          name: place.name,
          photo: ArtSource.artist(musicbrainzId),
        ),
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
      data: (page) => _FromMusicBrainzPage(page: page),
    );
  }
}

/// MusicBrainz's page of an artist; where it lists nothing of theirs, with
/// their releases from YouTube Music instead, if they have a page there.
class _FromMusicBrainzPage extends ConsumerWidget {
  const _FromMusicBrainzPage({required this.page});

  final ArtistPage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalogId = page.catalogId;
    if (page.releases.isNotEmpty ||
        catalogId == null ||
        !ref.watch(onlineProvider)) {
      return _Discography(artist: _Artist.fromMusicBrainz(page));
    }
    final youtubeMusic = ref.watch(artistOnYoutubeMusicProvider(catalogId));
    final found = youtubeMusic.value;
    if (found != null && found.releases.isNotEmpty) {
      return _Discography(
        artist: _Artist.fromMusicBrainz(page, youtubeMusic: found),
      );
    }
    return _Discography(
      artist: _Artist.fromMusicBrainz(page),
      asking: youtubeMusic.isLoading,
    );
  }
}

/// The page of an artist MusicBrainz does not know: from their page on
/// YouTube Music, if they have one with releases on it; otherwise what the
/// library has of theirs.
class _OnlyOnYoutubeMusic extends ConsumerWidget {
  const _OnlyOnYoutubeMusic({required this.place, required this.catalogId});

  final ArtistPlace place;
  final String catalogId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = artistOnYoutubeMusicProvider(catalogId);
    // Offline, as it was if it was seen before.
    if (!ref.watch(onlineProvider) && !ref.watch(provider.exists)) {
      return _FromLibrary(place: place);
    }
    final youtubeMusic = ref.watch(provider);
    final found = youtubeMusic.value;
    if (found != null && found.page != null && found.releases.isNotEmpty) {
      return _Discography(artist: _Artist.fromYoutubeMusic(found));
    }
    if (youtubeMusic.isLoading) {
      return _Loading(name: place.name, photo: ArtSource.artist(catalogId));
    }
    return _FromLibrary(place: place);
  }
}

/// An artist's page while what it shows is on its way.
class _Loading extends StatelessWidget {
  const _Loading({required this.name, required this.photo});

  final String name;
  final ArtSource? photo;

  @override
  Widget build(BuildContext context) => _Scaffold(
    name: name,
    photo: photo,
    heading: _Heading(name: name, photo: photo),
    slivers: const [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [SkeletonRows(count: 5), SkeletonShelves(count: 1)],
        ),
      ),
    ],
  );
}

class _Discography extends ConsumerStatefulWidget {
  const _Discography({required this.artist, this.asking = false});

  final _Artist artist;

  /// Whether YouTube Music is still being asked for their releases, as
  /// MusicBrainz lists none: until it answers, that is not said.
  final bool asking;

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
    final artist = widget.artist;
    final sections = <ReleaseSection, List<_Release>>{};
    for (final release in artist.releases) {
      sections.putIfAbsent(release.section, () => []).add(release);
    }
    final kinds = [
      for (final section in ReleaseSection.values)
        if (sections.containsKey(section)) section,
    ];
    final section = _section != null && sections.containsKey(_section)
        ? _section!
        : kinds.firstOrNull;
    final releases = section == null ? const <_Release>[] : sections[section]!;
    final popular = artist.popular.take(_morePopular ? 10 : 5).toList();
    final player = ref.read(playbackProvider.notifier);
    final playedFrom =
        'artist:${artist.musicbrainzId ?? artist.catalogId ?? artist.name}';
    void playPopular(int index) => player.playList([
      for (final listed in popular)
        QueueItem.listed(listed, playedFrom: playedFrom),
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
      name: artist.name,
      photo: artist.photo,
      heading: _Heading(
        name: artist.name,
        photo: artist.photo,
        credit: artist.photoCredit,
        actions: [
          if (artist.popular.isNotEmpty)
            ListPlayButton(
              name: 'their popular songs',
              isOurs: (item) => item.playedFrom == playedFrom,
              onPlay: () => playPopular(0),
            ),
          _FollowButton(artist: artist),
          _ArtistMenu(artist: artist),
        ],
        details: artist.details,
        disambiguation: artist.disambiguation,
      ),
      slivers: [
        if (popular.isNotEmpty) ...[
          const _SectionTitle('Popular here'),
          SliverList.builder(
            itemCount: popular.length,
            itemBuilder: (context, index) => ListedTrackTile(
              listed: popular[index],
              onPlay: () => playPopular(index),
              theirs: artist.isTheirs,
            ),
          ),
          if (artist.popular.length > 5)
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
              tile: (index) => releases[index].tile(titleLines: 2),
            ),
          ] else
            SliverToBoxAdapter(
              child: Shelf(
                title: 'Discography',
                action: releases.length > 4 ? showAll : null,
                header: chips,
                count: releases.length,
                tile: (index) => releases[index].tile(titleLines: 1),
              ),
            ),
        if (artist.releases.isEmpty && widget.asking)
          const SliverToBoxAdapter(child: SkeletonShelves(count: 1)),
        if (artist.releases.isEmpty && !widget.asking)
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              icon: Icons.album_outlined,
              title: 'Nothing released',
              message: '${artist.releasesFrom} lists no releases of theirs.',
            ),
          ),
        const SliverPadding(padding: EdgeInsets.only(bottom: 16)),
      ],
    );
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

  List<Widget> _albums(List<Album> library) {
    final theirs = [
      for (final album in library)
        if (album.artists.any(_theirs)) album,
    ];
    return [
      const _SectionTitle('In your library'),
      if (theirs.isEmpty)
        const SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyState(
            icon: Icons.album_outlined,
            title: 'No albums of theirs',
            message: 'The library has their songs only on others\' albums.',
          ),
        )
      else
        CoverGrid(
          count: theirs.length,
          tile: (index) => _AlbumTile(album: theirs[index]),
        ),
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(albumsProvider);
    final id = place.musicbrainzId ?? place.catalogId;
    final photo = id == null ? null : ArtSource.artist(id);
    return _Scaffold(
      name: place.name,
      photo: photo,
      heading: _Heading(name: place.name, photo: photo, credit: photo != null),
      slivers: switch (albums) {
        AsyncData(:final value) => _albums(value),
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

/// The page around an artist's heading and what follows it, in the color
/// of their photo.
class _Scaffold extends StatelessWidget {
  const _Scaffold({
    required this.name,
    required this.photo,
    required this.heading,
    required this.slivers,
  });

  final String name;
  final ArtSource? photo;
  final Widget heading;
  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) {
    return CollectionPage(
      art: PhotoArt(photo),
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
    required this.photo,
    this.credit = false,
    this.details = const [],
    this.disambiguation,
    this.actions = const [],
  });

  final String name;

  /// What can be done: play, follow.
  final List<Widget> actions;

  /// `null` for an artist only the library knows, who has no photo.
  final ArtSource? photo;

  /// Whether the photo's license asks for its author to be named, as the
  /// photos MusicBrainz leads to do.
  final bool credit;

  /// What they are, where from, and when.
  final List<String> details;
  final String? disambiguation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final photo = this.photo;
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
          if (photo != null && credit) _PhotoCredit(photo: photo, size: size),
        ],
      ),
      actions: actions,
    );
  }
}

/// Whom the license of an artist's photo asks to be named, once the photo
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

/// Plays one of an artist's releases from its start: as the catalog has it,
/// or else streamed as adding it would bring it in, as its page plays it.
/// Says why not if it cannot.
Future<void> playRelease(
  Acting acting,
  ArtistRelease release, {
  String? catalogId,
}) async {
  if (catalogId != null) {
    return playCatalogAlbum(acting, catalogId, title: release.title);
  }
  final container = acting.container;
  void say(String message) => acting.messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  try {
    final album = await container.read(
      albumPreviewProvider(release.musicbrainzId).future,
    );
    if (album.catalogId case final id?) {
      await playCatalogAlbum(acting, id, title: release.title);
    } else if (album.tracks.isEmpty) {
      say('Nothing on "${release.title}" can be played now.');
    } else {
      await container.read(playbackProvider.notifier).playPreview(album);
    }
  } on ServerException catch (error) {
    say('Could not play "${release.title}". ${error.message}');
  }
}

/// One of an artist's releases, marked if it is in the library, opening as
/// the library has it or as adding it would bring it in. Its play button
/// plays it either way: one not in the catalog streams, so only while it
/// can.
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
    final canPlay =
        catalogId != null ||
        (ref.watch(onlineProvider) && ref.watch(canStreamProvider));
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
      onPlay: canPlay
          ? () => playRelease(actingOf(context), release, catalogId: catalogId)
          : null,
      onTap: () => openPlace(
        ref,
        AlbumPlace(catalogId: catalogId, musicbrainzId: release.musicbrainzId),
      ),
    );
  }
}

/// What else can be done with an artist: a radio of them, where MusicBrainz
/// knows them, and their popular songs, next or later.
class _ArtistMenu extends ConsumerWidget {
  const _ArtistMenu({required this.artist});

  final _Artist artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final musicbrainzId = artist.musicbrainzId;
    if (musicbrainzId == null && artist.popular.isEmpty) {
      return const SizedBox.shrink();
    }
    return PopupMenuButton<VoidCallback>(
      tooltip: 'Artist options',
      icon: const Icon(Icons.more_horiz),
      iconSize: 28,
      onSelected: (run) => run(),
      itemBuilder: (context) => [
        // Their radio is of those like them, whom MusicBrainz names.
        if (musicbrainzId != null)
          radioMenuItem(
            context,
            ref,
            ArtistSeed(musicbrainzId: musicbrainzId),
            title: artist.name,
          ),
        if (artist.popular.isNotEmpty)
          for (final next in [true, false])
            PopupMenuItem(
              value: () {
                final messenger = ScaffoldMessenger.of(context);
                ref
                    .read(playbackProvider.notifier)
                    .enqueueAndSay(
                      [
                        for (final listed in artist.popular)
                          QueueItem.listed(listed),
                      ],
                      next: next,
                      what: 'Popular songs by ${artist.name}',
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
      onPlay: () => playAlbum(context, ref, album),
      onTap: () => openPlace(
        ref,
        AlbumPlace(catalogId: album.id, musicbrainzId: album.musicbrainzId),
      ),
    );
  }
}

/// Follows the artist, so that what they release next is shown, or stops.
class _FollowButton extends ConsumerStatefulWidget {
  const _FollowButton({required this.artist});

  final _Artist artist;

  @override
  ConsumerState<_FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends ConsumerState<_FollowButton> {
  bool _busy = false;

  Future<void> _toggle() async {
    final artist = widget.artist;
    final catalogId = artist.catalogId;
    final editor = ref.read(libraryEditorProvider);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      if (artist.following) {
        await editor.unfollow(catalogId!, musicbrainzId: artist.musicbrainzId);
      } else {
        await editor.follow(
          catalogId: catalogId,
          musicbrainzId: artist.musicbrainzId,
        );
      }
      // Their page from YouTube Music says whether they are followed too.
      if (catalogId != null) {
        ref.invalidate(artistOnYoutubeMusicProvider(catalogId));
      }
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final artist = widget.artist;
    // Following is kept on the server, of an artist it knows.
    if (!ref.watch(onlineProvider) ||
        (artist.catalogId == null && artist.musicbrainzId == null)) {
      return const SizedBox.shrink();
    }
    final following = artist.following;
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
