import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/features/listening/heard_words.dart';
import 'package:modulo/features/search/album_cover.dart';
import 'package:modulo/features/search/youtube_music_lists.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/playback/list_play_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/not_saved.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/features/library/list_actions.dart';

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
            child: LoadFailure(
              error: error,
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

/// The width from which an artist's two lists of songs stand side by side.
const _sideBySideFrom = 760.0;

class _DiscographyState extends ConsumerState<_Discography> {
  /// The kind of release shown; their albums unless chosen otherwise.
  ReleaseSection? _section;

  /// Whether every release of that kind is shown, rather than a shelf.
  bool _all = false;

  /// Whether ten of their popular songs are shown, rather than five.
  bool _morePopular = false;

  /// Where the two lists of their songs share one place, as on a phone:
  /// whether it shows the person's own most played, not what is popular
  /// here.
  bool _yours = false;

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
    // How often the person played them, and which of theirs most: of an
    // artist the catalog has, where the server says.
    final heard = switch (artist.catalogId) {
      final id? => ref.watch(artistHeardProvider(id)).value,
      null => null,
    };
    final yours = heard?.top ?? const <HeardTrack>[];
    final player = ref.read(playbackProvider.notifier);
    final playedFrom =
        'artist:${artist.musicbrainzId ?? artist.catalogId ?? artist.name}';
    void playPopular(int index) => player.playList([
      for (final listed in popular)
        QueueItem.listed(listed, playedFrom: playedFrom),
    ], startAt: index);
    void playYours(int index) => player.playList([
      for (final song in yours)
        QueueItem.listed(song.listed, playedFrom: playedFrom),
    ], startAt: index);
    // [beside] where the two lists stand side by side, each too narrow
    // for an album's column: the album is named under the song instead.
    List<Widget> popularRows({bool beside = false}) => [
      for (final (index, listed) in popular.indexed)
        ListedTrackTile(
          listed: listed,
          onPlay: () => playPopular(index),
          theirs: artist.isTheirs,
          albumUnder: beside,
        ),
    ];
    // The person's own most played say how often, where a song's length
    // would be, and always which album each is on.
    final yourRows = [
      for (final (index, song) in yours.indexed)
        ListedTrackTile(
          listed: song.listed,
          onPlay: () => playYours(index),
          theirs: artist.isTheirs,
          plays: song.plays,
          playsForLength: true,
          albumUnder: true,
        ),
    ];
    final morePopular = artist.popular.length <= 5
        ? null
        : Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: TextButton(
                onPressed: () => setState(() => _morePopular = !_morePopular),
                child: Text(_morePopular ? 'Show less' : 'Show more'),
              ),
            ),
          );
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
        counted:
            artist.catalogId != null && ref.watch(listeningAvailableProvider),
        heard: heard,
      ),
      slivers: [
        if (yourRows.isEmpty && popular.isNotEmpty) ...[
          const _SectionTitle('Popular here'),
          // Why some are grayed out, said once.
          if (ref.watch(playableNowProvider) case final playable
              when !playable.server &&
                  popular.any((listed) => !playable.onDevice(listed.track.id)))
            SliverToBoxAdapter(
              child: OfflineNote(
                notHereWords(downloads: ref.watch(downloadsAvailableProvider)),
              ),
            ),
          SliverList.list(children: popularRows()),
          if (morePopular != null) SliverToBoxAdapter(child: morePopular),
        ],
        // With the person's own most played of theirs: beside what is
        // popular here where there is room, and in its place, by a chip,
        // where there is not.
        if (yourRows.isNotEmpty)
          SliverLayoutBuilder(
            builder: (context, constraints) {
              if (constraints.crossAxisExtent >= _sideBySideFrom &&
                  popular.isNotEmpty) {
                return SliverToBoxAdapter(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SectionTitle('Popular here'),
                            ...popularRows(beside: true),
                            ?morePopular,
                          ],
                        ),
                      ),
                      const SizedBox(width: Space.lg),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SectionTitle('Your most played'),
                            ...yourRows,
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }
              if (popular.isEmpty) {
                return SliverList.list(
                  children: [
                    const SectionTitle('Your most played'),
                    ...yourRows,
                  ],
                );
              }
              return SliverList.list(
                children: [
                  FilterChips<bool>(
                    values: const [false, true],
                    selected: _yours,
                    label: (yours) => yours ? 'Yours' : 'Popular here',
                    onSelected: (yours) => setState(() => _yours = yours),
                    padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
                  ),
                  if (_yours) ...yourRows else ...popularRows(),
                  if (!_yours) ?morePopular,
                ],
              );
            },
          ),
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
              message: '${artist.releasesFrom} lists no releases.',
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
            title: 'No albums',
            message: "Their songs are only on other artists' albums.",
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
            child: LoadFailure(
              error: error,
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

class _Heading extends ConsumerWidget {
  const _Heading({
    required this.name,
    required this.photo,
    this.credit = false,
    this.details = const [],
    this.disambiguation,
    this.actions = const [],
    this.counted = false,
    this.heard,
  });

  final String name;

  /// Whether the server says how often the person played them: the line
  /// that says so has its room from the start then, so nothing moves when
  /// [heard] comes.
  final bool counted;

  /// How often the person played them, once known.
  final Plays? heard;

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
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final photo = this.photo;
    final disambiguation = this.disambiguation;
    final heard = this.heard;
    return CollectionHeader(
      art: PhotoArt(photo),
      eyebrow: 'Artist',
      title: name,
      details: details,
      footnote: (size) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (counted)
            HeaderHeardLine(
              heard != null && heard.plays > 0 ? heardFrom(heard) : null,
            ),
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

/// One of an artist's releases, as the cover albums have wherever they may
/// not be in the catalog.
class ReleaseTile extends StatelessWidget {
  const ReleaseTile({super.key, required this.release, this.titleLines = 2});

  final ArtistRelease release;
  final int titleLines;

  @override
  Widget build(BuildContext context) => AlbumCover(
    title: release.title,
    titleLines: titleLines,
    detail: [
      ?release.year,
      if (ReleaseSection.of(release) == ReleaseSection.singles) ?release.kind,
    ].join(' · '),
    musicbrainzId: release.musicbrainzId,
    catalogId: release.catalogId,
  );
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
    return MoreButton(
      tooltip: 'Artist options',
      iconSize: 28,
      entries: (context) => [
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
            MenuAction(
              next
                  ? 'Play their popular songs next'
                  : 'Add their popular songs to the queue',
              () {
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
              icon: next ? playNextIcon : addToQueueIcon,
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
    // Without the server, what is not on this device is grayed out.
    final here = ref.watch(playableNowProvider).album(album.id);
    return CoverTile(
      art: ArtSource.album(album.id),
      drag: Playable.album(ProviderScope.containerOf(context), album),
      title: album.title,
      detail: [?album.year, ?album.kind].join(' · '),
      dimmed: !here,
      badge: here
          ? null
          : notHereBadge(downloads: ref.watch(downloadsAvailableProvider)),
      menu: (context) => albumMenu(context, ref, album),
      menuTooltip: 'Album options',
      onPlay: here ? () => playAlbum(context, ref, album) : null,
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
