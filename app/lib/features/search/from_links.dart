import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/search/found_tracks.dart';
import 'package:modulo/features/search/shared_link_card.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/toasts.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/features/library/song_menu.dart';

/// Whether [text] is a link the server can add from: to YouTube, YouTube
/// Music, Bandcamp or SoundCloud. The server checks again.
bool isMusicLink(String text) {
  final uri = Uri.tryParse(text.trim());
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
    return false;
  }
  final host = uri.host.toLowerCase();
  return const {
        'youtube.com',
        'www.youtube.com',
        'm.youtube.com',
        'music.youtube.com',
        'youtu.be',
        'soundcloud.com',
        'www.soundcloud.com',
        'm.soundcloud.com',
        'bandcamp.com',
      }.contains(host) ||
      host.endsWith('.bandcamp.com');
}

/// Says that [what] was added to the library, with a way to open it.
void sayAdded(
  ScaffoldMessengerState messenger,
  WidgetRef ref,
  String what,
  String albumId,
) => messenger
  ..hideCurrentSnackBar()
  ..showSnackBar(
    actionToast(
      'Added "$what" to your library',
      label: 'Open',
      onPressed: () => openInLibrary(ref, AlbumPlace(catalogId: albumId)),
    ),
  );

/// Adds what [link] leads to into the library, says so, and offers to open
/// it. Returns whether it was added.
Future<bool> addLinkAndSay(
  BuildContext context,
  WidgetRef ref,
  String link, {
  required String what,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final added = await ref.read(serverApiProvider).addLink(link);
    ref.read(foundTracksProvider.notifier).learnAdded(added);
    ref.read(libraryEditorProvider).added(added.albumId);
    sayAdded(messenger, ref, what, added.albumId);
    return true;
  } on ServerException catch (error) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('Could not add "$what". ${error.message}')),
      );
    return false;
  }
}

/// Songs YouTube Music has that MusicBrainz did not find, under the
/// MusicBrainz songs of a search.
class YoutubeMusicSection extends StatelessWidget {
  const YoutubeMusicSection({super.key, required this.songs, this.limit});

  final List<YoutubeMusicSong> songs;

  /// At most this many, where the section shares a page.
  final int? limit;

  @override
  Widget build(BuildContext context) {
    if (songs.isEmpty) return const SizedBox.shrink();
    final shown = limit == null ? songs : songs.take(limit!);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('From YouTube Music'),
        for (final song in shown) YoutubeMusicTile(song: song),
      ],
    );
  }
}

/// A song from YouTube Music: tapped, it plays, and the rest of its album
/// after it, as a song MusicBrainz found does; its "+" adds its album to
/// the library, the audio fetched from YouTube itself; its heart makes it
/// a favorite.
class YoutubeMusicTile extends ConsumerStatefulWidget {
  const YoutubeMusicTile({super.key, required this.song});

  final YoutubeMusicSong song;

  @override
  ConsumerState<YoutubeMusicTile> createState() => _YoutubeMusicTileState();
}

class _YoutubeMusicTileState extends ConsumerState<YoutubeMusicTile> {
  bool _starting = false;
  bool _adding = false;

  YoutubeMusicSong get _song => widget.song;

  /// What "+" adds: the song's album, where YouTube Music names one.
  String get _what =>
      _song.albumLink == null ? _song.title : (_song.album ?? _song.title);

  /// Brings the song into the catalog with the rest of its album, where
  /// YouTube Music names it, or else on its own, and into the library if
  /// [library]. Returns what came in and where the song is in it.
  Future<(AddedFromLink, int)> _bringIn({required bool library}) async {
    final api = ref.read(serverApiProvider);
    final found = ref.read(foundTracksProvider.notifier);
    AddedFromLink? added;
    if (_song.albumLink case final albumLink?) {
      try {
        added = await api.addLink(albumLink, library: library);
      } on SignedOutException {
        rethrow;
      } on ServerUnreachableException {
        rethrow;
      } on ServerException {
        // The album could not be read: the song on its own will do.
      }
    }
    final index = added?.indexOf(_song.videoId);
    if (added == null || (index == null && !library)) {
      added = await api.addLink(_song.link, library: library);
    }
    found.learnAdded(added);
    if (library) ref.read(libraryEditorProvider).added(added.albumId);
    return (added, added.indexOf(_song.videoId) ?? 0);
  }

