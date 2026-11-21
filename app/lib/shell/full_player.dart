import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/devices/devices_sheet.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favourite_button.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/queue_pager.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/finger_drag.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';

/// Opens the full player over everything else.
///
/// In a wide window it is the playing track large, over its cover blurred,
/// with what is up next and the lyrics beside it. On a phone it is the
/// track in its cover's colour, every control at the foot within reach of
/// the thumb, and the lyrics or what is up next in the cover's place.
Future<void> showFullPlayer(BuildContext context) =>
    Navigator.of(context).push(FullPlayerRoute());

/// What the cover of what is playing flies by, between the mini player and
/// the full one.
const nowPlayingArt = 'now-playing-art';

/// The full player over everything else. On a phone it comes up from the
/// foot of the screen, where the mini player is, and goes back down there;
/// a finger can take it down, and it stays with the finger until let go.
/// In a wide window it fades in.
class FullPlayerRoute extends PageRoute<void> {
  /// [arrived] for one that is already up, brought there by a finger, and
  /// has no way left to come.
  FullPlayerRoute({this.arrived = false}) : super(fullscreenDialog: true);

  final bool arrived;

  /// Whether a finger has hold of it, or had and it is still settling:
  /// then it is just where the finger put it.
  bool _held = false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => Motion.sheet;

  @override
  Duration get reverseTransitionDuration => Motion.slide;

  @override
  AnimationController createAnimationController() =>
      super.createAnimationController()..value = arrived ? 1 : 0;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => const FullPlayer();

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (Motion.reduced(context)) return child;
    if (MediaQuery.sizeOf(context).width >= desktopBreakpoint) {
      return FadeTransition(
        opacity: animation.drive(CurveTween(curve: Curves.easeOut)),
        child: child,
      );
    }
    return SlideTransition(
      position: animation.drive(
        _held
            ? _fromTheFoot
            : _fromTheFoot.chain(CurveTween(curve: Motion.enter)),
      ),
      child: child,
    );
  }

  /// Takes hold of the open player, for a finger dragging it down. Whether
  /// it could.
  bool hold() {
    final navigator = this.navigator;
    if (navigator == null || !isCurrent || _held) return false;
    if (controller?.isAnimating ?? true) return false;
    _held = true;
    // The cover sets off for the mini player with it.
    navigator.didStartUserGesture();
    return true;
  }

  /// Moves the held player with the finger: [up] in logical pixels, less
  /// than nothing for down.
  void dragBy(double up) {
    final controller = this.controller;
    final height = navigator?.context.size?.height ?? 0;
    if (!_held || controller == null || height <= 0) return;
    controller.value = (controller.value + up / height).clamp(0.0, 1.0);
  }

  /// The finger has let go, moving up at [speed] logical pixels a second:
  /// the player goes on to where it was heading, back up or down and away.
  void letGo({required double speed}) {
    final navigator = this.navigator;
    final controller = this.controller;
    if (!_held || navigator == null || controller == null) return;
    final stays = _headedUp(speed, controller.value) || !isCurrent;
    if (stays) {
      controller.animateTo(
        1,
        duration: _settling(1 - controller.value),
        curve: Curves.easeOut,
      );
    } else {
      navigator.pop();
      // From where the finger left it, at the pace it was going.
      if (controller.isAnimating) {
        controller.animateBack(
          0,
          duration: _settling(controller.value),
          curve: Curves.easeOut,
        );
      }
    }
    void settled() {
      _held = false;
      navigator.didStopUserGesture();
    }

    if (controller.isAnimating) {
      late final AnimationStatusListener listener;
      listener = (_) {
        controller.removeStatusListener(listener);
        settled();
      };
      controller.addStatusListener(listener);
    } else {
      settled();
    }
  }
}

final _fromTheFoot = Tween(begin: const Offset(0, 1), end: Offset.zero);

