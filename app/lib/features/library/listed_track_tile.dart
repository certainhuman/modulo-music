import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/features/upgrades/upgrade_mark.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/features/upgrades/upgrades_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/features/share/share_links.dart';

/// Where a listed track's album is: in the catalog, or, for a song added on
/// its own, as MusicBrainz knows it.
extension ListedTrackAlbum on ListedTrack {
  /// The cover it shows: its album's.
  ArtSource? get art => switch ((album, releaseGroup)) {
    (final album?, _) => ArtSource.album(album.id),
    (null, final group?) => ArtSource.releaseGroup(group.musicbrainzId),
    _ => null,
  };

  /// Its album's name, and the place its album is opened at.
  (String, AlbumPlace)? get albumLink => switch ((album, releaseGroup)) {
    (final album?, _) => (album.title, AlbumPlace(catalogId: album.id)),
    (null, final group?) => (
      group.title,
      AlbumPlace(musicbrainzId: group.musicbrainzId),
    ),
    _ => null,
  };
}

/// Something else that can be done with a track, offered in its menu.
class TrackAction {
  const TrackAction(this.label, this.run, {this.icon});

  final String label;
  final VoidCallback run;
  final IconData? icon;
}

/// The menu at the end of a track's row: going to its album and artists,
/// adding it to a playlist, and whatever [more] the place it is shown in
/// has to offer. On a desktop it shows while the row is pointed at, as the
/// heart does.
class TrackMenu extends ConsumerStatefulWidget {
  const TrackMenu({
    super.key,
    required this.track,
    this.more = const [],
    this.onAlbum = false,
  });

  final ListedTrack track;

  /// Changes kept on the server, so offered only while it can be reached.
  final List<TrackAction> more;

  /// Whether it is shown on its album's page, so going there is no use.
  final bool onAlbum;

  /// What the menu offers, for the button and for a right click or long
  /// press on the row: the queue first, then playlists, then going
  /// elsewhere, then the rest.
  static List<MenuEntry> entries(
    BuildContext context,
    WidgetRef ref,
    ListedTrack track, {
    List<TrackAction> more = const [],
    bool onAlbum = false,
    QueueItem? playing,
    VoidCallback? leaving,
  }) {
    // Playlists are kept on the server, as is all but going elsewhere.
    final online = ref.read(onlineProvider);
    final album = track.albumLink;
    final artists = [
      for (final credit in track.track.artists) ?ArtistPlace.of(credit),
    ];
    // A song the server has yet to add, as one that streams before it is
    // played, can be neither kept in a playlist, shared nor bettered.
    final inCatalog = !(playing?.isUpcoming ?? false);
    final radio = ref.read(playbackProvider.select((state) => state.radio));
    void go(Place place) {
      leaving?.call();
      openPlace(ref, place);
    }

    return [
      // What is playing is already in the queue.
      if (playing == null)
        for (final next in [true, false])
          MenuAction(next ? 'Play next' : 'Add to queue', () {
            final messenger = ScaffoldMessenger.of(context);
            ref
                .read(playbackProvider.notifier)
                .enqueueAndSay(
                  [QueueItem.listed(track)],
                  next: next,
                  what: track.track.title,
                  say: (message) => messenger
                    ..hideCurrentSnackBar()
                    ..showSnackBar(SnackBar(content: Text(message))),
                );
          }, icon: next ? playNextIcon : addToQueueIcon),
      radioMenuItem(
        context,
        ref,
        switch (playing?.recording) {
          final recording? => RecordingSeed(recording),
          null => TrackSeed(track.track.id),
        },
        title: track.track.title,
        first: playing ?? QueueItem.listed(track),
      ),
      if (playing != null && radio != null)
        MenuAction(
          'Stop radio',
          ref.read(playbackProvider.notifier).stopRadio,
          icon: Icons.stop_circle_outlined,
        ),
      const MenuDivider(),
      if (inCatalog)
        addToPlaylistEntry(context, ref, (
          what: track.track.title,
          trackIds: () => [track.track.id],
        )),
      const MenuDivider(),
      if (album != null && !onAlbum)
        MenuAction(
          'Go to album',
          () => go(album.$2),
          icon: Icons.album_outlined,
        ),
      for (final artist in artists)
        MenuAction(
          // Which, when there are several.
          artists.length == 1 ? 'Go to artist' : 'Go to ${artist.name}',
          () => go(artist),
          icon: Icons.person_outline,
        ),
      const MenuDivider(),
      if (inCatalog) ...[
        shareLinkMenuItem(context, ref, ShareKind.song, track.track.id),
        // Asked for there and then; one this person asked for lately leads
        // to how it is going, or went, where it can be asked for again.
        switch (ref.read(myUpgradeProvider(track.track.id))) {
          null => MenuAction(
            'Find better audio',
            () => upgradeTrack(context, track),
            icon: Icons.auto_awesome_outlined,
            enabled: online,
          ),
          final mine => MenuAction(
            mine.status.isBusy
                ? 'See how the upgrade is going'
                : 'See how the upgrade went',
            () {
              leaving?.call();
              openUpgrades(ref, trackId: track.track.id);
            },
            icon: Icons.auto_awesome_outlined,
            enabled: online,
          ),
        },
      ],
      const MenuDivider(),
      for (final action in more)
        MenuAction(
          action.label,
          action.run,
          icon: action.icon,
          enabled: online,
        ),
    ];
  }