  /// Plays the song, and the rest of its album after it where YouTube Music
  /// names one: read, not added. Each comes into the catalog only as it
  /// plays.
  Future<void> _play() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _starting = true);
    try {
      final api = ref.read(serverApiProvider);
      LinkPreview? preview;
      if (_song.albumLink case final albumLink?) {
        try {
          preview = await api.previewLink(albumLink);
        } on SignedOutException {
          rethrow;
        } on ServerUnreachableException {
          rethrow;
        } on ServerException {
          // The album could not be read: the song on its own will do.
        }
      }
      int at(LinkPreview page) =>
          page.tracks.indexWhere((song) => song.source == _song.videoId);
      if (preview == null || at(preview) < 0) {
        preview = await api.previewLink(_song.link);
      }
      final page = preview;
      await ref.read(playbackProvider.notifier).playList([
        for (final song in page.tracks) QueueItem.fromLink(page, song),
      ], startAt: at(page) < 0 ? 0 : at(page));
    } on ServerException catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Could not play "${_song.title}". ${error.message}'),
        ),
      );
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _add() async {
    final messenger = ScaffoldMessenger.of(context);
    final what = _what;
    setState(() => _adding = true);
    try {
      final (added, _) = await _bringIn(library: true);
      sayAdded(messenger, ref, what, added.albumId);
    } on ServerException catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Could not add "$what". ${error.message}')),
        );
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<ListedTrack> _forFavorite() async {
    final (added, index) = await _bringIn(library: false);
    return added.tracks[index];
  }

  @override
  Widget build(BuildContext context) {
    final song = _song;
    final picture = song.picture;
    // Watched to be known when the song is tapped: the rest of its album
    // plays by streaming, which the queue only takes where the server can.
    ref.watch(canStreamProvider);
    final found = ref.watch(
      foundTracksProvider.select((found) => found[linkKey(song.videoId)]),
    );
    final trackId = found?.trackId ?? song.trackId;
    final albumId = found?.albumId ?? song.catalogAlbumId;
    final inLibrary =
        albumId != null && ref.watch(inLibraryProvider).contains(albumId);
    final (isCurrent, playing) = ref.watch(
      playbackProvider.select((state) {
        final current = state.current;
        final isCurrent =
            current != null &&
            (current.songSource == song.videoId ||
                current.track.id == trackId ||
                current.track.title == song.title &&
                    current.track.artist == song.artist);
        return (isCurrent, state.playing);
      }),
    );
    final what = _what;
    // As the queue would hold it on its own.
    final item = QueueItem(
      track: Track(
        id: 'link:${song.videoId}',
        title: song.title,
        duration: song.duration,
        artists: [ArtistCredit(name: song.artist)],
        renditions: const [],
      ),
      albumTitle: song.album ?? '',
      page: song.link,
      songSource: song.videoId,
      picture: picture,
    );
    final albumLink = song.albumLink;
    return TrackRow(
      drag: songPlayable(item, trackId: trackId),
      contextMenu: (context) => songMenu(
        context,
        ref,
        item,
        album: albumLink == null
            ? null
            : LinkPlace(
                link: albumLink,
                title: song.album ?? song.title,
                artist: song.artist,
                picture: picture,
              ),
        trackId: trackId,
        // With the rest of its album, as hearting it brings it.
        obtain: () async => (await _forFavorite()).track.id,
      ),
      leading: TrackCover(picture == null ? null : ArtSource.remote(picture)),
      title: song.title,
      subtitle: Text(
        [song.artist, ?song.album].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      current: isCurrent,
      playing: isCurrent && playing,
      busy: _starting,
      busyLabel: 'Starting ${song.title}',
      availability: Availability.streams,
      status: song.official ? null : 'Video',
      duration: switch (song.duration) {
        final duration? => formatDuration(duration),
        null => null,
      },
      favorite: FoundFavoriteButton(
        trackId: trackId,
        title: song.title,
        obtain: _forFavorite,
      ),
      menu: _adding
          ? const Padding(
              padding: EdgeInsets.all(12),
              child: SmallSpinner(size: 20),
            )
          : inLibrary
          ? IconButton(
              tooltip: 'Open "$what"',
              onPressed: () =>
                  openInLibrary(ref, AlbumPlace(catalogId: albumId)),
              icon: Icon(
                Icons.check_circle,
                color: ModuloColors.of(context).accent,
              ),
            )
          : IconButton(
              tooltip: 'Add "$what" to your library',
              onPressed: _add,
              icon: const Icon(Icons.add_circle_outline),
            ),
      onTap: _starting ? null : _play,
    );
  }
}

/// What a link leads to, once the server has read it, with a way to add
/// it: in Search, when a link is typed, and in the dialog that asks for one.
class LinkPreviewCard extends StatelessWidget {
  const LinkPreviewCard({
    super.key,
    required this.preview,
    required this.onAdd,
    this.adding = false,
  });