/// Whether a player let go [share] of the way up, moving up at [speed]
/// logical pixels a second, is on its way up rather than down: a flick
/// decides, and otherwise which end it is nearer.
bool _headedUp(double speed, double share) =>
    speed.abs() > Motion.flick ? speed > 0 : share > 0.5;

/// How long the player takes over [share] of its way, once let go.
Duration _settling(double share) {
  final time = Motion.sheet * share;
  return time < Motion.hover ? Motion.hover : time;
}

/// The full player on its way up under a finger that is dragging the mini
/// player up: where the finger has it, over everything, until the finger
/// lets go. Then it goes on up and becomes the page a tap would have
/// opened, or goes back down and away.
///
/// Not a page until then: when one opens, the navigator takes every
/// finger off whatever it was on.
class PlayerOpening {
  PlayerOpening._(this._navigator)
    : _rise = AnimationController(vsync: _navigator) {
    _navigator.overlay!.insert(_entry);
  }

  /// Starts the player up from the foot of the screen; [dragBy] and
  /// [letGo] say where the finger takes it. `null` if something is already
  /// open over what [context] is on.
  static PlayerOpening? start(BuildContext context) {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return null;
    return PlayerOpening._(Navigator.of(context));
  }

  final NavigatorState _navigator;
  final AnimationController _rise;
  bool _letGo = false;

  // To look at, not yet to use: it is under a finger on its way somewhere.
  late final _entry = OverlayEntry(
    builder: (context) => IgnorePointer(
      child: ExcludeSemantics(
        child: ExcludeFocus(
          child: SlideTransition(
            position: _rise.drive(_fromTheFoot),
            child: const HeroMode(enabled: false, child: FullPlayer()),
          ),
        ),
      ),
    ),
  );

  /// Moves it with the finger: [up] in logical pixels, less than nothing
  /// for down.
  void dragBy(double up) {
    final height = _navigator.context.size?.height ?? 0;
    if (_letGo || height <= 0) return;
    _rise.value = (_rise.value + up / height).clamp(0.0, 1.0);
  }

  /// The finger has let go, moving up at [speed] logical pixels a second.
  void letGo({required double speed}) {
    if (_letGo) return;
    _letGo = true;
    final opens = _headedUp(speed, _rise.value);
    final settling = opens
        ? _rise.animateTo(
            1,
            duration: _settling(1 - _rise.value),
            curve: Curves.easeOut,
          )
        : _rise.animateBack(
            0,
            duration: _settling(_rise.value),
            curve: Curves.easeOut,
          );
    settling.whenCompleteOrCancel(() {
      if (!opens || !_navigator.mounted) return _remove();
      _navigator.push(FullPlayerRoute(arrived: true));
      // Gone once the page is drawn in its place.
      WidgetsBinding.instance.addPostFrameCallback((_) => _remove());
    });
  }

  void _remove() {
    _entry
      ..remove()
      ..dispose();
    _rise.dispose();
  }
}

