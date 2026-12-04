import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/shell/cover_flight.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/levels_backdrop.dart';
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
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/finger_drag.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/bits.dart';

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
///
/// [NowPlayingBar.onStage] is the desktop bar at the foot of the full
/// player in a wide window (see [PlayerStage]): every control where the
/// bar under it has it, so that nothing moves as the player opens over it.
/// Its cover and names have gone up into the player; in their place it
/// says where the music is from, and its buttons for the panels turn the
/// player's own lyrics and panel on and off.
class NowPlayingBar extends ConsumerWidget {
  const NowPlayingBar({super.key, this.compact = false})
    : onStage = false,
      arriving = null;

  const NowPlayingBar.onStage({super.key, this.arriving})
    : compact = false,
      onStage = true;

  /// How high the desktop bar is.
  static const height = 88.0;

  final bool compact;
  final bool onStage;

  /// On the stage: how far in what only it has is, where the player comes
  /// in over the bar under it. What both have is there from the first.
  final Animation<double>? arriving;

  @override
  Widget build(BuildContext context, WidgetRef ref) => compact
      ? const _MiniPlayer()
      : _PlayerBar(onStage: onStage, arriving: arriving);
}

class _PlayerBar extends StatelessWidget {
  const _PlayerBar({this.onStage = false, this.arriving});

  final bool onStage;
  final Animation<double>? arriving;

  static const _height = NowPlayingBar.height;
  static const _foot = Space.sm;

  /// The cover is as far from the bar's left edge as from its foot.
  static const _left = (_height - _foot - _TrackSummary.cover) / 2 + _foot;

