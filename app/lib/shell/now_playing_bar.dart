import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/device_moves.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/drop_bar.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/shell/cover_flight.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/visualizer.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/shell/player_morph.dart';
import 'package:modulo/shell/player_showing.dart';
import 'package:modulo/shell/player_stage.dart';
import 'package:modulo/shell/queue_pager.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/shades.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/finger_drag.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/song_line.dart';

/// Who made what is playing and the album it is on, each opening its page.
List<LinkPart> playingParts(QueueItem item) => joinParts([
  creditParts(item.track.artists, printed: item.track.artist),
  if (item.albumTitle.isNotEmpty)
    [
      LinkPart(
        item.albumTitle,
        item.albumId != null || item.albumMusicbrainzId != null
            ? AlbumPlace(
                catalogId: item.albumId,
                musicbrainzId: item.albumMusicbrainzId,
              )
            : null,
      ),
    ],
]);

/// What is playing, with controls.
///
/// The default is the desktop bar along the foot of the window: the track
/// at the left, playing in the middle, and the panels and volume at the
/// right. [compact] is the phone's mini player, a card in the cover's
/// color that opens the full player when tapped, there only while
/// something is playing.
class NowPlayingBar extends ConsumerWidget {
  const NowPlayingBar({super.key, this.compact = false});

  final bool compact;

  /// How large the cover in it is, in a window. It is on screen wherever
  /// the full player opens there, so the player's own pictures of the
  /// cover have this one to draw until theirs are ready.
  static const coverSize = _TrackSummary.cover;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      compact ? const _MiniPlayer() : const _PlayerBar();
}

class _PlayerBar extends ConsumerWidget {
  const _PlayerBar();

  static const _height = 88.0;
  static const _foot = Space.sm;