class FullPlayer extends ConsumerWidget {
  const FullPlayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(
      playbackProvider.select((state) => state.current),
    );
    final wide = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    void close() => Navigator.of(context).pop();
    if (current == null) {
      return Scaffold(
        appBar: AppBar(leading: _CloseButton(onPressed: close)),
        body: const Center(child: Text('Nothing playing')),
      );
    }
    final colors = current.art == null
        ? null
        : ref.watch(artColorsProvider(current.art!)).value;
    return ArtColorsScope(
      colors: colors,
      // Esc, on a desktop, goes back to where the player was opened from.
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): close},
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: ModuloColors.of(context).canvas,
            body: Stack(
              children: [
                Positioned.fill(
                  child: _Backdrop(current: current, blurred: wide),
                ),
                SafeArea(
                  child: wide
                      ? _WidePlayer(current: current, onClose: close)
                      : _PhonePlayer(current: current, onClose: close),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CloseButton extends StatelessWidget {
  const _CloseButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Close the player',
    iconSize: 30,
    color: Theme.of(context).colorScheme.onSurface,
    icon: const Icon(Icons.expand_more),
    onPressed: onPressed,
  );
}

/// Behind the player: the cover, blurred and darkened, in a wide window;
/// its colour fading into the dark on a phone.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.current, required this.blurred});

  final QueueItem current;
  final bool blurred;

  @override
  Widget build(BuildContext context) {
    final palette = ModuloColors.of(context);
    final tint = ArtColorsScope.of(context)?.tint ?? palette.selected;
    final fade = TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: tint),
      duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
      builder: (context, tint, _) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: blurred
                ? [
                    (tint ?? palette.canvas).withValues(alpha: 0.45),
                    palette.canvas.withValues(alpha: 0.85),
                  ]
                : [tint ?? palette.canvas, palette.canvas],
          ),
        ),
      ),
    );
    if (!blurred) return fade;
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipRect(
          child: ImageFiltered(
            imageFilter: ui.ImageFilter.blur(
              sigmaX: 80,
              sigmaY: 80,
              tileMode: TileMode.mirror,
            ),
            child: FittedBox(
              fit: BoxFit.cover,
              child: ExcludeSemantics(
                child: ArtImage(
                  source: current.art,
                  size: 500,
                  radius: 0,
                  icon: Icons.music_note,
                ),
              ),
            ),
          ),
        ),
        const ColoredBox(color: Color(0x8C000000)),
        fade,
      ],
    );
  }
}

/// The track's title, who made it and its album, each name opening its
/// page; the player goes out of the way of the page a name opens.
class _Titles extends ConsumerWidget {
  const _Titles({required this.current, this.large = false});

  final QueueItem current;
  final bool large;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final error = ref.watch(playbackProvider.select((state) => state.error));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          current.track.title,
          style: large
              ? theme.textTheme.displaySmall
              : theme.textTheme.headlineSmall,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: Space.xs),
        LinkedText(
          playingParts(current),
          style: theme.textTheme.bodyLarge?.copyWith(
            color: ModuloColors.of(context).textSecondary,
          ),
          onOpen: () => Navigator.of(context).pop(),
        ),
        if (error != null) ...[
          const SizedBox(height: Space.sm),
          Text(
            'Could not play: $error',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ],
    );
  }
}

/// Adds what is playing to a playlist, which needs the server.
class _AddToPlaylist extends ConsumerWidget {
  const _AddToPlaylist({required this.current, this.size = 26});

  final QueueItem current;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton(
    tooltip: 'Add to playlist',
    iconSize: size,
    icon: const Icon(Icons.playlist_add),
    onPressed: ref.watch(onlineProvider)
        ? () => showAddToPlaylist(context, track: current.listed)
        : null,
  );
}

/// "Playing from" the album, over the top of the player.
class _PlayingFrom extends ConsumerWidget {
  const _PlayingFrom({required this.current});

  final QueueItem current;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final station = ref.watch(playbackProvider.select((state) => state.radio));
    final (from, name) = switch (station) {
      final station? => ('PLAYING FROM RADIO', stationName(station)),
      null => ('PLAYING FROM ALBUM', current.albumTitle),
    };
    if (name.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          from,
          style: theme.textTheme.labelSmall?.copyWith(
            color: ModuloColors.of(context).textSecondary,
            letterSpacing: 1,
          ),
        ),
        Text(
          name,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

/// What can be done with what is playing, beyond the buttons: radio of
/// songs like it, or stopping the radio playing.
class _PlayerMenu extends ConsumerWidget {
  const _PlayerMenu();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(
      playbackProvider.select((state) => state.current),
    );
    final radio = ref.watch(playbackProvider.select((state) => state.radio));
    if (current == null) return const SizedBox(width: 48);
    final recording = current.recording;
    return PopupMenuButton<VoidCallback>(
      tooltip: 'More',
      icon: const Icon(Icons.more_horiz),
      onSelected: (run) => run(),
      itemBuilder: (context) => [
        radioMenuItem(
          context,
          ref,
          recording != null
              ? RecordingSeed(recording)
              : TrackSeed(current.track.id),
          title: current.track.title,
          first: current,
        ),
        if (radio != null)
          PopupMenuItem(
            value: ref.read(playbackProvider.notifier).stopRadio,
            child: const Text('Stop radio'),
          ),
      ],
    );
  }
}

/// The player in a wide window: the cover large at the left, what is up
/// next and the lyrics at the right, the controls along the foot.
class _WidePlayer extends StatelessWidget {
  const _WidePlayer({required this.current, required this.onClose});

