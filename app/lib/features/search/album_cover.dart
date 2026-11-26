import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/search/album_preview_page.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/cover_grid.dart';

/// An album that may not be in the catalog, as a cover: one of an artist's
/// releases, one suggested, one found. Marked if it is in the library, it
/// opens as the library has it or as adding it would bring it in. Its play
/// button plays it either way: one not in the catalog streams, so only
/// while it can.
class AlbumCover extends ConsumerWidget {
  const AlbumCover({
    super.key,
    required this.title,
    this.detail = '',
    this.musicbrainzId,
    this.catalogId,
    this.titleLines = 1,
  });

  final String title;

  /// Under the title: who it is by, when it came out, what kind it is.
  final String detail;

  /// Its MusicBrainz release group, where MusicBrainz knows it.
  final String? musicbrainzId;

  /// Its ID in the catalog, if it was there when it was listed.
  final String? catalogId;

  final int titleLines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final musicbrainzId = this.musicbrainzId;
    // Added since it was listed, perhaps from here.
    final catalogId = musicbrainzId == null
        ? this.catalogId
        : catalogIdOf(ref, musicbrainzId, this.catalogId);
    final canStream = ref.watch(canStreamProvider);
    return CoverTile(
      art: switch ((musicbrainzId, catalogId)) {
        (final id?, _) => ArtSource.releaseGroup(id),
        (null, final id?) => ArtSource.album(id),
        _ => null,
      },
      title: title,
      titleLines: titleLines,
      detail: detail,
      badge:
          catalogId != null && ref.watch(inLibraryProvider).contains(catalogId)
          ? inLibraryBadge
          : null,
      onPlay: switch ((catalogId, musicbrainzId)) {
        (final id?, _) => () => playCatalogAlbum(
          actingOf(context),
          id,
          title: title,
        ),
        (null, final id?) when canStream => () => playReleaseGroup(
          actingOf(context),
          id,
          title: title,
        ),
        _ => null,
      },
      onTap: catalogId == null && musicbrainzId == null
          ? () {}
          : () => openPlace(
              ref,
              AlbumPlace(catalogId: catalogId, musicbrainzId: musicbrainzId),
            ),
    );
  }
}
