import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/devices/devices_sheet.dart';
import 'package:modulo/features/library/favourite_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/shell/queue_pager.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/finger_drag.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/play_button.dart';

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
/// colour that opens the full player when tapped, there only while
/// something is playing.
class NowPlayingBar extends ConsumerWidget {
  const NowPlayingBar({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      compact ? const _MiniPlayer() : const _PlayerBar();
}

class _PlayerBar extends StatelessWidget {
  const _PlayerBar();

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: ModuloColors.of(context).canvas,
    child: const SizedBox(
      height: 88,
      child: Padding(
        padding: EdgeInsets.fromLTRB(Space.sm, 0, Space.lg, Space.sm),
        child: Row(
          children: [
            Expanded(flex: 3, child: _TrackSummary()),
            SizedBox(width: Space.lg),
            Expanded(flex: 4, child: _Playing()),
            SizedBox(width: Space.lg),
            Expanded(flex: 3, child: _Extras()),
          ],
        ),
      ),
    ),
  );
}

/// Cover, title and who made it, and the heart.
class _TrackSummary extends ConsumerWidget {
  const _TrackSummary();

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
      size: 56,
      icon: Icons.music_note,
    );
    return Row(
      children: [
        if (current != null)
          Tooltip(
            message: 'Open the player',
            child: InkWell(
              borderRadius: BorderRadius.circular(Radii.cover),
              onTap: () => showFullPlayer(context),
              child: art,
            ),
          )
        else
          art,
        const SizedBox(width: Space.md),
        Expanded(
          child: current == null
              ? Text(
                  'Nothing playing',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.textSecondary,
                  ),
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
        // Always in the same place whatever is on screen, so favouriting
        // what is playing is one press away.
        if (current != null) FavouriteButton(track: current.listed),
      ],
    );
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

/// The panels, the volume, and the full-screen player: as many of them as
/// there is room for.
class _Extras extends StatelessWidget {
  const _Extras();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // Where the panel at the right cannot open, its buttons would do
      // nothing; the full-screen player has the queue and lyrics.
      final panels = MediaQuery.sizeOf(context).width >= DesktopPanels.from;
      final room = constraints.maxWidth;
      return Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (panels) ...const [
            PanelButton(panel: RightPanel.nowPlaying, icon: Icons.slideshow),
            PanelButton(panel: RightPanel.lyrics, icon: Icons.lyrics_outlined),
            PanelButton(panel: RightPanel.queue, icon: Icons.queue_music),
          ],
          const DevicesButton(),
          _VolumeControl(slider: room >= (panels ? 300 : 180)),
          const _FullScreen(),
        ],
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

/// A mute button and the volume, for the desktop: a phone has its own.
class _VolumeControl extends ConsumerWidget {
  const _VolumeControl({required this.slider});

  /// Whether there is room for the slider beside the button.
  final bool slider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final volume = ref.watch(volumeProvider);
    final change = ref.read(volumeProvider.notifier);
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
        if (slider)
          SizedBox(
            width: 96,
            child: Semantics(
              label: 'Volume',
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 10,
                  ),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 5,
                    elevation: 0,
                    pressedElevation: 0,
                  ),
                ),
                child: Slider(
                  value: volume,
                  onChanged: change.set,
                  semanticFormatterCallback: (value) =>
                      '${(value * 100).round()}%',
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The phone's mini player: a card in the cover's colour over the tabs.
///
/// Tapped, it opens the full player; dragged up by a finger, it brings the
/// full player up with the finger. Swiped sideways, it goes on to the next track
/// or back to the one before, whose name comes with the finger.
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
    final theme = Theme.of(context);
    final palette = ModuloColors.of(context);
    final current = ref.watch(
      playbackProvider.select((state) => state.current),
    );
    final playing = ref.watch(
      playbackProvider.select((state) => state.playing),
    );
    if (current == null) return const SizedBox.shrink();
    final colors = current.art == null
        ? null
        : ref.watch(artColorsProvider(current.art!)).value;
    final error = ref.watch(playbackProvider.select((state) => state.error));
    // A track of the queue: its cover, its name and who made it.
    Widget summary(QueueItem item, {required bool playing}) {
      final art = ArtImage(source: item.art, size: 40, icon: Icons.music_note);
      final failed = playing ? error : null;
      return Row(
        children: [
          // The cover of what is playing grows into the full player's.
          if (playing)
            Hero(tag: nowPlayingArt, transitionOnUserGestures: true, child: art)
          else
            art,
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.track.title,
                  style: theme.textTheme.titleSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  failed == null
                      ? item.track.artist
                      : 'Could not play: $failed',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: failed == null
                        ? palette.textSecondary
                        : theme.colorScheme.error,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      );
    }

    final card = ArtColorsScope(
      colors: colors,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.xs),
        child: TweenAnimationBuilder<Color?>(
          tween: ColorTween(end: colors?.tint ?? palette.selected),
          duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
          builder: (context, color, child) => Material(
            color: color,
            borderRadius: BorderRadius.circular(Radii.card),
            clipBehavior: Clip.antiAlias,
            child: child,
          ),
          child: InkWell(
            onTap: () => showFullPlayer(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 56,
                  child: Padding(
                    padding: const EdgeInsets.only(left: Space.sm),
                    child: Row(
                      children: [
                        Expanded(
                          // What is playing is said once, by the card
                          // itself; the pages either side of it are for
                          // the finger.
                          child: Semantics(
                            label: [
                              current.track.title,
                              error == null
                                  ? current.track.artist
                                  : 'Could not play: $error',
                            ].join('\n'),
                            child: QueuePager(
                              page: (context, item, playing) =>
                                  summary(item, playing: playing),
                            ),
                          ),
                        ),
                        FavouriteButton(track: current.listed),
                        IconButton(
                          tooltip: playing ? 'Pause' : 'Play',
                          iconSize: 30,
                          color: theme.colorScheme.onSurface,
                          icon: Icon(
                            playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                          onPressed: ref
                              .read(playbackProvider.notifier)
                              .togglePlaying,
                        ),
                      ],
                    ),
                  ),
                ),
                const _ProgressLine(),
              ],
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

/// A hairline of progress along the foot of the mini player.
class _ProgressLine extends ConsumerWidget {
  const _ProgressLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final duration = ref.watch(
      playbackProvider.select((state) => state.duration),
    );
    final position = ref.watch(playbackPositionProvider).value ?? Duration.zero;
    final progress = duration > Duration.zero
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm),
      child: LinearProgressIndicator(
        value: progress,
        minHeight: 2,
        color: Theme.of(context).colorScheme.onSurface,
        backgroundColor: const Color(0x33FFFFFF),
        borderRadius: BorderRadius.circular(1),
      ),
    );
  }
}