  /// The menu of what is playing, wherever it is shown: as a track's, but
  /// for going on with it rather than queueing it, with its radio, and a
  /// way to stop the radio playing. [leaving] is done before a way to
  /// another page, as closing the player it is in.
  static List<MenuEntry> forPlaying(
    BuildContext context,
    WidgetRef ref,
    QueueItem current, {
    VoidCallback? leaving,
  }) =>
      entries(context, ref, current.listed, playing: current, leaving: leaving);

  /// What the menu of what is playing is of, over it on a phone.
  static MenuSubject playingSubject(QueueItem current) => MenuSubject(
    title: current.track.title,
    detail: Text(current.track.artist),
    art: ArtImage(source: current.art, size: 44, icon: Icons.music_note),
  );

  @override
  ConsumerState<TrackMenu> createState() => _TrackMenuState();
}

/// What is playing's menu on [child]: from a right click or the menu key,
/// or held on a phone. [inPlayer] where it is in the full player, which goes
/// out of the way of a page the menu opens.
class PlayingMenuArea extends ConsumerWidget {
  const PlayingMenuArea({
    super.key,
    required this.current,
    required this.child,
    this.inPlayer = false,
  });

  final QueueItem current;
  final Widget child;
  final bool inPlayer;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ContextMenuArea(
    entries: _playingEntries(context, ref, current, inPlayer: inPlayer),
    subject: TrackMenu.playingSubject(current),
    child: child,
  );
}

/// The "…" of what is playing, with its menu. [inPlayer] as for
/// [PlayingMenuArea].
class PlayingMoreButton extends ConsumerWidget {
  const PlayingMoreButton({
    super.key,
    required this.current,
    this.inPlayer = false,
    this.compact = false,
  });

  final QueueItem current;
  final bool inPlayer;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MoreButton(
    compact: compact,
    subject: TrackMenu.playingSubject(current),
    entries: _playingEntries(context, ref, current, inPlayer: inPlayer),
  );
}

MenuEntries _playingEntries(
  BuildContext context,
  WidgetRef ref,
  QueueItem current, {
  required bool inPlayer,
}) =>
    (menu) => TrackMenu.forPlaying(
      menu,
      ref,
      current,
      leaving: inPlayer ? () => Navigator.of(context).pop() : null,
    );

class _TrackMenuState extends ConsumerState<TrackMenu> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    // On a phone the row opens the same menu when held, and the button
    // would only crowd it.
    if (isPhone(context)) return const SizedBox.shrink();
    // Rebuilt when the server comes and goes, for what needs it.
    ref.watch(onlineProvider);
    return RevealOnRowHover(
      // Kept while its menu is open, which the pointer has gone to.
      always: _open,
      child: MoreButton(
        compact: true,
        onOpenChanged: (open) => setState(() => _open = open),
        entries: (context) => TrackMenu.entries(
          context,
          ref,
          widget.track,
          more: widget.more,
          onAlbum: widget.onAlbum,
        ),
      ),
    );
  }
}

