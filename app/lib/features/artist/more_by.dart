import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/artist/artist_screen.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/shelf.dart';

/// "More by" an album's artist, at the foot of the album's page: their other
/// albums, then singles, from their page on MusicBrainz. The page is asked
/// for only once the shelf's place has come on screen, and offline only if
/// it was seen before.
class MoreByArtist extends ConsumerStatefulWidget {
  const MoreByArtist({super.key, required this.credit, this.except});

  final ArtistCredit credit;

  /// The release group of the album the shelf is under, left out.
  final String? except;

  @override
  ConsumerState<MoreByArtist> createState() => _MoreByArtistState();
}

class _MoreByArtistState extends ConsumerState<MoreByArtist> {
  /// How many releases the shelf shows; the artist's page has the rest.
  static const _most = 12;

  /// Whether its place has been on screen.
  bool _seen = false;
  ScrollPosition? _scroll;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scroll = Scrollable.maybeOf(context)?.position;
    if (scroll != _scroll) {
      _scroll?.removeListener(_lookSoon);
      _scroll = scroll?..addListener(_lookSoon);
    }
    // Also where the page is too short to scroll, once laid out.
    _lookSoon();
  }

  @override
  void dispose() {
    _scroll?.removeListener(_lookSoon);
    super.dispose();
  }

  /// Looks once the page is laid out where it has scrolled to: during the
  /// scroll it is still where it was.
  void _lookSoon() {
    if (_seen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _look());
  }

  void _look() {
    if (_seen || !mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return;
    final top = box.localToGlobal(Offset.zero).dy;
    if (top < MediaQuery.sizeOf(context).height) {
      setState(() => _seen = true);
      _scroll?.removeListener(_lookSoon);
    }
  }

  @override
  Widget build(BuildContext context) {
    final musicbrainzId = widget.credit.musicbrainzId;
    // A sliver of a place, until it is on screen.
    if (musicbrainzId == null || !_seen) return const SizedBox(height: 1);
    final provider = artistPageProvider(musicbrainzId);
    if (!ref.watch(onlineProvider) && !ref.watch(provider.exists)) {
      return const SizedBox.shrink();
    }
    final page = ref.watch(provider).value;
    if (page == null) return const SizedBox.shrink();
    final releases = [
      for (final section in [ReleaseSection.albums, ReleaseSection.singles])
        for (final release in page.releases)
          if (ReleaseSection.of(release) == section &&
              release.musicbrainzId != widget.except)
            release,
    ].take(_most).toList();
    if (releases.isEmpty) return const SizedBox.shrink();
    return Shelf(
      title: 'More by ${page.name}',
      action: TextButton(
        onPressed: () => openPlace(
          ref,
          ArtistPlace(
            name: page.name,
            catalogId: page.catalogId,
            musicbrainzId: page.musicbrainzId,
          ),
        ),
        child: const Text('Show all'),
      ),
      count: releases.length,
      tile: (index) => ReleaseTile(release: releases[index], titleLines: 1),
    );
  }
}

/// [credits]' first artist that MusicBrainz knows, whose other releases an
/// album's page can offer.
ArtistCredit? moreByCredit(List<ArtistCredit> credits) =>
    credits.where((credit) => credit.musicbrainzId != null).firstOrNull;