  @override
  Widget build(BuildContext context) {
    final arriving = this.arriving;
    const from = _PlayingFrom();
    return ColoredBox(
      // On the stage, over the player's own backdrop.
      color: onStage ? Colors.transparent : ModuloColors.of(context).canvas,
      child: SizedBox(
        height: _height,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(_left, 0, Space.lg, _foot),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: !onStage
                    ? const _TrackSummary()
                    : arriving == null
                    ? from
                    : FadeTransition(opacity: arriving, child: from),
              ),
              const SizedBox(width: Space.lg),
              const Expanded(flex: 4, child: _Playing()),
              const SizedBox(width: Space.lg),
              Expanded(flex: 3, child: _Extras(onStage: onStage)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the music is from, in the bar's first third while its cover and
/// names are up in the full player: the album, or the radio.
class _PlayingFrom extends ConsumerWidget {
  const _PlayingFrom();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final station = ref.watch(playbackProvider.select((state) => state.radio));
    final album = ref.watch(
      playbackProvider.select((state) => state.current?.albumTitle ?? ''),
    );
    final (from, name) = switch (station) {
      final station? => ('PLAYING FROM RADIO', stationName(station)),
      null => ('PLAYING FROM ALBUM', album),
    };
    if (name.isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            from,
            style: theme.textTheme.labelSmall?.copyWith(
              color: ModuloColors.of(context).textSecondary,
              letterSpacing: 1,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            name,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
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
    final error = ref.watch(playbackProvider.select((state) => state.error));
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
              child: PlayingCoverOrigin(inBar: true, child: art),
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
                    // What another device plays, to carry on with.
                    const PlayingElsewhere(),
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
                    if (error != null)
                      Text(
                        'Could not play: $error',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )
                    else
                      LinkedText(
                        playingParts(current),
                        style: theme.textTheme.bodySmall,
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

/// Shuffle, the transport and repeat, over the seek bar.
class _Playing extends StatelessWidget {
  const _Playing();

  @override
  Widget build(BuildContext context) => Center(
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
          SeekBar(),
        ],
      ),
    ),
  );
}

/// How wide a compact icon button in the bar is.
const _button = 40.0;

/// The least the volume's slider is worth having at.
const _slider = 64.0;

/// The panels, the volume, and the full-screen player: as many of them as
/// there is room for.
class _Extras extends StatelessWidget {
  const _Extras({this.onStage = false});

  /// In the full player: see [NowPlayingBar.onStage].
  final bool onStage;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // Where the panel at the right cannot open, its buttons would do
      // nothing; the full-screen player has the queue and lyrics, and
      // there the buttons are for those.
      final panels =
          onStage || MediaQuery.sizeOf(context).width >= DesktopPanels.from;
      return Consumer(
        builder: (context, ref, _) {
          // The listen party's button while this device is in one, and
          // otherwise only beside room for the volume's slider: the
          // account menu leads there too.
          final always = ref.watch(
            partyProvider.select((party) => party.party != null),
          );
          final room = constraints.maxWidth - ((panels ? 3 : 0) + 3) * _button;
          final withParty = always || room - _button >= _slider;
          // The volume's slider has what the buttons leave, up to its own
          // width, and goes where that is too little to move it by.
          final left = room - (withParty ? _button : 0);
          final slider = left < _slider ? null : math.min(left, 96.0);
          return Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (onStage) ...const [
                // Each where the bar under this one has the button for
                // the panel it is nearest to.
                TheaterButton(),
                StageLyricsButton(),
                StageQueueButton(),
              ] else if (panels) ...const [
                PanelButton(
                  panel: RightPanel.nowPlaying,
                  icon: Icons.slideshow,
                ),
                PanelButton(
                  panel: RightPanel.lyrics,
                  icon: Icons.lyrics_outlined,
                ),
                PanelButton(panel: RightPanel.queue, icon: Icons.queue_music),
              ],
              if (withParty) const PartyButton(),
              const DevicesButton(),
              VolumeControl(slider: slider),
              if (onStage) const _Collapse() else const _FullScreen(),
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

/// Where the bar opens the full player from, in the full player: closes
/// it again.
class _Collapse extends StatelessWidget {
  const _Collapse();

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

/// Goes on from the full player in a wide window to its theater, and back
/// from there.
class TheaterButton extends StatelessWidget {
  const TheaterButton({super.key});

  @override
  Widget build(BuildContext context) {
    final stage = PlayerStage.maybeOf(context);
    final theater = stage?.theater ?? false;
    return IconButton(
      tooltip: theater ? 'Leave the theater' : 'Theater',
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: ModuloColors.of(context).textSecondary,
      icon: Icon(theater ? Icons.fullscreen_exit : Icons.fullscreen),
      onPressed: stage?.onTheater,
    );
  }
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
    final shown = ref.watch(
      stageColumnsProvider.select((columns) => columns.lyrics),
    );
    return IconButton(
      tooltip: note ?? 'Lyrics',
      isSelected: has && shown,
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: colors.textSecondary,
      selectedIcon: Icon(Icons.lyrics_outlined, color: colors.accent),
      icon: const Icon(Icons.lyrics_outlined),
      onPressed: has
          ? () => ref.read(stageColumnsProvider.notifier).showLyrics(!shown)
          : null,
    );
  }
}

/// Shows what is up next beside the cover in a wide window's full player,
/// and hides it again; lit while it shows.
class StageQueueButton extends ConsumerWidget {
  const StageQueueButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ModuloColors.of(context);
    final theater = PlayerStage.maybeOf(context)?.theater ?? false;
    final shown =
        stageSide(
          ref.watch(playerShowingProvider),
          ref.watch(stageColumnsProvider),
          theater: theater,
        ) ==
        StageSide.queue;
    return IconButton(
      tooltip: 'Up next',
      isSelected: shown,
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: colors.textSecondary,
      selectedIcon: Icon(Icons.queue_music, color: colors.accent),
      icon: const Icon(Icons.queue_music),
      onPressed: () => toggleStageQueue(ref, theater: theater),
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
    this.error,
    this.art,
    this.names,
  });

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

  /// Why it could not be played, said in place of who made it.
  final String? error;

  final Widget Function(Widget art)? art;

  /// Around the title and, under it, who made it.
  final Widget Function(Widget names)? names;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = ModuloColors.of(context);
    final error = this.error;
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
      error == null ? item.track.artist : 'Could not play: $error',
      style: theme.textTheme.bodySmall?.copyWith(
        color: error == null ? palette.textSecondary : theme.colorScheme.error,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final names = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [title, artist],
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
              backdrop?.call(const LevelsBackdrop()) ?? const LevelsBackdrop(),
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
    final error = ref.watch(playbackProvider.select((state) => state.error));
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
                  if (error != null)
                    'Could not play: $error'
                  else
                    current.track.artist,
                ].join('\n'),
                child: QueuePager(
                  page: (context, item, playing) => MiniPlayerSummary(
                    item: item,
                    error: playing ? error : null,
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
/// ends half way round the other.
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
    return Semantics(
      value: '${(progress * 100).round()}%',
      child: CustomPaint(
        painter: _ProgressPainter(
          progress: progress,
          color: Theme.of(context).colorScheme.onSurface,
          track: const Color(0x33FFFFFF),
        ),
      ),
    );
  }
}

class _ProgressPainter extends CustomPainter {
  const _ProgressPainter({
    required this.progress,
    required this.color,
    required this.track,
  });

  final double progress;
  final Color color;
  final Color track;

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
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _ProgressLine.thickness
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(line, stroke..color = track);
    if (progress <= 0) return;
    for (final measure in line.computeMetrics()) {
      canvas.drawPath(
        measure.extractPath(0, measure.length * progress),
        stroke..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_ProgressPainter old) =>
      old.progress != progress || old.color != color || old.track != track;

  // What it says does not change with how it is drawn.
  @override
  bool shouldRebuildSemantics(_ProgressPainter old) => false;
}