  /// The cover is as far from the bar's left edge as from its foot.
  static const _left = (_height - _foot - _TrackSummary.cover) / 2 + _foot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // While another device is controlled, or music is on the move, a thin
    // line over the bar in the accent, or in the color of something wrong
    // once the device can't be reached. Music another device started here
    // plays here: no line.
    final playback = ref.watch(playbackProvider);
    final devices = ref.watch(devicesProvider);
    final where = playback.remote != null || devices.moving != null
        ? whereLine(playback, devices, inPlayer: true, onPhone: false)
        : null;
    final canvas = ModuloColors.of(context).canvas;
    // While something is dragged, and as it lands, the devices it can go
    // to, Radio and Playlist are where the controls are, and what dropping
    // it would do is said where what plays is named. What plays stays
    // under that, as it may be what is dragged.
    final dropping =
        ref.watch(draggingProvider.select((playable) => playable != null)) ||
        ref.watch(landedProvider) != null;
    final reduced = Motion.reduced(context);
    // Over the bar, taking no room from it.
    return AnimatedContainer(
      duration: reduced ? Duration.zero : Motion.hover,
      color: canvas,
      foregroundDecoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: where == null
                ? canvas.withValues(alpha: 0)
                : whereColor(context, where),
            width: 2,
          ),
        ),
      ),
      child: SizedBox(
        height: _height,
        child: Stack(
          children: [
            // What moves with the music, behind the rest.
            const Positioned.fill(
              child: Visualizer(place: VisualizerPlace.bar),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(_left, 0, Space.lg, _foot),
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: IgnorePointer(
                            ignoring: dropping,
                            child: AnimatedOpacity(
                              opacity: dropping ? 0 : 1,
                              duration: reduced ? Duration.zero : Motion.hover,
                              child: const _TrackSummary(),
                            ),
                          ),
                        ),
                        if (dropping)
                          const Positioned.fill(child: DropWording()),
                      ],
                    ),
                  ),
                  const SizedBox(width: Space.lg),
                  Expanded(
                    flex: 4,
                    child: dropping
                        ? const Center(child: DropStations())
                        : const _Playing(),
                  ),
                  const SizedBox(width: Space.lg),
                  Expanded(
                    flex: 3,
                    child: IgnorePointer(
                      ignoring: dropping,
                      child: AnimatedOpacity(
                        opacity: dropping ? 0.3 : 1,
                        duration: reduced ? Duration.zero : Motion.hover,
                        child: const _Extras(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Cover, title and who made it, and the heart.
class _TrackSummary extends ConsumerWidget {
  const _TrackSummary();

  static const cover = 56.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final current = ref.watch(
      playbackProvider.select((state) => state.current),
    );
    final (notice, failure) = ref.watch(
      playbackProvider.select((state) => (state.notice, state.error != null)),
    );
    final art = ArtImage(
      source: current?.art,
      size: cover,
      icon: Icons.music_note,
    );
    final row = Row(
      children: [
        if (current != null)
          Tooltip(
            message: 'Open the player',
            child: InkWell(
              borderRadius: BorderRadius.circular(Radii.cover),
              onTap: () => showFullPlayer(context),
              // The full player's cover comes out of this one.
              child: PlayingCoverOrigin(
                inBar: true,
                // Picked up, what plays, to move it to another device.
                child: PlayableDrag(
                  playable: Playable.current(current),
                  child: art,
                ),
              ),
            ),
          )
        else
          art,
        const SizedBox(width: Space.md),
        // Only as wide as the title and who made it, so the heart sits
        // after them; a long title is cut off before the heart.
        Flexible(
          child: current == null
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Nothing playing',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                    // What another device plays, to carry on with; or what
                    // a drop has just done.
                    const PlaysWhere(
                      where: false,
                      otherwise: PlayingElsewhere(),
                    ),
                  ],
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      current.track.title,
                      style: theme.textTheme.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (notice != null)
                      // Why it could not play, or that it waits for the
                      // server.
                      Text(
                        notice,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: failure
                              ? theme.colorScheme.error
                              : colors.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )
                    else
                      // Where it plays is the name at the bar's end, and
                      // the line over the bar; here only what was dropped.
                      PlaysWhere(
                        where: false,
                        otherwise: LinkedText(
                          playingParts(current),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
        ),
        // Next to what it favorites, and on every page, so favoriting what
        // is playing is one press away.
        if (current != null) ...[
          const SizedBox(width: Space.xs),
          FavoriteButton(track: current.listed),
          PlayingMoreButton(current: current, compact: true),
        ],
      ],
    );
    // What is playing's menu, from a right click on its cover or names, or
    // the "…" after its heart.
    return current == null
        ? row
        : PlayingMenuArea(current: current, child: row);
  }
}

/// Shuffle, the transport and repeat, over the seek bar; or, while the
/// device the player controls can't be reached, over the two ways out:
/// playing on here from where it got to, and back to this device.
class _Playing extends ConsumerWidget {
  const _Playing();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remote = ref.watch(playbackProvider.select((state) => state.remote));
    final cantReach = ref.watch(
      devicesProvider.select((devices) => devices.cantReach),
    );
    final lost = remote != null && !remote.online && cantReach;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ShuffleButton(size: 20),
                SizedBox(width: Space.sm),
                TransportControls(),
                SizedBox(width: Space.sm),
                RepeatButton(size: 20),
              ],
            ),
            if (lost) _WaysOut(remote: remote) else const SeekBar(),
          ],
        ),
      ),
    );
  }
}

/// Where the device the player controls can't be reached: play on here
/// from where it got to, or go back to this device.
class _WaysOut extends ConsumerWidget {
  const _WaysOut({required this.remote});

