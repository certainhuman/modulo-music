import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/search/found_tracks.dart';
import 'package:modulo/features/share/share_links.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/track_row.dart';

// Every song listed has a menu, whether the catalog has it yet or not: one
// only MusicBrainz knows, as on an album page or in a search, or one from a
// link. Each is a [QueueItem] as it would be played, and is brought into
// the catalog, as playing it would bring it, only for what needs it there.

/// The catalog's track for [item], where it has one: its own, or the one
/// the song became once played, added or hearted here.
String? knownTrackId(Map<String, FoundTrack> found, QueueItem item) {
  if (!item.isUpcoming) return item.track.id;
  if (item.recording case final recording?) {
    return found[recordingKey(recording)]?.trackId;
  }
  if (item.songSource case final source?) {
    return found[linkKey(source)]?.trackId;
  }
  return null;
}

/// Brings [item] into the catalog as a song on its own, as playing it
/// would, and remembers what it became.
Future<Track> bringInSong(WidgetRef ref, QueueItem item) =>
    bringInSongBy(ref.read, item);

/// Reads a provider: a widget's `ref.read`, or a container's, which
/// outlives the widget, for what goes on after it may be gone.
typedef ProviderReader = T Function<T>(ProviderListenable<T> provider);

/// [bringInSong], reading through [read].
Future<Track> bringInSongBy(ProviderReader read, QueueItem item) async {
  final api = read(serverApiProvider);
  final found = read(foundTracksProvider.notifier);
  if (item.recording case final recording?) {
    final added = await api.listen(recording);
    found.learn(recordingKey(recording), (trackId: added.id, albumId: null));
    return added;
  }
  final (page, source) = (item.page, item.songSource);
  if (page == null || source == null) return item.track;
  final added = await api.listenLink(page, source);
  found.learn(linkKey(source), (trackId: added.id, albumId: null));
  return added;
}

/// The catalog's tracks for [items], as a playlist holds them: those it
/// has not got yet brought in first, as playing them would.
Future<List<String>> catalogTrackIds(WidgetRef ref, List<QueueItem> items) =>
    catalogTrackIdsBy(ref.read, items);

/// [catalogTrackIds], reading through [read].
Future<List<String>> catalogTrackIdsBy(
  ProviderReader read,
  List<QueueItem> items,
) async {
  final found = read(foundTracksProvider);
  return [
    for (final item in items)
      knownTrackId(found, item) ?? (await bringInSongBy(read, item)).id,
  ];
}

/// A song the catalog may not have yet, to pick up: as [item], or as
/// [items] gives it where its row plays it so. [trackId] is its track
/// where the catalog is known to have it, as for [songMenu].
Playable songPlayable(
  QueueItem item, {
  String? trackId,
  FutureOr<List<QueueItem>> Function()? items,
  FutureOr<List<QueueItem>> Function()? queued,
}) {
  final known = trackId ?? (item.isUpcoming ? null : item.track.id);
  return Playable(
    title: item.track.title,
    items: items ?? () => [item],
    art: item.art,
    share: known == null ? null : (ShareKind.song, known),
    radio: switch ((item.recording, known)) {
      (final recording?, _) => RecordingSeed(recording),
      (null, final id?) => TrackSeed(id),
      _ => null,
    },
    radioFirst: item,
    queued: queued,
  );
}

/// The page of [item]'s album, where it has one to open.
Place? albumPlaceOf(QueueItem item) => switch ((
  item.albumId,
  item.albumMusicbrainzId,
  item.page,
)) {
  (final id?, _, _) => AlbumPlace(catalogId: id),
  (null, final musicbrainzId?, _) => AlbumPlace(musicbrainzId: musicbrainzId),
  // A song of a YouTube Music album has its page.
  (null, null, final page?) when item.albumTitle.isNotEmpty => LinkPlace(
    link: page,
    title: item.albumTitle,
    picture: item.picture,
  ),
  _ => null,
};

