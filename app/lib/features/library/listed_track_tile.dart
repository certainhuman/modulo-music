import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/features/listening/heard_words.dart';
import 'package:modulo/features/upgrades/upgrade_mark.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/features/upgrades/upgrades_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/availability.dart';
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
  const TrackAction(this.label, this.run, {this.icon, this.offline = false});

  final String label;
  final VoidCallback run;
  final IconData? icon;

  /// Whether it can be done without the server, to be sent once it is
  /// back.
  final bool offline;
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

  /// Changes kept on the server, so offered only while it can be reached,
  /// unless they can wait to be sent.
  final List<TrackAction> more;

  /// Whether it is shown on its album's page, so going there is no use.
  final bool onAlbum;

  /// What the menu offers, for the button and for a right click or long
  /// press on the row: the queue first, then playlists, then going
  /// elsewhere, then the rest.
  ///
  /// [queued] is the track as it is in the queue, where it is there
  /// already, and [current] whether it is the one playing, whose radio can
  /// be stopped from it. [leaving] is done before going to another page, as
  /// closing the player.
  static List<MenuEntry> entries(
    BuildContext context,
    WidgetRef ref,
    ListedTrack track, {
    List<TrackAction> more = const [],
    bool onAlbum = false,
    QueueItem? queued,
    bool current = false,
    VoidCallback? leaving,
  }) {
    // Playlists are kept on the server, as is all but going elsewhere.
    final online = ref.read(onlineProvider);
    final album = track.albumLink;
    final artists = [
      for (final credit in track.track.artists) ?ArtistPlace.of(credit),
    ];
    final radio = ref.read(playbackProvider.select((state) => state.radio));
    void go(Place place) {
      leaving?.call();
      openPlace(ref, place);
    }

    return [
      if (queued == null)
        ...queueEntries(
          context,
          ref,
          what: track.track.title,
          items: () => [QueueItem.listed(track)],
        ),
      radioMenuItem(
        context,
        ref,
        TrackSeed(track.track.id),
        title: track.track.title,
        first: queued ?? QueueItem.listed(track),
      ),
      if (current && radio != null)
        MenuAction(
          'Stop radio',
          ref.read(playbackProvider.notifier).stopRadio,
          icon: Icons.stop_circle_outlined,
        ),
      const MenuDivider(),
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
      shareLinkMenuItem(context, ref, ShareKind.song, track.track.id),
      ?songDownloadEntry(ref, track),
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
      const MenuDivider(),
      for (final action in more)
        MenuAction(
          action.label,
          action.run,
          icon: action.icon,
          enabled: online || action.offline,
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
  }) => queuedSongMenu(context, ref, current, current: true, leaving: leaving);

  /// What the menu of what is playing is of, over it on a phone: with how
  /// often it was played, where the server says.
  static MenuSubject playingSubject(QueueItem current) => MenuSubject(
    title: current.track.title,
    detail: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(current.track.artist),
        SongHeardLine(trackId: current.track.id),
      ],
    ),
    art: ArtImage(source: current.art, size: 44, icon: Icons.music_note),
  );

  @override
  ConsumerState<TrackMenu> createState() => _TrackMenuState();
}