  final RemoteDevice remote;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final moves = ref.read(deviceMovesProvider);
    final at = remote.positionAt(ref.watch(clockProvider)()).inSeconds;
    final where = '${at ~/ 60}:${(at % 60).toString().padLeft(2, '0')}';
    // As high as the seek bar they stand in for, nearly.
    const dense = VisualDensity(vertical: -4);
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      // Each as wide as there is room for, with large text.
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (remote.hasQueue) ...[
            Flexible(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  visualDensity: dense,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => moves.moveHere(remote, play: true),
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(
                  'Play it here from $where',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            const SizedBox(width: Space.sm),
          ],
          Flexible(
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                visualDensity: dense,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: moves.controlThisDevice,
              child: const Text(
                'Stop controlling',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// How wide a compact icon button in the bar is.
const _button = 40.0;

/// How wide the devices button is at most as the name of a device.
/// How wide the devices button is at most as the name of a device: a
/// longer name is cut.
const _named = 184.0 + pillStopWidth;

/// How wide the devices button is as [name]: its mark, the name, and
/// their room.
double _pillWidth(BuildContext context, String name) {
  final text = TextPainter(
    text: TextSpan(text: name, style: Theme.of(context).textTheme.labelLarge),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
    textDirection: TextDirection.ltr,
  )..layout();
  final width = text.width;
  text.dispose();
  // The mark, the gap after it, the padding, the end that stops it, and
  // the margin.
  return width + 18 + 8 + Space.md + Space.xs + pillStopWidth + 4;
}

/// The least the volume's slider is worth having at.
const _slider = 64.0;

/// The panels, the volume, and the full-screen player: as many of them as
/// there is room for.
class _Extras extends StatelessWidget {
  const _Extras();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // Where the panel at the right cannot open, its buttons would do
      // nothing; the full-screen player has the queue and lyrics, and
      // there the buttons are for those.
      final panels = MediaQuery.sizeOf(context).width >= DesktopPanels.from;
      return Consumer(
        builder: (context, ref, _) {
          // The listen party's button while this device is in one, and
          // otherwise only beside room for the volume's slider: the
          // account menu leads there too.
          final always = ref.watch(
            partyProvider.select((party) => party.party != null),
          );
          // While the music is elsewhere, the devices button is the name
          // of the device it plays on: as wide as that name.
          final name =
              ref.watch(
                devicesProvider.select((state) => state.moving?.name),
              ) ??
              ref.watch(playbackProvider.select((state) => state.remote?.name));
          final named = name == null
              ? _button
              : math.min(_named, _pillWidth(context, name));
          final room =
              constraints.maxWidth - ((panels ? 2 : 0) + 2) * _button - named;
          final withParty = always || room - _button >= _slider;
          // The volume's slider has what the buttons leave, up to its own
          // width, and goes where that is too little to move it by.
          final left = room - (withParty ? _button : 0);
          final slider = left < _slider ? null : math.min(left, 96.0);
          return Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (panels) ...const [
                PanelButton(
                  panel: RightPanel.lyrics,
                  icon: Icons.lyrics_outlined,
                ),
                PanelButton(panel: RightPanel.queue, icon: Icons.queue_music),
              ],
              if (withParty) const PartyButton(),
              // As the name of a device, as wide as the rest leave it.
              const Flexible(child: DevicesButton()),
              VolumeControl(slider: slider),
              const _FullScreen(),
            ],
          );
        },
      );
    },
  );
}

class _FullScreen extends ConsumerWidget {
  const _FullScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasTrack = ref.watch(
      playbackProvider.select((state) => state.current != null),
    );
    return IconButton(
      tooltip: 'Full-screen player',
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: ModuloColors.of(context).textSecondary,
      icon: const Icon(Icons.open_in_full),
      onPressed: hasTrack ? () => showFullPlayer(context) : null,
    );
  }
}

/// Closes the full player in a wide window, from the end of its line of
/// controls: where the bar under it has the button that opens it.
class CollapseButton extends StatelessWidget {
  const CollapseButton({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Collapse the player',
    iconSize: 20,
    visualDensity: VisualDensity.compact,
    color: ModuloColors.of(context).textSecondary,
    icon: const Icon(Icons.close_fullscreen),
    onPressed: PlayerStage.maybeOf(context)?.onClose,
  );
}

/// Shows the lyrics beside the cover in a wide window's full player, and
/// hides them again; lit while they show.
class StageLyricsButton extends ConsumerWidget {
  const StageLyricsButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ModuloColors.of(context);
    // Without any, it says why instead.
    final note = PlayerStage.maybeOf(context)?.lyricsNote;
    final has = note == null;
    final shown = ref.watch(stageLyricsProvider);
    return IconButton(
      tooltip: note ?? 'Lyrics',
      isSelected: has && shown,
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: colors.textSecondary,
      selectedIcon: Icon(Icons.lyrics_outlined, color: colors.accent),
      icon: const Icon(Icons.lyrics_outlined),
      onPressed: has
          ? () => ref.read(stageLyricsProvider.notifier).show(!shown)
          : null,
    );
  }
}