/// The menu of a song the catalog may not have yet: what a track's menu
/// offers, those that need it in the catalog bringing it in first.
///
/// [queue] offers to put it in the queue, where it is not there already.
/// [album] is its album's page, unless it is on the page shown. [current]
/// is for the song playing, whose radio can be stopped from it. [trackId]
/// is its track where the catalog is known to have it, as a search may
/// say. [obtain] brings it in otherwise than as a song on its own, and
/// gives its track. [leaving] is done before going to another page, as
/// closing the player.
List<MenuEntry> songMenu(
  BuildContext context,
  WidgetRef ref,
  QueueItem item, {
  bool queue = true,
  Place? album,
  bool current = false,
  String? trackId,
  Future<String> Function()? obtain,
  VoidCallback? leaving,
}) {
  if (!item.isUpcoming) {
    return TrackMenu.entries(
      context,
      ref,
      item.listed,
      queued: queue ? null : item,
      current: current,
      onAlbum: album == null,
      leaving: leaving,
    );
  }
  final title = item.track.title;
  final online = ref.read(onlineProvider);
  // It plays by streaming until it is in the catalog.
  final streams = ref.read(canStreamProvider);
  final known = trackId ?? knownTrackId(ref.read(foundTracksProvider), item);
  Future<String> obtained() async =>
      known ??
      await (obtain?.call() ?? bringInSong(ref, item).then((it) => it.id));
  final radio = ref.read(playbackProvider).radio;
  final artists = [
    for (final credit in item.track.artists) ?ArtistPlace.of(credit),
  ];
  void go(Place place) {
    leaving?.call();
    openPlace(ref, place);
  }

  return [
    if (queue) ...queueEntries(context, ref, what: title, items: () => [item]),
    switch ((item.recording, known)) {
      (final recording?, _) => radioMenuItem(
        context,
        ref,
        RecordingSeed(recording),
        title: title,
        first: item,
      ),
      (null, final id?) => radioMenuItem(
        context,
        ref,
        TrackSeed(id),
        title: title,
        first: item,
      ),
      // A song from a link has no recording to build a station on: its
      // track does, once the catalog has it.
      _ => MenuAction(
        'Start radio',
        () => unawaited(_radioOfLinkSong(context, ref, item, obtained)),
        icon: Icons.sensors,
        enabled: online && streams,
      ),
    },
    if (current && radio != null)
      MenuAction(
        'Stop radio',
        ref.read(playbackProvider.notifier).stopRadio,
        icon: Icons.stop_circle_outlined,
      ),
    const MenuDivider(),
    addToPlaylistEntry(context, ref, (
      what: title,
      trackIds: () async => [await obtained()],
    )),
    const MenuDivider(),
    if (album != null)
      MenuAction('Go to album', () => go(album), icon: Icons.album_outlined),
    for (final artist in artists)
      MenuAction(
        artists.length == 1 ? 'Go to artist' : 'Go to ${artist.name}',
        () => go(artist),
        icon: Icons.person_outline,
      ),
    const MenuDivider(),
    // A link is to the catalog's track, once there is one.
    if (known != null) shareLinkMenuItem(context, ref, ShareKind.song, known),
  ];
}

Future<void> _radioOfLinkSong(
  BuildContext context,
  WidgetRef ref,
  QueueItem item,
  Future<String> Function() obtained,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final trackId = await obtained();
    await ref
        .read(playbackProvider.notifier)
        .startRadio(TrackSeed(trackId), title: item.track.title, first: item);
  } on ServerException catch (error) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(error.message)));
  }
}

/// The menu of a song in the queue, or of the one playing ([current]),
/// without putting it in the queue again. [leaving] as for [songMenu].
List<MenuEntry> queuedSongMenu(
  BuildContext context,
  WidgetRef ref,
  QueueItem item, {
  bool current = false,
  VoidCallback? leaving,
}) => songMenu(
  context,
  ref,
  item,
  queue: false,
  album: albumPlaceOf(item),
  current: current,
  leaving: leaving,
);

/// A row's "…", shown as the pointer comes over the row and while its menu
/// is open. Not on a phone, where the row opens the same menu when held,
/// and the button would only crowd it.
class RowMenuButton extends ConsumerStatefulWidget {
  const RowMenuButton({super.key, required this.entries});

  final MenuEntries entries;

  @override
  ConsumerState<RowMenuButton> createState() => _RowMenuButtonState();
}

class _RowMenuButtonState extends ConsumerState<RowMenuButton> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    if (isPhone(context)) return const SizedBox.shrink();
    // Rebuilt when the server comes and goes, for what needs it.
    ref.watch(onlineProvider);
    return RevealOnRowHover(
      // Kept while its menu is open, which the pointer has gone to.
      always: _open,
      child: MoreButton(
        compact: true,
        onOpenChanged: (open) => setState(() => _open = open),
        entries: widget.entries,
      ),
    );
  }
}