  final QueueItem current;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.sm, Space.sm, Space.sm, 0),
          child: Row(
            children: [
              _CloseButton(onPressed: onClose),
              Expanded(
                child: Center(child: _PlayingFrom(current: current)),
              ),
              const DevicesButton(size: 24),
              const _PlayerMenu(),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.xxl,
              Space.lg,
              Space.xxl,
              Space.lg,
            ),
            child: Row(
              children: [
                Expanded(
                  flex: 5,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final cover = math.max(
                        160.0,
                        math.min(
                          math.min(
                            constraints.maxWidth,
                            constraints.maxHeight - 140,
                          ),
                          560.0,
                        ),
                      );
                      return Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          DecoratedBox(
                            decoration: const BoxDecoration(
                              boxShadow: [
                                BoxShadow(
                                  color: Color(0x99000000),
                                  blurRadius: 48,
                                  offset: Offset(0, 12),
                                ),
                              ],
                            ),
                            child: ArtImage(
                              source: current.art,
                              size: cover,
                              icon: Icons.music_note,
                            ),
                          ),
                          const SizedBox(height: Space.xl),
                          SizedBox(
                            width: cover,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: _Titles(current: current, large: true),
                                ),
                                FavouriteButton(
                                  track: current.listed,
                                  iconSize: 30,
                                ),
                                _AddToPlaylist(current: current, size: 30),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(width: Space.xxl),
                Expanded(
                  flex: 4,
                  // Material rather than a plain colour: rows' ink shows
                  // on it.
                  child: Material(
                    color: const Color(0x40000000),
                    borderRadius: BorderRadius.circular(Radii.panel),
                    clipBehavior: Clip.antiAlias,
                    child: const DefaultTabController(
                      // What is up next first; the lyrics a tab away.
                      length: 2,
                      child: Column(
                        children: [
                          TabBar(
                            tabs: [
                              Tab(text: 'Up next'),
                              Tab(text: 'Lyrics'),
                            ],
                          ),
                          Expanded(
                            child: TabBarView(
                              children: [QueueView(), LyricsView(large: true)],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.lg),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SeekBar(),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ShuffleButton(size: 26),
                      SizedBox(width: Space.lg),
                      TransportControls(large: true),
                      SizedBox(width: Space.lg),
                      RepeatButton(size: 26),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        const PlayingElsewhere(),
      ],
    );
  }
}

/// What the cover's place on a phone's player shows.
enum _Showing { cover, lyrics, queue }

/// The player on a phone: the cover, or the lyrics or what is up next in
/// its place, and every control below it.
class _PhonePlayer extends ConsumerStatefulWidget {
  const _PhonePlayer({required this.current, required this.onClose});

  final QueueItem current;
  final VoidCallback onClose;

  @override
  ConsumerState<_PhonePlayer> createState() => _PhonePlayerState();
}

class _PhonePlayerState extends ConsumerState<_PhonePlayer> {
  _Showing _showing = _Showing.cover;

  void _show(_Showing showing) =>
      setState(() => _showing = _showing == showing ? _Showing.cover : showing);

  /// Which way a finger dragging the player set off: only down closes it.
  bool? _down;

  /// The route, while a finger has hold of it.
  FullPlayerRoute? _pulling;

  /// How far down the finger has gone.
  double _pulled = 0;

  void _dragStart(DragStartDetails details) {
    _down = null;
    _pulling = null;
    _pulled = 0;
  }

  void _dragUpdate(DragUpdateDetails details) {
    final by = details.primaryDelta ?? 0;
    if (by == 0) return;
    _pulled += by;
    if (_down == null) {
      _down = by > 0;
      final route = ModalRoute.of(context);
      // Moved with the finger, unless as little as can be is to move.
      if (by > 0 &&
          route is FullPlayerRoute &&
          !Motion.reduced(context) &&
          route.hold()) {
        _pulling = route;
      }
    }
    _pulling?.dragBy(-by);
  }

  void _dragEnd(DragEndDetails details) {
    final speed = details.primaryVelocity ?? 0;
    final pulling = _pulling;
    _pulling = null;
    if (pulling != null) {
      pulling.letGo(speed: -speed);
    } else if (_down == true &&
        Motion.reduced(context) &&
        (speed > Motion.flick || _pulled > 80)) {
      widget.onClose();
    }
  }

  void _dragCancel() {
    _pulling?.letGo(speed: 0);
    _pulling = null;
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final colors = ModuloColors.of(context);
    Widget pill(String label, IconData icon, _Showing showing) {
      final on = _showing == showing;
      return Padding(
        padding: const EdgeInsets.only(left: Space.sm),
        child: Semantics(
          selected: on,
          child: on
              ? FilledButton.icon(
                  onPressed: () => _show(showing),
                  style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.onSurface,
                    foregroundColor: colors.panel,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  icon: Icon(icon, size: 18),
                  label: Text(label),
                )
              : OutlinedButton.icon(
                  onPressed: () => _show(showing),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  icon: Icon(icon, size: 18),
                  label: Text(label),
                ),
        ),
      );
    }

    // Dragged down by a finger, anywhere that does not scroll, the player
    // goes back down to the mini player. The button at its top does the
    // same, and is what assistive technology is told about.
    return FingerDrag(
      axis: Axis.vertical,
      behavior: HitTestBehavior.translucent,
      onStart: _dragStart,
      onUpdate: _dragUpdate,
      onEnd: _dragEnd,
      onCancel: _dragCancel,
      child: _content(context, current, pill),
    );
  }

  Widget _content(
    BuildContext context,
    QueueItem current,
    Widget Function(String label, IconData icon, _Showing showing) pill,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.xs),
          child: Row(
            children: [
              _CloseButton(onPressed: widget.onClose),
              Expanded(
                child: Center(child: _PlayingFrom(current: current)),
              ),
              const DevicesButton(size: 24),
              const _PlayerMenu(),
            ],
          ),
        ),
        Expanded(
          // The lyrics, or what is up next, fade in over the cover.
          child: AnimatedSwitcher(
            duration: Motion.reduced(context) ? Duration.zero : Motion.page,
            layoutBuilder: (current, previous) =>
                Stack(fit: StackFit.expand, children: [...previous, ?current]),
            child: KeyedSubtree(
              key: ValueKey(_showing),
              child: switch (_showing) {
                _Showing.lyrics => const LyricsView(),
                _Showing.queue => const QueueView(),
                _Showing.cover => LayoutBuilder(
                  builder: (context, constraints) {
                    final cover = math.max(
                      120.0,
                      math.min(
                        constraints.maxWidth - 48,
                        constraints.maxHeight - 24,
                      ),
                    );
                    // The covers of the queue side by side: swiped
                    // sideways, the one before or after comes with the
                    // finger, and its track plays.
                    return QueuePager(
                      page: (context, item, current) {
                        final art = ArtImage(
                          source: item.art,
                          size: cover,
                          icon: Icons.music_note,
                        );
                        return Center(
                          child: current
                              ? Hero(
                                  tag: nowPlayingArt,
                                  transitionOnUserGestures: true,
                                  child: art,
                                )
                              : art,
                        );
                      },
                    );
                  },
                ),
              },
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.xl,
            Space.lg,
            Space.md,
            Space.sm,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _Titles(current: current)),
              FavouriteButton(track: current.listed, iconSize: 28),
            ],
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: Space.lg),
          child: SeekBar(),
        ),
        // At the foot, where the thumb is.
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: Space.md),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              ShuffleButton(size: 26),
              TransportControls(large: true),
              RepeatButton(size: 26),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.md,
            Space.sm,
            Space.lg,
            Space.lg,
          ),
          child: Row(
            children: [
              _AddToPlaylist(current: current),
              const Spacer(),
              pill('Lyrics', Icons.lyrics_outlined, _Showing.lyrics),
              pill('Up next', Icons.queue_music, _Showing.queue),
            ],
          ),
        ),
        const PlayingElsewhere(),
      ],
    );
  }
}