/// Shows what is up next beside the lyrics in a wide window's full player,
/// and hides it again; lit while it shows.
class StageQueueButton extends ConsumerWidget {
  const StageQueueButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ModuloColors.of(context);
    final shown = ref.watch(
      playerShowingProvider.select((showing) => showing == PlayerShowing.queue),
    );
    return IconButton(
      tooltip: 'Up next',
      isSelected: shown,
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: colors.textSecondary,
      selectedIcon: Icon(Icons.queue_music, color: colors.accent),
      icon: const Icon(Icons.queue_music),
      onPressed: () =>
          ref.read(playerShowingProvider.notifier).toggle(PlayerShowing.queue),
    );
  }
}

/// A mute button and the volume, for the desktop: a phone has its own.
class VolumeControl extends ConsumerWidget {
  const VolumeControl({super.key, required this.slider});

  /// How wide the slider beside the button is, if there is room for it.
  final double? slider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final volume = ref.watch(volumeProvider);
    final change = ref.read(volumeProvider.notifier);
    final level = Semantics(
      label: 'Volume',
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
          thumbShape: const RoundSliderThumbShape(
            enabledThumbRadius: 5,
            elevation: 0,
            pressedElevation: 0,
          ),
        ),
        child: Slider(
          value: volume,
          onChanged: change.set,
          semanticFormatterCallback: (value) => '${(value * 100).round()}%',
        ),
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: volume == 0 ? 'Unmute' : 'Mute',
          iconSize: 20,
          visualDensity: VisualDensity.compact,
          color: ModuloColors.of(context).textSecondary,
          icon: Icon(switch (volume) {
            0 => Icons.volume_off,
            < 0.5 => Icons.volume_down,
            _ => Icons.volume_up,
          }),
          onPressed: change.toggleMute,
        ),
        if (slider case final width?)
          SizedBox(
            width: width,
            // In the full player, which is a page over the app, the slider
            // has an overlay of its own, as the seek bar's does: see
            // [SliderOverlay].
            child: PlayerStage.maybeOf(context) == null
                ? level
                : SliderOverlay(child: level),
          ),
      ],
    );
  }
}

/// A track as the mini player shows it: its cover, its name and who made
/// it.
///
/// [art] and [names] can each put something around their piece, or in its
/// place, as the full player does when it draws this on its way out of the
/// mini player.
class MiniPlayerSummary extends StatelessWidget {
  const MiniPlayerSummary({
    super.key,
    required this.item,
    this.notice,
    this.failure = false,
    this.art,
    this.names,
    this.where = false,
  });

  /// Whether it is what plays, and so says where it plays while that is
  /// not simply here, in place of who made it.
  final bool where;

  /// How large the cover is.
  static const artSize = 40.0;

  /// How high it is to be: as high as a thumb needs, and higher where text
  /// is large enough to need more for its two lines.
  static double heightOf(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle? style) =>
        scaler.scale(style?.fontSize ?? 14) * (style?.height ?? 1.2);
    return math.max(
      56,
      (line(text.titleSmall) + line(text.bodySmall) + Space.sm).ceilToDouble(),
    );
  }

  final QueueItem item;

  /// Why it could not be played, or that it waits for the server, said in
  /// place of who made it: see [PlaybackState.notice].
  final String? notice;

  /// Whether [notice] is a failure, shown as one.
  final bool failure;

  final Widget Function(Widget art)? art;

  /// Around the title and, under it, who made it.
  final Widget Function(Widget names)? names;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = ModuloColors.of(context);
    final art = ArtImage(
      source: item.art,
      size: artSize,
      icon: Icons.music_note,
    );
    final title = Text(
      item.track.title,
      style: theme.textTheme.titleSmall,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final artist = Text(
      notice ?? item.track.artist,
      style: theme.textTheme.bodySmall?.copyWith(
        color: notice != null && failure
            ? theme.colorScheme.error
            : palette.textSecondary,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final names = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        title,
        if (where && notice == null) PlaysWhere(otherwise: artist) else artist,
      ],
    );
    return Row(
      children: [
        this.art?.call(art) ?? art,
        const SizedBox(width: Space.md),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: this.names?.call(names) ?? names,
          ),
        ),
      ],
    );
  }
}

