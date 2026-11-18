import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';

/// An artist's page, from MusicBrainz, by their MusicBrainz ID.
final artistPageProvider = FutureProvider.family<ArtistPage, String>(
  (ref, musicbrainzId) =>
      ref.watch(serverApiProvider).artistPage(musicbrainzId),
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
        heading: _Heading(name: place.name, musicbrainzId: musicbrainzId),
        slivers: const [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      ),
      error: (error, _) => _Scaffold(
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

class _Discography extends ConsumerWidget {
  const _Discography({required this.page});

  final ArtistPage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sections = <ReleaseSection, List<ArtistRelease>>{};
    for (final release in page.releases) {
      sections.putIfAbsent(ReleaseSection.of(release), () => []).add(release);
    }
    final popular = page.popular.take(5).toList();
    return _Scaffold(
      heading: _Heading(
        name: page.name,
        musicbrainzId: page.musicbrainzId,
        details: [
          ?page.kind,
          ?page.country,
          ?_years(page.kind, page.begin, page.end),
        ].join(' · '),
        disambiguation: page.disambiguation,
      ),
      slivers: [
        if (popular.isNotEmpty) ...[
          const _SectionTitle('Popular here'),
          SliverList.builder(
            itemCount: popular.length,
            itemBuilder: (context, index) => ListedTrackTile(
              listed: popular[index],
              onPlay: () => ref.read(playbackProvider.notifier).playList([
                for (final listed in popular) QueueItem.listed(listed),
              ], startAt: index),
            ),
          ),
        ],
        for (final section in ReleaseSection.values)
          if (sections[section] case final releases?) ...[
            _SectionTitle(section.title),
            _CoverGrid(
              count: releases.length,
              tile: (index) => _ReleaseTile(release: releases[index]),
            ),
          ],
        if (page.releases.isEmpty)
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
        _CoverGrid(
          count: theirs.length,
          tile: (index) => _AlbumTile(album: theirs[index]),
        ),
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(albumsProvider);
    return _Scaffold(
      heading: _Heading(name: place.name, musicbrainzId: place.musicbrainzId),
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
        _ => const [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      },
    );
  }
}

/// The page around an artist's heading and what follows it.
class _Scaffold extends StatelessWidget {
  const _Scaffold({required this.heading, required this.slivers});

  final Widget heading;
  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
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
    required this.musicbrainzId,
    this.details = '',
    this.disambiguation,
  });

  final String name;

  /// `null` for an artist only the library knows, who has no photo.
  final String? musicbrainzId;
  final String details;
  final String? disambiguation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final musicbrainzId = this.musicbrainzId;
    final photo = musicbrainzId == null
        ? null
        : ArtSource.artist(musicbrainzId);
    final disambiguation = this.disambiguation;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.maxWidth >= 600 ? 160.0 : 112.0;
        return Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () => goBack(ref),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                child: Row(
                  children: [
                    ArtImage(
                      source: photo,
                      size: size,
                      icon: Icons.person,
                      circle: true,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            name,
                            style: theme.textTheme.headlineSmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (details.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(details, style: muted),
                          ],
                          if (disambiguation != null &&
                              disambiguation.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              disambiguation,
                              style: muted,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                          if (photo != null) ...[
                            const SizedBox(height: 8),
                            _PhotoCredit(photo: photo, size: size),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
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
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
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
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
        child: Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
      ),
    );
  }
}

/// Covers in rows, as many across as fit at about 160 wide.
class _CoverGrid extends StatelessWidget {
  const _CoverGrid({required this.count, required this.tile});

  final int count;
  final Widget Function(int index) tile;

  static const _padding = 16.0;
  static const _gap = 16.0;
  static const _tileWidth = 160.0;

  @override
  Widget build(BuildContext context) {
    final text = MediaQuery.textScalerOf(context);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: _padding),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.crossAxisExtent;
          final across = math.max(2, (width + _gap) ~/ (_tileWidth + _gap));
          final tileWidth = (width - _gap * (across - 1)) / across;
          return SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: across,
              crossAxisSpacing: _gap,
              mainAxisSpacing: _gap,
              // The cover, then two lines of title and one of detail.
              mainAxisExtent:
                  tileWidth + 8 + text.scale(20) * 2 + text.scale(16) + 4,
            ),
            itemCount: count,
            itemBuilder: (context, index) => tile(index),
          );
        },
      ),
    );
  }
}

class _ReleaseTile extends ConsumerWidget {
  const _ReleaseTile({required this.release});

  final ArtistRelease release;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Added since the page was made, perhaps from here.
    final catalogId = libraryIdOf(
      ref,
      release.musicbrainzId,
      release.catalogId,
    );
    return _CoverTile(
      art: ArtSource.releaseGroup(release.musicbrainzId),
      title: release.title,
      detail: [
        ?release.year,
        if (ReleaseSection.of(release) == ReleaseSection.singles) ?release.kind,
      ].join(' · '),
      inLibrary: catalogId != null,
      onTap: () => openPlace(
        ref,
        AlbumPlace(catalogId: catalogId, musicbrainzId: release.musicbrainzId),
      ),
    );
  }
}

class _AlbumTile extends ConsumerWidget {
  const _AlbumTile({required this.album});

  final Album album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _CoverTile(
      art: ArtSource.album(album.id),
      title: album.title,
      detail: [?album.year, ?album.kind].join(' · '),
      inLibrary: false,
      onTap: () => openPlace(
        ref,
        AlbumPlace(catalogId: album.id, musicbrainzId: album.musicbrainzId),
      ),
    );
  }
}

/// A cover with its title under it, which opens the album.
class _CoverTile extends StatelessWidget {
  const _CoverTile({
    required this.art,
    required this.title,
    required this.detail,
    required this.inLibrary,
    required this.onTap,
  });

  final ArtSource art;
  final String title;
  final String detail;

  /// Marked on the cover.
  final bool inLibrary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) => Stack(
              children: [
                ArtImage(source: art, size: constraints.maxWidth),
                if (inLibrary)
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer,
                        shape: BoxShape.circle,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          Icons.check,
                          size: 16,
                          color: theme.colorScheme.onPrimaryContainer,
                          semanticLabel: 'In your library',
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            title,
            style: theme.textTheme.bodyMedium,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (detail.isNotEmpty)
            Text(
              detail,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
  }
}