  final LinkPreview preview;
  final VoidCallback onAdd;
  final bool adding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final picture = preview.picture;
    final songs = preview.tracks.length;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        ArtImage(
          source: picture == null ? null : ArtSource.remote(picture),
          size: 96,
          icon: Icons.album,
        ),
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
                [
                  preview.artist,
                  ?preview.year,
                  songs == 1 ? '1 song' : '$songs songs',
                ].join(' · '),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.textSecondary,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: Space.md),
              FilledButton.icon(
                onPressed: adding ? null : onAdd,
                icon: adding
                    ? const SmallSpinner(size: 18)
                    : const Icon(Icons.library_add),
                label: const Text('Add to your library'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A link typed into Search: read by the server, and offered to add.
class LinkResult extends ConsumerStatefulWidget {
  const LinkResult({super.key, required this.link});

  final String link;

  @override
  ConsumerState<LinkResult> createState() => _LinkResultState();
}

final linkPreviewProvider = FutureProvider.autoDispose
    .family<LinkPreview, String>(
      (ref, link) => ref.watch(serverApiProvider).previewLink(link),
    );

class _LinkResultState extends ConsumerState<LinkResult> {
  bool _adding = false;

  Future<void> _add(LinkPreview preview) async {
    setState(() => _adding = true);
    await addLinkAndSay(context, ref, widget.link, what: preview.title);
    if (mounted) setState(() => _adding = false);
  }

  @override
  Widget build(BuildContext context) {
    final preview = ref.watch(linkPreviewProvider(widget.link));
    return ListView(
      padding: const EdgeInsets.all(Space.lg),
      children: [
        const SectionTitle('From this link'),
        preview.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(Space.xl),
            child: Center(child: SmallSpinner(label: 'Reading link…')),
          ),
          error: (error, _) => Text(switch (error) {
            ServerException(:final message) => message,
            _ => '$error',
          }),
          data: (preview) => switch (preview.shared) {
            final shared? => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SharedLinkCard(preview: preview),
                if (shared.kind != ShareKind.song) ...[
                  const SizedBox(height: Space.lg),
                  SharedLinkSongs(shared: shared),
                ],
              ],
            ),
            null => LinkPreviewCard(
              preview: preview,
              adding: _adding,
              onAdd: () => _add(preview),
            ),
          },
        ),
      ],
    );
  }
}

/// Asks for a link and adds what it leads to.
Future<void> showAddFromLink(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => const _AddFromLinkDialog(),
);

class _AddFromLinkDialog extends ConsumerStatefulWidget {
  const _AddFromLinkDialog();

  @override
  ConsumerState<_AddFromLinkDialog> createState() => _AddFromLinkDialogState();
}

class _AddFromLinkDialogState extends ConsumerState<_AddFromLinkDialog> {
  final _link = TextEditingController();
  LinkPreview? _preview;
  String? _problem;
  bool _reading = false;
  bool _adding = false;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final link = _link.text.trim();
    if (!canAddFromLink(link)) {
      setState(() {
        _problem =
            'Paste a link to YouTube, YouTube Music, Bandcamp or SoundCloud, '
            'or a share link.';
        _preview = null;
      });
      return;
    }
    setState(() {
      _reading = true;
      _problem = null;
      _preview = null;
    });
    try {
      final preview = await ref.read(serverApiProvider).previewLink(link);
      if (mounted) setState(() => _preview = preview);
    } on ServerException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _add(LinkPreview preview) async {
    setState(() => _adding = true);
    final navigator = Navigator.of(context);
    final added = await addLinkAndSay(
      context,
      ref,
      _link.text.trim(),
      what: preview.title,
    );
    if (!mounted) return;
    setState(() => _adding = false);
    if (added) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    return AlertDialog(
      title: const Text('Add from a link'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'A song, album or playlist from YouTube, YouTube Music, '
              'Bandcamp or SoundCloud, or a share link from this server.',
            ),
            const SizedBox(height: Space.md),
            TextField(
              controller: _link,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                hintText: 'https://music.youtube.com/watch?v=…',
                errorText: _problem,
                errorMaxLines: 3,
              ),
              onSubmitted: (_) => _read(),
            ),
            if (_reading) ...[
              const SizedBox(height: Space.lg),
              const Center(child: SmallSpinner(label: 'Reading link…')),
            ],
            if (preview != null) ...[
              const SizedBox(height: Space.lg),
              if (preview.shared != null)
                SharedLinkCard(
                  preview: preview,
                  onDone: () => Navigator.of(context).pop(),
                )
              else
                LinkPreviewCard(
                  preview: preview,
                  adding: _adding,
                  onAdd: () => _add(preview),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        if (preview == null)
          FilledButton(
            onPressed: _reading ? null : _read,
            child: const Text('Go'),
          ),
      ],
    );
  }
}