/// What is on the mini player's card: [summary], the heart and play, with
/// how far along the track is along the foot. While the app controls
/// another device, the devices' button too, which on the narrowest phones
/// takes the heart's place; otherwise they are in the full player.
class MiniPlayerFace extends ConsumerWidget {
  const MiniPlayerFace({
    super.key,
    required this.current,
    required this.summary,
    this.rest,
    this.backdrop,
  });

  final QueueItem current;

  /// The track's cover and names: the queue's pages, in the mini player.
  final Widget summary;

  /// Something to put around each of the rest: the heart, play, and how
  /// far along the track is.
  final Widget Function(Widget rest)? rest;

  /// Something to put around the bars that move with the music behind the
  /// rest.
  final Widget Function(Widget backdrop)? backdrop;

  /// A screen narrower than this has no room for the heart beside the
  /// devices: it is in the full player.
  static const roomForBoth = 360.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playing = ref.watch(
      playbackProvider.select((state) => state.playing),
    );
    // Its devices button says where the music is, while that is not here.
    final devices =
        ref.watch(playbackProvider.select((state) => state.remote != null)) ||
        ref.watch(devicesProvider.select((devices) => devices.moving != null));
    final heart = !devices || MediaQuery.sizeOf(context).width >= roomForBoth;
    Widget rest(Widget child) => this.rest?.call(child) ?? child;
    final row = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: MiniPlayerSummary.heightOf(context),
          child: Padding(
            padding: const EdgeInsets.only(left: Space.sm),
            child: Row(
              children: [
                Expanded(child: summary),
                if (devices)
                  rest(const DevicesButton(size: 24, forThumb: true)),
                if (heart)
                  rest(FavoriteButton(track: current.listed, forThumb: true)),
                rest(
                  IconButton(
                    tooltip: playing ? 'Pause' : 'Play',
                    iconSize: 30,
                    color: Theme.of(context).colorScheme.onSurface,
                    icon: Icon(
                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    ),
                    onPressed: ref
                        .read(playbackProvider.notifier)
                        .togglePlaying,
                  ),
                ),
              ],
            ),
          ),
        ),
        // Room for the progress along the foot.
        const SizedBox(height: _ProgressLine.thickness),
      ],
    );
    return Stack(
      children: [
        Positioned.fill(
          child:
              backdrop?.call(const Visualizer(place: VisualizerPlace.card)) ??
              const Visualizer(place: VisualizerPlace.card),
        ),
        row,
        // Along the card's foot and a little way up round its corners,
        // over whatever is there; to look at, not to press.
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: _ProgressLine.height,
          child: IgnorePointer(child: rest(const _ProgressLine())),
        ),
      ],
    );
  }
}

/// The phone's mini player: a card in the cover's color over the tabs.
///
/// Tapped, it grows into the full player; dragged up by a finger, it grows
/// with the finger. Swiped sideways, it goes on to the next track or back
/// to the one before, whose name comes with the finger.
class _MiniPlayer extends ConsumerStatefulWidget {
  const _MiniPlayer();