/// Downloads [listed] on its own, or stops keeping it so, as a menu entry:
/// where something else keeps it already, such as its album's download,
/// says so, grayed out. None where nothing can be downloaded, as in a web
/// browser, or for a song the server has no audio for.
MenuAction? songDownloadEntry(WidgetRef ref, ListedTrack listed) {
  if (!ref.read(downloadsAvailableProvider)) return null;
  final id = listed.track.id;
  final downloads = ref.read(downloadsProvider);
  final notifier = ref.read(downloadsProvider.notifier);
  if (downloads.keepsSong(id)) {
    return MenuAction(
      'Remove download',
      () => unawaited(notifier.removeSong(id)),
      icon: Icons.file_download_off_outlined,
    );
  }
  if (downloads.isSaved(id) || downloads.isQueued(id)) {
    final saved = downloads.isSaved(id);
    return MenuAction(
      saved ? Availability.downloaded.label : Availability.downloading.label,
      () {},
      icon: saved
          ? Availability.downloaded.icon
          : Availability.downloading.icon,
      enabled: false,
    );
  }
  if (!listed.track.isPlayable) return null;
  return MenuAction(
    'Download',
    () => unawaited(notifier.keepSong(listed)),
    icon: Icons.arrow_circle_down_outlined,
    // It comes from the server.
    enabled: ref.read(onlineProvider),
  );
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
  @override
  Widget build(BuildContext context) => RowMenuButton(
    entries: (context) => TrackMenu.entries(
      context,
      ref,
      widget.track,
      more: widget.more,
      onAlbum: widget.onAlbum,
    ),
  );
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
    this.pending = false,
    this.pick,
    this.plays,
    this.playsForLength = false,
    this.albumUnder = false,
  });

  final ListedTrack listed;

  /// Whether it was added where the server could not be told, and waits to
  /// be sent: marked so in place of where its audio is.
  final bool pending;

  /// How often the person played it, where the list it is in says: in a
  /// column of its own on a wide screen, and on its second line on a
  /// narrow one.
  final int? plays;

  /// Whether [plays] stand at the row's end, where its length would, as
  /// among someone's most played: the row then says nothing else of them.
  final bool playsForLength;

  /// Whether its album is named on its second line whatever the width,
  /// and has no column: for rows with [theirs] in a list too narrow for
  /// columns, as where two lists stand side by side.
  final bool albumUnder;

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

  /// What names the row among the others of its list, where several can
  /// be picked there to be carried together, as [TrackRow.pick].
  final Object? pick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = listed.track;
    final (isCurrent, playing) = ref.watch(
      playbackProvider.select(
        (state) => (state.current?.track.id == track.id, state.playing),
      ),
    );
    final saved = ref.watch(
      playableNowProvider.select((playable) => playable.onDevice(track.id)),
    );
    final downloading = ref.watch(
      downloadsProvider.select((downloads) => downloads.isQueued(track.id)),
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
      true when downloading => Availability.downloading,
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
    // Nothing is said of a song never played.
    final plays = this.plays == 0 ? null : this.plays;
    final played = plays == null || playsForLength
        ? null
        : [LinkPart(playsWords(plays))];
    final facts = ref.watch(listeningAvailableProvider);
    // Its second line: who made it, or on their own page only who else is
    // on it, then its album; where its plays are said, they stand for its
    // album, which there is not room for as well.
    final under = joinParts([
      featured ?? creditParts(track.artists, printed: track.artist),
      if (played != null)
        played
      else if (featured == null || albumUnder)
        if (listed.albumLink case (final title, final place)?)
          [LinkPart(title, place)],
    ]);

    return TrackRow(
      drag: Playable.song(listed),
      pick: pick,
      enabled: saved || (online && (track.isPlayable || streaming)),
      current: isCurrent,
      playing: isCurrent && playing,
      leading: TrackCover(listed.art),
      title: track.title,
      subtitle: under.isEmpty ? null : LinkedText(under),
      // On a wide screen, the album has a column of its own.
      wideSubtitle: featured == null
          ? LinkedText(creditParts(track.artists, printed: track.artist))
          : null,
      album: switch (listed.albumLink) {
        _ when albumUnder => null,
        (final title, final place)? => LinkedText([
          LinkPart(title, place),
        ], maxLines: 1),
        null => null,
      },
      status: status,
      availability: availability,
      mark: pending ? const PendingMark() : upgradeMark,
      progress: upgradeMark == null || pending
          ? null
          : rowUpgradeProgress(mine!.status),
      duration: switch (plays) {
        final plays? when playsForLength => counted(plays),
        _ => duration == null ? null : formatDuration(duration),
      },
      endIsCount: plays != null && playsForLength,
      orderedByPlays: true,
      favorite: FavoriteButton(track: listed),
      plays: this.plays == null || playsForLength
          ? null
          : (plays == null ? '' : counted(plays)),
      menuDetail: facts ? SongHeardLine(trackId: track.id) : null,
      menu: TrackMenu(track: listed, more: more),
      contextMenu: (context) =>
          TrackMenu.entries(context, ref, listed, more: more),
      handle: handle,
      onTap: onPlay,
    );
  }
}
