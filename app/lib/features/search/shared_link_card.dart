import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/search/from_links.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/toasts.dart';

/// Whether [text] is a link to a Modulo server's shared page,
/// `…/s/{token}`. Whether it is this server's, and still works, is for the
/// server to say.
bool isShareLink(String text) {
  final uri = Uri.tryParse(text.trim());
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty) {
    return false;
  }
  return RegExp(r'^/s/[A-Za-z0-9_-]{24}/?$').hasMatch(uri.path);
}

/// Whether [text] is a link the server can add from: to one of the music
/// sites, or to a shared page.
bool canAddFromLink(String text) => isMusicLink(text) || isShareLink(text);

/// What a link to one of this server's shared pages is to, with what can
/// be done with it: an album added to the library, a song made a favorite,
/// its album added or the song put in a playlist, a playlist put among the
/// person's to follow. Once it is theirs, its button opens it.
class SharedLinkCard extends ConsumerStatefulWidget {
  const SharedLinkCard({super.key, required this.preview, this.onDone});

  final LinkPreview preview;

  /// Called once it has been added or opened: the dialog asking for a link
  /// closes.
  final VoidCallback? onDone;

  @override
  ConsumerState<SharedLinkCard> createState() => _SharedLinkCardState();
}

class _SharedLinkCardState extends ConsumerState<SharedLinkCard> {
  bool _adding = false;

  LinkPreview get _preview => widget.preview;
  SharedPreview get _shared => widget.preview.shared!;

  /// The album the library would get: the one shared, or the song's.
  String get _albumTitle => switch (_shared.kind) {
    ShareKind.album => _preview.title,
    _ => _shared.tracks.firstOrNull?.album?.title ?? _preview.title,
  };

  void _open(Place place) {
    openInLibrary(ref, place);
    widget.onDone?.call();
  }

  Future<void> _addAlbum() async {
    setState(() => _adding = true);
    final added = await addLinkAndSay(
      context,
      ref,
      _preview.url,
      what: _albumTitle,
    );
    if (!mounted) return;
    setState(() => _adding = false);
    if (added) widget.onDone?.call();
  }

  Future<void> _followPlaylist() async {
    final messenger = ScaffoldMessenger.of(context);
    final title = _preview.title;
    setState(() => _adding = true);
    try {
      final added = await ref
          .read(serverApiProvider)
          .addPlaylistLink(_preview.url);
      ref.invalidate(playlistsProvider);
      final id = added.playlist?.id ?? _shared.id;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          actionToast(
            'Added "$title" to your playlists',
            label: 'Open',
            onPressed: () => openInLibrary(ref, PlaylistPlace(id)),
          ),
        );
      widget.onDone?.call();
    } on ServerException catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Could not add "$title". ${error.message}')),
        );
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final shared = _shared;
    final preview = _preview;
    final songs = shared.tracks.length;
    final details = switch (shared.kind) {
      ShareKind.song => [
        preview.artist,
        ?shared.tracks.firstOrNull?.album?.title,
      ],
      ShareKind.album => [
        preview.artist,
        ?preview.year,
        songs == 1 ? '1 song' : '$songs songs',
      ],
      ShareKind.playlist => [
        'Playlist',
        if (preview.artist.isNotEmpty) preview.artist,
        songs == 1 ? '1 song' : '$songs songs',
      ],
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        CollectionArtView(art: _art(shared), size: 96),
        const SizedBox(width: Space.lg),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                preview.title,
                style: theme.textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: Space.xs),
              Text(
                details.join(' · '),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.textSecondary,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: Space.md),
              Wrap(
                spacing: Space.xs,
                runSpacing: Space.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: _actions(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _actions() {
    final shared = _shared;
    switch (shared.kind) {
      case ShareKind.album:
        return [_albumButton(shared.id, label: 'Add to your library')];
      case ShareKind.song:
        final song = shared.tracks.firstOrNull;
        return [
          if (shared.albumId case final albumId?)
            _albumButton(albumId, label: 'Add album'),
          if (song != null) ...[
            FavoriteButton(track: song),
            AddToPlaylistButton(
              adding: (what: _preview.title, trackIds: () => [song.track.id]),
            ),
          ],
        ];
      case ShareKind.playlist:
        final theirs =
            ref
                .watch(playlistsProvider)
                .value
                ?.any((playlist) => playlist.id == shared.id) ??
            false;
        if (theirs) {
          return [
            _isTheirs(
              'In your playlists',
              tooltip: 'Open "${_preview.title}"',
              place: PlaylistPlace(shared.id),
            ),
          ];
        }
        return [
          FilledButton.icon(
            onPressed: _adding ? null : _followPlaylist,
            icon: _adding
                ? const SmallSpinner(size: 18)
                : const Icon(Icons.playlist_add),
            label: const Text('Add to your playlists'),
          ),
        ];
    }
  }

  /// Adds the album [albumId] to the library, or, once it is there, opens
  /// it.
  Widget _albumButton(String albumId, {required String label}) {
    if (ref.watch(inLibraryProvider).contains(albumId)) {
      return _isTheirs(
        'In your library',
        tooltip: 'Open "$_albumTitle"',
        place: AlbumPlace(catalogId: albumId),
      );
    }
    final button = FilledButton.icon(
      onPressed: _adding ? null : _addAlbum,
      icon: _adding
          ? const SmallSpinner(size: 18)
          : const Icon(Icons.library_add),
      label: Text(label),
    );
    return _shared.kind == ShareKind.album
        ? button
        : Tooltip(message: 'Add "$_albumTitle" to your library', child: button);
  }

  Widget _isTheirs(
    String label, {
    required String tooltip,
    required Place place,
  }) => Tooltip(
    message: tooltip,
    child: FilledButton.tonalIcon(
      onPressed: () => _open(place),
      icon: Icon(Icons.check_circle, color: ModuloColors.of(context).accent),
      label: Text(label),
    ),
  );
}

/// What a shared item is pictured by.
CollectionArt _art(SharedPreview shared) {
  final sources = [
    for (final cover in shared.covers)
      if (cover.albumId case final id?)
        ArtSource.album(id)
      else if (cover.releaseGroupId case final id?)
        ArtSource.releaseGroup(id),
  ];
  return switch (shared.kind) {
    ShareKind.playlist => MosaicArt(sources),
    _ => CoverArt(sources.firstOrNull ?? shared.tracks.firstOrNull?.art),
  };
}

/// The songs a link to a shared album or playlist is to, under its card in
/// Search: each plays the list from it, and has its heart and menu.
class SharedLinkSongs extends ConsumerWidget {
  const SharedLinkSongs({super.key, required this.shared});

  final SharedPreview shared;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Watched to be known when a song is tapped.
    ref.watch(canStreamProvider);
    final tracks = shared.tracks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, listed) in tracks.indexed)
          ListedTrackTile(
            listed: listed,
            onPlay: () => ref.read(playbackProvider.notifier).playList([
              for (final track in tracks) QueueItem.listed(track),
            ], startAt: index),
          ),
      ],
    );
  }
}