  @override
  ConsumerState<_MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends ConsumerState<_MiniPlayer> {
  /// Which way a finger dragging the card set off: only up opens the
  /// player.
  bool? _up;

  /// The full player, while the finger has hold of it.
  PlayerOpening? _opening;

  void _dragStart(DragStartDetails details) {
    _up = null;
    _opening = null;
  }

  void _dragUpdate(DragUpdateDetails details) {
    final by = details.primaryDelta ?? 0;
    if (by == 0) return;
    if (_up == null) {
      _up = by < 0;
      if (by > 0) return;
      // With as little as can be to move, it is simply there.
      if (Motion.reduced(context)) {
        showFullPlayer(context);
        return;
      }
      _opening = PlayerOpening.start(context);
    }
    _opening?.dragBy(-by);
  }

  void _dragEnd(DragEndDetails details) {
    _opening?.letGo(speed: -(details.primaryVelocity ?? 0));
    _opening = null;
  }

  void _dragCancel() {
    _opening?.letGo(speed: 0);
    _opening = null;
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuloColors.of(context);
    final current = ref.watch(
      playbackProvider.select((state) => state.current),
    );
    if (current == null) return const SizedBox.shrink();
    final colors = current.art == null
        ? null
        : ref.watch(artColorsProvider(current.art!)).value;
    final (notice, failure) = ref.watch(
      playbackProvider.select((state) => (state.notice, state.error != null)),
    );
    final card = ArtColorsScope(
      colors: colors,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.xs),
        child: TweenAnimationBuilder<Color?>(
          tween: ColorTween(end: colors?.tint ?? palette.selected),
          duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
          // What the full player grows out of, and goes back into.
          builder: (context, color, child) => Material(
            key: miniPlayerCard,
            color: color,
            borderRadius: BorderRadius.circular(Radii.card),
            clipBehavior: Clip.antiAlias,
            child: child,
          ),
          child: InkWell(
            onTap: () => showFullPlayer(context),
            // Held, what is playing's menu, from the foot of the screen.
            onLongPress: () => showMenuAt(
              context,
              centerOf(context),
              (context) => TrackMenu.forPlaying(context, ref, current),
              subject: TrackMenu.playingSubject(current),
            ),
            child: MiniPlayerFace(
              current: current,
              // What is playing is said once, by the card itself; the
              // pages either side of it are for the finger.
              summary: Semantics(
                label: [
                  current.track.title,
                  notice ?? current.track.artist,
                ].join('\n'),
                child: QueuePager(
                  page: (context, item, playing) => MiniPlayerSummary(
                    item: item,
                    notice: playing ? notice : null,
                    failure: failure,
                    where: playing,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return FingerDrag(
      axis: Axis.vertical,
      onStart: _dragStart,
      onUpdate: _dragUpdate,
      onEnd: _dragEnd,
      onCancel: _dragCancel,
      child: card,
    );
  }
}

/// A hairline of progress along the foot of the mini player, which turns
/// up into the card's two lower corners: it starts half way round one and
/// ends half way round the other. In the shades of the cover's color, deep
/// where the song began and pale at its head, which glows while it plays.
class _ProgressLine extends ConsumerWidget {
  const _ProgressLine();

  static const thickness = 2.0;

  /// How much of the card's foot it takes up: as high as the corners are
  /// round.
  static const height = Radii.card + thickness / 2;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final duration = ref.watch(
      playbackProvider.select((state) => state.duration),
    );
    final position = ref.watch(playbackPositionProvider).value ?? Duration.zero;
    final progress = duration > Duration.zero
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final playing = ref.watch(
      playbackProvider.select((state) => state.playing),
    );
    final shades = Shades.of(accentOf(context));
    return Semantics(
      value: '${(progress * 100).round()}%',
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: playing ? 1 : 0),
        duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
        builder: (context, glow, _) => CustomPaint(
          painter: _ProgressPainter(
            progress: progress,
            shades: shades,
            glow: glow,
          ),
        ),
      ),
    );
  }
}

class _ProgressPainter extends CustomPainter {
  const _ProgressPainter({
    required this.progress,
    required this.shades,
    required this.glow,
  });

  final double progress;
  final Shades shades;

  /// How much its head glows: from 0, paused, to 1.
  final double glow;

  @override
  void paint(Canvas canvas, Size size) {
    // Just inside the card's edge, round the corners as the card is.
    const half = _ProgressLine.thickness / 2;
    const turn = Radii.card - half;
    final left = half;
    final right = size.width - half;
    final foot = size.height - half;
    if (right - left < 2 * turn) return;
    // Half of each corner's quarter turn: from half way round the left
    // one, along the foot, to half way round the right one.
    const bend = math.pi / 4;
    final line = Path()
      ..arcTo(
        Rect.fromCircle(center: Offset(left + turn, foot - turn), radius: turn),
        math.pi / 2 + bend,
        -bend,
        true,
      )
      ..arcTo(
        Rect.fromCircle(
          center: Offset(right - turn, foot - turn),
          radius: turn,
        ),
        math.pi / 2,
        -bend,
        false,
      );
    paintSongLine(
      canvas,
      line,
      progress,
      shades: shades,
      glow: glow,
      thickness: _ProgressLine.thickness,
    );
  }

  @override
  bool shouldRepaint(_ProgressPainter old) =>
      old.progress != progress || old.shades != shades || old.glow != glow;

  // What it says does not change with how it is drawn.
  @override
  bool shouldRebuildSemantics(_ProgressPainter old) => false;
}