/// Says that a radio station keeps the queue going, with a way to stop it.
class _StationLine extends StatelessWidget {
  const _StationLine({required this.station, required this.onStop});

  final RadioStation station;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
      child: Row(
        children: [
          Icon(Icons.radio, size: 20, color: colors.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              station.autoplay
                  ? 'Autoplay · ${stationName(station)}'
                  : 'Radio · based on ${station.title}',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.textSecondary,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(onPressed: onStop, child: const Text('Stop')),
        ],
      ),
    );
  }
}

/// What is playing and what plays after it, which can be reordered by
/// dragging, taken out, jumped to, or cleared.
class QueueView extends ConsumerWidget {
  const QueueView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final playback = ref.watch(playbackProvider);
    final controller = ref.read(playbackProvider.notifier);
    final current = playback.current;
    final upNext = playback.upNext;
    final start = playback.index + 1;
    Widget heading(String text, {Widget? action}) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(text, style: theme.textTheme.titleMedium),
            ),
          ),
          ?action,
        ],
      ),
    );

    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (current != null) ...[
            heading('Now playing'),
            _QueueTile(item: current, playing: true),
          ],
          if (playback.radio case final station?)
            _StationLine(station: station, onStop: controller.stopRadio),
          heading(
            'Up next',
            action: upNext.isEmpty
                ? null
                : OutlinedButton(
                    onPressed: controller.clearUpNext,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    child: const Text('Clear'),
                  ),
          ),
          if (upNext.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Text(
                playback.radio != null
                    ? 'More songs from the radio are on their way.'
                    : 'Nothing. "Play next" and "Add to queue", in the menu '
                          'of a track or an album, put music here; "Start '
                          'radio" plays on and on.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
      itemCount: upNext.length,
      // `to` is the place among the rows once the dragged one is lifted
      // out, which is how the controller counts it too.
      onReorderItem: (from, to) =>
          controller.moveInQueue(start + from, start + to),
      itemBuilder: (context, index) {
        final item = upNext[index];
        return Dismissible(
          key: ObjectKey(item),
          direction: DismissDirection.endToStart,
          background: ColoredBox(
            color: theme.colorScheme.errorContainer,
            child: Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(right: 24),
                child: Icon(
                  Icons.remove_circle_outline,
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
          ),
          onDismissed: (_) => controller.removeFromQueue(start + index),
          child: _QueueTile(
            item: item,
            onTap: () => controller.jumpTo(start + index),
            trailing: [
              IconButton(
                tooltip: 'Remove from the queue',
                icon: const Icon(Icons.close),
                onPressed: () => controller.removeFromQueue(start + index),
              ),
              DragHandle(index: index),
            ],
          ),
        );
      },
    );
  }
}

class _QueueTile extends ConsumerWidget {
  const _QueueTile({
    required this.item,
    this.playing = false,
    this.onTap,
    this.trailing = const [],
  });

  final QueueItem item;

  /// Whether it is the track the player has.
  final bool playing;
  final VoidCallback? onTap;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final moving =
        playing && ref.watch(playbackProvider.select((state) => state.playing));
    return TrackRow(
      current: playing,
      playing: moving,
      leading: TrackCover(item.art),
      title: item.track.title,
      subtitle: Text(
        [
          item.track.artist,
          if (item.albumTitle.isNotEmpty) item.albumTitle,
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      menu: trailing.isEmpty
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: trailing),
      onTap: onTap,
    );
  }
}