/// A row for a track shown away from its album: in favorites, in a
/// playlist, or among an artist's popular songs.
class ListedTrackTile extends ConsumerWidget {
  const ListedTrackTile({
    super.key,
    required this.listed,
    required this.onPlay,
    this.more = const [],
    this.handle,
    this.theirs,
  });

  final ListedTrack listed;

  /// Plays the list this row is in, from this row.
  final VoidCallback onPlay;

  /// Further things to offer in the row's menu.
  final List<TrackAction> more;

  /// A drag handle, where rows can be reordered.
  final Widget? handle;

  /// On an artist's page, which of a track's credits are theirs. Its second
  /// line then names only who else is on it, as "ft. B & C", and it has
  /// none if nobody is; the album keeps its column on a wide screen.
  final bool Function(ArtistCredit credit)? theirs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = listed.track;
    final (isCurrent, playing) = ref.watch(
      playbackProvider.select(
        (state) => (state.current?.track.id == track.id, state.playing),
      ),
    );
    final saved = ref.watch(
      downloadsProvider.select((downloads) => downloads.isSaved(track.id)),
    );
    final online = ref.watch(onlineProvider);
    final streaming = ref.watch(canStreamProvider);
    final duration = track.duration;
    // Where an upgrade this person asked for has got to, or that it got
    // better audio lately: marked in place of where its audio is, for a
    // track without any too, as an upgrade gets it some. What audio it got
    // is as the server has it now, as this row may be older.
    final mine = online ? ref.watch(myUpgradeProvider(track.id)) : null;
    final upgradeMark = mine == null
        ? null
        : rowUpgradeMark(
            mine.status,
            now: ref.read(clockProvider)(),
            audio: mine.audio ?? track.renditions.firstOrNull?.description,
          );
    final availability = switch (track.isPlayable) {
      _ when saved => Availability.downloaded,
      // Offline, audio that is only on the server cannot be played.
      _ when !online => Availability.notDownloaded,
      true => Availability.onServer,
      false when streaming => Availability.streams,
      false => Availability.none,
    };
    // Why a row that cannot be played is grayed out.
    final status = availability == Availability.none ? 'No audio' : null;
    // Where the artist cannot be told among its credits, they all stand.
    final featured = switch (theirs) {
      final theirs? when track.artists.any(theirs) => featuredParts(
        track.artists,
        theirs,
      ),
      _ => null,
    };

    return TrackRow(
      enabled: saved || (online && (track.isPlayable || streaming)),
      current: isCurrent,
      playing: isCurrent && playing,
      leading: TrackCover(listed.art),
      title: track.title,
      subtitle: switch (featured) {
        null => LinkedText(
          joinParts([
            creditParts(track.artists, printed: track.artist),
            if (listed.albumLink case (final title, final place)?)
              [LinkPart(title, place)],
          ]),
        ),
        [] => null,
        _ => LinkedText(featured),
      },
      // On a wide screen, the album has a column of its own.
      wideSubtitle: featured == null
          ? LinkedText(creditParts(track.artists, printed: track.artist))
          : null,
      album: switch (listed.albumLink) {
        (final title, final place)? => LinkedText([
          LinkPart(title, place),
        ], maxLines: 1),
        null => null,
      },
      status: status,
      availability: availability,
      mark: upgradeMark,
      progress: upgradeMark == null ? null : rowUpgradeProgress(mine!.status),
      duration: duration == null ? null : formatDuration(duration),
      favorite: FavoriteButton(track: listed),
      menu: TrackMenu(track: listed, more: more),
      contextMenu: (context) =>
          TrackMenu.entries(context, ref, listed, more: more),
      handle: handle,
      onTap: onPlay,
    );
  }
}
