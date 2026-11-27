import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/cover_flight.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/player_morph.dart';
import 'package:modulo/shell/player_showing.dart';
import 'package:modulo/shell/queue_pager.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/finger_drag.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/widgets/actions_menu.dart';

/// Opens the full player over everything else.
///
/// In a wide window it is the playing track large, over its cover blurred,
/// with what is up next and the lyrics beside it. On a phone it is the
/// mini player grown to fill the screen: the track in its cover's color,
/// every control at the foot within reach of the thumb, and the lyrics,
/// what is up next or the devices in the cover's place. A phone on its
/// side, or any window as short, has the phone's, with the controls at the
/// right of the cover.
///
/// It opens on the cover unless [showing] says otherwise, as what leads to
/// the devices does.
Future<void> showFullPlayer(
  BuildContext context, {
  PlayerShowing showing = PlayerShowing.cover,
}) {
  final container = ProviderScope.containerOf(context, listen: false);
  container.read(playerShowingProvider.notifier).show(showing);
  // In a wide window its cover comes out of the one pressed, or the bar's.
  container.read(playingCoversProvider).chooseFrom(context);
  return Navigator.of(context).push(FullPlayerRoute());
}

/// The full player over everything else. On a phone it grows out of the
/// mini player, and goes back into it; a finger can take it either way,
/// and it stays with the finger until let go. In a wide window it fades
/// in.
class FullPlayerRoute extends PageRoute<void> with PlayerCarrying {
  FullPlayerRoute()
    : _player = null,
      _from = 0,
      _speed = 0,
      super(fullscreenDialog: true);

  /// One that a finger has just let go of [from] of the way up, going at
  /// [speed] shares of the way a second: [player], as it was under the
  /// finger, goes on from there as a page.
  FullPlayerRoute.risen({
    required GlobalKey this._player,
    required this._from,
    required this._speed,
  }) : super(fullscreenDialog: true);

  final GlobalKey? _player;
  final double _from;

  /// How fast it was going when it became a page: where its spring starts.
  double _speed;

  static bool _narrow(BuildContext context) =>
      MediaQuery.sizeOf(context).width < desktopBreakpoint;

  /// Whether it grows out of the mini player and back into it, as on a
  /// phone, unless as little as can be is to move.
  bool get morphs {
    final context = navigator?.context;
    return context != null && _narrow(context) && !Motion.reduced(context);
  }

  /// Whether it is a phone's, with as little as can be to move: there it
  /// fades, briefly, in place.
  bool get _still {
    final context = navigator?.context;
    return context != null && _narrow(context) && Motion.reduced(context);
  }

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => _still ? Motion.hover : Motion.sheet;

  @override
  Duration get reverseTransitionDuration =>
      _still ? Motion.hover : Motion.slide;

  @override
  AnimationController createAnimationController() => AnimationController(
    duration: transitionDuration,
    reverseDuration: reverseTransitionDuration,
    debugLabel: debugLabel,
    vsync: navigator!,
    value: _from,
    // The brief fade is the little that moves, so it is not cut shorter.
    animationBehavior: _still
        ? AnimationBehavior.preserve
        : AnimationBehavior.normal,
  );

  /// On a phone a spring opens it and closes it, from wherever it is and
  /// at whatever pace it was going.
  @override
  Simulation? createSimulation({required bool forward}) {
    final controller = this.controller;
    final to = forward ? 1.0 : 0.0;
    if (controller == null || !morphs || controller.value == to) return null;
    final speed = controller.isAnimating ? controller.velocity : _speed;
    _speed = 0;
    // Whatever was moving it has been overtaken.
    letBe();
    return playerSpring(from: controller.value, to: to, velocity: speed);
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => FullPlayer(key: _player);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // In a wide window the player brings itself in: see [_WidePlayer].
    if (!_narrow(context)) return child;
    if (Motion.reduced(context)) {
      return FadeTransition(opacity: animation, child: child);
    }
    // The player draws itself as far out of the mini player as it is.
    return PlayerMorph(
      progress: animation,
      hold: this,
      usable: true,
      child: child,
    );
  }

  @override
  AnimationController? get carried => controller;

  @override
  NavigatorState? get stage => navigator;

  /// Not with something open over it, nor once it is leaving.
  @override
  bool get takeable => morphs && isCurrent;

  @override
  void arrived({required bool open}) {
    // All the way down, it is the mini player again.
    final navigator = this.navigator;
    if (open || navigator == null || !isActive) return;
    if (isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(this);
    }
  }
}

/// The full player growing out of the mini player under a finger that is
/// dragging the mini player up: as far out as the finger has it, over
/// everything, until the finger lets go. Let go on its way up, it goes on
/// as the page a tap would have opened; on its way down, it goes back into
/// the mini player and away, unless a finger takes it again first.
///
/// Not a page until the finger lets go: when one opens, the navigator
/// takes every finger off whatever it was on.
class PlayerOpening with PlayerCarrying {
  PlayerOpening._(this._navigator)
    : _rise = AnimationController(vsync: _navigator) {
    take();
    _navigator.overlay!.insert(_entry);
  }

  /// Starts the player out of the mini player; [dragBy] and [letGo] say
  /// where the finger takes it. `null` if something is already open over
  /// what [context] is on.
  static PlayerOpening? start(BuildContext context) {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return null;
    // Dragged up, it is the cover that comes with the finger.
    ProviderScope.containerOf(
      context,
      listen: false,
    ).read(playerShowingProvider.notifier).show(PlayerShowing.cover);
    return PlayerOpening._(Navigator.of(context));
  }

  final NavigatorState _navigator;
  final AnimationController _rise;

  /// The player itself, which is kept as it is when it becomes a page.
  final _player = GlobalKey(debugLabel: 'the player, on its way up');
  bool _over = false;

  // To look at, and for a finger to take hold of; not yet to use.
  late final _entry = OverlayEntry(
    builder: (context) => RepaintBoundary(
      child: ExcludeSemantics(
        child: ExcludeFocus(
          child: PlayerMorph(
            progress: _rise,
            hold: this,
            usable: false,
            child: FullPlayer(key: _player),
          ),
        ),
      ),
    ),
  );

  @override
  AnimationController? get carried => _over ? null : _rise;

  @override
  NavigatorState? get stage => _navigator.mounted ? _navigator : null;

  @override
  void settle({required bool open, double speed = 0}) {
    if (_over) return;
    if (open) {
      _becomePage(speed);
    } else {
      super.settle(open: false, speed: speed);
    }
  }

  @override
  void arrived({required bool open}) => open ? _becomePage(0) : _leave();

  /// Hands the player on, where it is and as fast as it is going, to the
  /// page it is from here on. No finger is on it now for that to take off.
  void _becomePage(double speed) {
    if (_over) return;
    if (!_navigator.mounted) return _leave();
    _over = true;
    letBe();
    _navigator.push(
      FullPlayerRoute.risen(
        player: _player,
        from: _rise.value,
        speed: speed / morphTravel(_navigator),
      ),
    );
    _entry.remove();
    _dispose();
  }

  void _leave() {
    if (_over) return;
    _over = true;
    letBe();
    _entry.remove();
    _dispose();
  }

  /// Once the frame is drawn: what it showed is still listening until then.
  void _dispose() => WidgetsBinding.instance.addPostFrameCallback((_) {
    _entry.dispose();
    _rise.dispose();
  });
}

class FullPlayer extends ConsumerStatefulWidget {
  const FullPlayer({super.key});

  @override
  ConsumerState<FullPlayer> createState() => _FullPlayerState();
}

class _FullPlayerState extends ConsumerState<FullPlayer> {
  final _focus = FocusNode(debugLabel: 'the full player');

  /// Told when it comes up and goes, for the window's buttons over it.
  late final FullPlayersUp _up;
  bool _isUp = false;

  @override
  void initState() {
    super.initState();
    _up = ref.read(fullPlayersUpProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _isUp = true;
      _up.up();
    });
  }

  /// Whether it has yet been somewhere it could be used.
  bool _usable = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final usable = PlayerMorph.maybeOf(context)?.usable ?? true;
    // Come up under a finger, it could not take the keyboard until it was
    // a page.
    if (usable && !_usable && ModalRoute.of(context) != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_focus.hasFocus) _focus.requestFocus();
      });
    }
    _usable = usable;
  }

  @override
  void dispose() {
    _focus.dispose();
    if (_isUp) {
      final up = _up;
      WidgetsBinding.instance.addPostFrameCallback((_) => up.down());
    }
    super.dispose();
  }

  /// Back into the mini player, where it came from. On a phone a finger
  /// can still catch it on the way.
  void _close() {
    final route = ModalRoute.of(context);
    if (route is FullPlayerRoute && route.takeable) {
      route.send(open: false);
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(
      playbackProvider.select((state) => state.current),
    );
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= desktopBreakpoint;
    final morph = wide ? null : PlayerMorph.maybeOf(context);
    // In a wide window, how far it has come in, where anything moves.
    final route = ModalRoute.of(context)?.animation;
    final coming = wide && !Motion.reduced(context) ? route : null;
    if (current == null) {
      final nothing = Scaffold(
        appBar: AppBar(leading: _CloseButton(onPressed: _close)),
        body: const _NothingPlaying(),
      );
      // With no mini player to grow out of, or go back into.
      final fading = morph?.progress ?? coming;
      return fading == null
          ? nothing
          : FadeTransition(opacity: fading, child: nothing);
    }
    final colors = current.art == null
        ? null
        : ref.watch(artColorsProvider(current.art!)).value;
    return ArtColorsScope(
      colors: colors,
      // Esc, on a desktop, goes back to where the player was opened from.
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          child: Scaffold(
            // On its way out of the mini player, what it is over shows
            // around it.
            backgroundColor: morph == null && coming == null
                ? ModuloColors.of(context).canvas
                : Colors.transparent,
            // On its side, it is a phone's, however wide.
            body: wide && !_sideways(size)
                ? Stack(
                    children: [
                      // Over what it opens over first, so that the two are
                      // never seen through each other for long.
                      Positioned.fill(
                        child: coming == null
                            ? _Backdrop(current: current, blurred: true)
                            : FadeTransition(
                                opacity: coming.drive(
                                  CurveTween(curve: _backdropShown),
                                ),
                                child: _Backdrop(
                                  current: current,
                                  blurred: true,
                                ),
                              ),
                      ),
                      SafeArea(
                        child: _WidePlayer(
                          current: current,
                          onClose: _close,
                          coming: coming,
                        ),
                      ),
                    ],
                  )
                : _PhonePlayer(
                    current: current,
                    onClose: _close,
                    // Told here, as the page under the keyboard is not.
                    typing: MediaQuery.viewInsetsOf(context).bottom > 0,
                  ),
          ),
        ),
      ),
    );
  }
}

/// The player with nothing in it: on which device, and the devices
/// themselves, to bring music from or to play on; or the listen party,
/// where that is what was asked for.
class _NothingPlaying extends ConsumerWidget {
  const _NothingPlaying();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final remote = ref.watch(
      playbackProvider.select((state) => state.remote?.name),
    );
    final party = ref.watch(playerShowingProvider) == PlayerShowing.party;
    final atFoot = MediaQuery.sizeOf(context).width < desktopBreakpoint;
    return SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  Space.lg,
                  Space.sm,
                  Space.lg,
                  Space.md,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      remote == null
                          ? 'Nothing playing'
                          : 'Nothing playing on $remote',
                      style: theme.textTheme.titleLarge,
                    ),
                    if (remote != null) ...[
                      const SizedBox(height: Space.xs),
                      Text(
                        'Music you play will play there.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: ModuloColors.of(context).textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              // On a phone, at the foot, where a thumb reaches them.
              Expanded(
                child: party
                    ? PartyList(atFoot: atFoot)
                    : DevicesList(atFoot: atFoot),
              ),
              // The way to the listen party and back, under them.
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: Space.sm),
                child: Row(children: [PartyButton(size: 24, forThumb: true)]),
              ),
              const SizedBox(height: Space.sm),
            ],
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
/// its color fading into the dark on a phone.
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
  const _Titles({
    required this.current,
    this.large = false,
    this.folded = false,
    this.around,
    this.lines = 2,
    this.failedLines = 2,
  });

  final QueueItem current;
  final bool large;

  /// On a line each, smaller, for the phone's player with something in its
  /// cover's place, folded under it: the title, and who made it or why it
  /// could not be played.
  final bool folded;

  /// How many lines the title may take, and why it could not be played.
  final int lines;
  final int failedLines;

  /// How high they are at most, with [lines] of title and [failedLines] of
  /// why it could not be played, with text at the size it is.
  static double heightOf(
    BuildContext context, {
    bool large = false,
    int lines = 2,
    int failedLines = 0,
  }) {
    final text = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle? style) =>
        scaler.scale(style?.fontSize ?? 14) * (style?.height ?? 1.2);
    return lines * line(large ? text.displaySmall : text.headlineSmall) +
        Space.xs +
        line(text.bodyLarge) +
        (failedLines > 0 ? Space.sm + failedLines * line(text.bodySmall) : 0) +
        // For rounding.
        1;
  }

  /// What to put around them: on a phone, what moves them into place as
  /// the player grows out of the mini player.
  final Widget Function(Widget names)? around;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final error = ref.watch(playbackProvider.select((state) => state.error));
    if (folded) {
      final names = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            current.track.title,
            style: theme.textTheme.titleMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (error == null)
            LinkedText(
              playingParts(current),
              style: theme.textTheme.bodySmall?.copyWith(
                color: ModuloColors.of(context).textSecondary,
              ),
              onOpen: () => Navigator.of(context).pop(),
            )
          else
            Text(
              'Could not play: $error',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      );
      return around?.call(names) ?? names;
    }
    final title = Text(
      current.track.title,
      style: large
          ? theme.textTheme.displaySmall
          : theme.textTheme.headlineSmall,
      maxLines: lines,
      overflow: TextOverflow.ellipsis,
    );
    final credits = LinkedText(
      playingParts(current),
      style: theme.textTheme.bodyLarge?.copyWith(
        color: ModuloColors.of(context).textSecondary,
      ),
      onOpen: () => Navigator.of(context).pop(),
    );
    final failed = error == null
        ? null
        : Text(
            'Could not play: $error',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
            maxLines: failedLines,
            overflow: TextOverflow.ellipsis,
          );
    final names = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        title,
        const SizedBox(height: Space.xs),
        credits,
        if (failed != null) ...[const SizedBox(height: Space.sm), failed],
      ],
    );
    return around?.call(names) ?? names;
  }
}

/// What is under the cover on a phone's player standing up: [full], the
/// track's names and every control; or [compact], the same folded, while
/// something else is in the cover's place.
///
/// One folds into the other in a single movement, as the cover's place
/// grows into the room it leaves, or gives it back. The height between
/// them eases from one to the other, clipped at its top as it goes. The
/// track's names are one thing all the way: they glide from where the one
/// has them to where the other does, their type easing from the one's size
/// to the other's ([glide] draws them, [t] of the way), the two layouts'
/// own names hidden meanwhile under [fullNames] and [compactNames]. Around
/// them, what leaves fades out over the first part of the way and what
/// comes fades in over the last. At rest only the one layout is there, to
/// press and to be told of. With as little as can be to move, it is at
/// once.
class _Folding extends StatefulWidget {
  const _Folding({
    required this.folded,
    required this.full,
    required this.compact,
    required this.fullNames,
    required this.compactNames,
    required this.glide,
  });

  final bool folded;
  final Widget full;
  final Widget compact;

  /// Where each layout has the track's names: see [_FoldNames].
  final _NamesSlot fullNames;
  final _NamesSlot compactNames;

  /// The names [t] of the way from the full layout's to the folded one's.
  final Widget Function(double t) glide;

  /// How long the whole of it takes.
  static const duration = Duration(milliseconds: 420);

  @override
  State<_Folding> createState() => _FoldingState();
}

class _FoldingState extends State<_Folding>
    with SingleTickerProviderStateMixin {
  late final _fold = AnimationController(
    vsync: this,
    duration: _Folding.duration,
    value: widget.folded ? 1 : 0,
  );

  /// The height, and the names' glide, eased in and out: it starts gently
  /// and settles gently.
  static const _eased = Curves.easeInOutCubic;

  /// The full layout's controls leave over the first part of the way, and
  /// come back over the last; the folded one's the other way about. They
  /// overlap a little, so the space is never empty.
  static const _fullShown = Interval(0, 0.5, curve: Curves.easeOut);
  static const _compactShown = Interval(0.5, 1, curve: Curves.easeIn);

  @override
  void didUpdateWidget(covariant _Folding old) {
    super.didUpdateWidget(old);
    if (old.folded == widget.folded) return;
    final to = widget.folded ? 1.0 : 0.0;
    if (Motion.reduced(context)) {
      _fold.value = to;
    } else {
      unawaited(_fold.animateTo(to));
    }
  }

  @override
  void dispose() {
    _fold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _fold,
    builder: (context, _) {
      final at = _fold.value;
      final resting = at == 0 || at == 1;
      final t = _eased.transform(at);
      // Only what is there to stay may be pressed, and is told of. Both are
      // laid out all the way, the one not yet seen too, so that the height
      // between them, and where each has the names, is known from the
      // start; at rest, only the one.
      Widget layer(Widget child, double shown, bool stays) {
        if (shown <= 0 && resting) return const SizedBox.shrink();
        final faded = Opacity(opacity: shown, child: child);
        return stays
            ? faded
            : IgnorePointer(child: ExcludeSemantics(child: faded));
      }

      return _FoldScope(
        gliding: !resting,
        child: _Fold(
          folded: t,
          fullNames: widget.fullNames,
          compactNames: widget.compactNames,
          children: [
            layer(widget.full, 1 - _fullShown.transform(at), !widget.folded),
            layer(widget.compact, _compactShown.transform(at), widget.folded),
            if (resting)
              const SizedBox.shrink()
            else
              IgnorePointer(child: ExcludeSemantics(child: widget.glide(t))),
          ],
        ),
      );
    },
  );
}

/// Whether the names glide between the layouts just now, which hides each
/// layout's own: see [_FoldNames].
class _FoldScope extends InheritedWidget {
  const _FoldScope({required this.gliding, required super.child});

  final bool gliding;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_FoldScope>()?.gliding ??
      false;

  @override
  bool updateShouldNotify(_FoldScope old) => gliding != old.gliding;
}

/// Where a layout of the phone's player has the track's names, which its
/// [slot] tells [_Folding]: hidden while they glide between the layouts,
/// drawn by it instead.
class _FoldNames extends StatelessWidget {
  const _FoldNames({required this.slot, required this.child});

  final _NamesSlot slot;
  final Widget child;

  @override
  Widget build(BuildContext context) => _NamesBox(
    slot: slot,
    child: Opacity(opacity: _FoldScope.of(context) ? 0 : 1, child: child),
  );
}

/// Which box has a layout's names, while there is one in the tree.
class _NamesSlot {
  _RenderNamesBox? box;
}

/// Fills its [slot] while in the tree, and keeps what size it was last
/// laid out at, for [_RenderFold] to know without asking it in the middle
/// of laying itself out.
class _NamesBox extends SingleChildRenderObjectWidget {
  const _NamesBox({required this.slot, required super.child});

  final _NamesSlot slot;

  @override
  _RenderNamesBox createRenderObject(BuildContext context) =>
      _RenderNamesBox(slot);

  @override
  void updateRenderObject(BuildContext context, _RenderNamesBox box) =>
      box.slot = slot;
}

class _RenderNamesBox extends RenderProxyBox {
  _RenderNamesBox(this._slot);

  _NamesSlot _slot;
  set slot(_NamesSlot value) {
    if (identical(value, _slot)) return;
    if (identical(_slot.box, this)) _slot.box = null;
    _slot = value;
    if (attached) _slot.box = this;
  }

  Size? laidOut;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _slot.box = this;
  }

  @override
  void detach() {
    if (identical(_slot.box, this)) _slot.box = null;
    laidOut = null;
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    laidOut = size;
  }
}

/// Lays out its children, the full layout, the folded one and the names
/// gliding between them: the two layouts as wide as it is and each as high
/// as it needs, both at its foot, and itself as high as the one or the
/// other as far as [folded] is from 0 to 1, with nothing of them over its
/// top; the names, [folded] of the way from where the full layout has its
/// own ([fullNames]) to where the folded one does ([compactNames]), as wide
/// as they are there, that far between.
class _Fold extends MultiChildRenderObjectWidget {
  const _Fold({
    required this.folded,
    required this.fullNames,
    required this.compactNames,
    required super.children,
  });

  final double folded;
  final _NamesSlot fullNames;
  final _NamesSlot compactNames;

  @override
  _RenderFold createRenderObject(BuildContext context) =>
      _RenderFold(folded, fullNames, compactNames);

  @override
  void updateRenderObject(BuildContext context, _RenderFold renderObject) =>
      renderObject
        ..folded = folded
        ..fullNames = fullNames
        ..compactNames = compactNames;
}

class _FoldParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderFold extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FoldParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FoldParentData> {
  _RenderFold(this._folded, this.fullNames, this.compactNames);

  double _folded;
  set folded(double value) {
    if (value == _folded) return;
    _folded = value;
    markNeedsLayout();
  }

  _NamesSlot fullNames;
  _NamesSlot compactNames;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FoldParentData) {
      child.parentData = _FoldParentData();
    }
  }

  BoxConstraints _each(BoxConstraints constraints) =>
      BoxConstraints.tightFor(width: constraints.maxWidth);

  double _between(double full, double compact) =>
      ui.lerpDouble(full, compact, _folded)!;

  RenderBox get _full => firstChild!;
  RenderBox get _compact => childAfter(_full)!;
  RenderBox get _glide => lastChild!;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final full = _full.getDryLayout(_each(constraints)).height;
    final compact = _compact.getDryLayout(_each(constraints)).height;
    return constraints.constrain(
      Size(constraints.maxWidth, _between(full, compact)),
    );
  }

  /// Where the names are, in this, as [slot]'s layout has them laid out.
  Rect? _names(_NamesSlot slot) {
    final box = slot.box;
    if (box == null || !box.attached) return null;
    final size = box.laidOut;
    if (size == null) return null;
    return MatrixUtils.transformRect(
      box.getTransformTo(this),
      Offset.zero & size,
    );
  }

  @override
  void performLayout() {
    final each = _each(constraints);
    final full = _full..layout(each, parentUsesSize: true);
    final compact = _compact..layout(each, parentUsesSize: true);
    size = constraints.constrain(
      Size(
        constraints.maxWidth,
        _between(full.size.height, compact.size.height),
      ),
    );
    for (final child in [full, compact]) {
      (child.parentData! as _FoldParentData).offset = Offset(
        0,
        size.height - child.size.height,
      );
    }
    // The names, between where each layout has them.
    final from = _names(fullNames);
    final to = _names(compactNames);
    final glide = _glide;
    if (from == null || to == null) {
      glide.layout(const BoxConstraints.tightFor(width: 0, height: 0));
      (glide.parentData! as _FoldParentData).offset = Offset.zero;
      return;
    }
    glide.layout(
      BoxConstraints(maxWidth: _between(from.width, to.width)),
      parentUsesSize: true,
    );
    (glide.parentData! as _FoldParentData).offset = Offset.lerp(
      from.topLeft,
      to.topLeft,
      _folded,
    )!;
  }

  @override
  double computeMinIntrinsicHeight(double width) => _between(
    _full.getMinIntrinsicHeight(width),
    _compact.getMinIntrinsicHeight(width),
  );

  @override
  double computeMaxIntrinsicHeight(double width) => _between(
    _full.getMaxIntrinsicHeight(width),
    _compact.getMaxIntrinsicHeight(width),
  );

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  /// Whether a layout is higher than this, by more than half a pixel, as
  /// one is between the two heights: what is over its top is cut off. At
  /// rest it is as high as the one layout there, and cuts nothing off, so
  /// that on the player's way into the mini player, or out of it, what is
  /// in it is drawn where it goes, over its edges.
  bool get _cuts =>
      math.max(_full.size.height, _compact.size.height) > size.height + 0.5;

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _cuts ? Offset.zero & size : null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_cuts) {
      _clip.layer = null;
      defaultPaint(context, offset);
      return;
    }
    _clip.layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      defaultPaint,
      oldLayer: _clip.layer,
    );
  }

  final _clip = LayerHandle<ClipRectLayer>();

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }
}

/// How far along the track is, as a thin line: in the phone's player folded
/// under what is in its cover's place, where its seek bar was.
class _Along extends ConsumerWidget {
  const _Along();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final duration = ref.watch(
      playbackProvider.select((state) => state.duration),
    );
    final position = ref.watch(playbackPositionProvider).value ?? Duration.zero;
    final along = duration > Duration.zero
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    return ExcludeSemantics(
      child: LinearProgressIndicator(
        value: along,
        minHeight: 2,
        borderRadius: BorderRadius.circular(1),
        color: Theme.of(context).colorScheme.onSurface,
        backgroundColor: const Color(0x33FFFFFF),
      ),
    );
  }
}

/// Adds what is playing to a playlist, which needs the server.
class _AddToPlaylist extends ConsumerWidget {
  const _AddToPlaylist({
    required this.current,
    this.size = 26,
    this.atFoot = false,
  });

  final QueueItem current;
  final double size;

  /// At the foot of a phone's player, in the color of the buttons and
  /// pills beside it there.
  final bool atFoot;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AddToPlaylistButton(
    iconSize: size,
    color: atFoot ? Theme.of(context).colorScheme.onSurface : null,
    adding: (
      what: current.track.title,
      trackIds: () => [current.listed.track.id],
    ),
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
    return MoreButton(
      entries: (context) => [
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
          MenuAction(
            'Stop radio',
            ref.read(playbackProvider.notifier).stopRadio,
            icon: Icons.stop_circle_outlined,
          ),
      ],
    );
  }
}

/// The least height for the player standing up: on a phone the cover over
/// the controls, and in a window the cover over the names beside what is up
/// next. Shorter, and wider than high, as a phone on its side is even when
/// it is as wide as a window, the player lies on its side: see
/// [_PhonePlayer].
const _tallEnoughUpright = 540.0;

/// Whether the player for a screen of [size] lies on its side.
bool _sideways(Size size) =>
    size.width > size.height && size.height < _tallEnoughUpright;

/// The player in a wide window: the cover large, with the track's names and
/// every control under it, at the left; what is up next, the lyrics and the
/// devices at the right.
///
/// It comes in over what it opens over: the cover blurred behind it first,
/// so the two are seen through each other only briefly; its cover out of
/// the one pressed, or the player bar's ([CoverFlight]); and the rest
/// rising into place once that has begun. Going, the same the other way:
/// the rest first, and the cover back into its place. [coming] is how far
/// in it is, where anything moves.
class _WidePlayer extends ConsumerStatefulWidget {
  const _WidePlayer({
    required this.current,
    required this.onClose,
    this.coming,
  });

  final QueueItem current;
  final VoidCallback onClose;
  final Animation<double>? coming;

  @override
  ConsumerState<_WidePlayer> createState() => _WidePlayerState();
}

/// The blurred cover behind the wide player comes in over the first half
/// of its way in, and goes over the last half of its way out.
const _backdropShown = Interval(0, 0.5, curve: Curves.easeOut);

class _WidePlayerState extends ConsumerState<_WidePlayer>
    with SingleTickerProviderStateMixin {
  /// What the tabs at the right show, in their order. With the cover
  /// always there, it is what is up next that stands for it.
  static const _tabs = [
    PlayerShowing.queue,
    PlayerShowing.lyrics,
    PlayerShowing.devices,
    PlayerShowing.party,
  ];

  static int _tabOf(PlayerShowing showing) =>
      showing == PlayerShowing.cover ? 0 : _tabs.indexOf(showing);

  late final _tab = TabController(
    length: _tabs.length,
    vsync: this,
    initialIndex: _tabOf(ref.read(playerShowingProvider)),
  )..addListener(_tabChosen);

  /// A tab pressed, or swiped to, is what the player shows from then on.
  void _tabChosen() {
    if (_tabOf(ref.read(playerShowingProvider)) != _tab.index) {
      ref.read(playerShowingProvider.notifier).show(_tabs[_tab.index]);
    }
  }

  /// How far the cover has come, and the rest, as [_WidePlayer.coming] is.
  Animation<double>? _flown;
  Animation<double>? _risen;

  @override
  void initState() {
    super.initState();
    _ease();
  }

  @override
  void didUpdateWidget(_WidePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.coming, widget.coming)) _ease();
  }

  void _ease() {
    final coming = widget.coming;
    _flown = coming?.drive(CurveTween(curve: Curves.easeInOutCubic));
    _risen = coming?.drive(
      CurveTween(curve: const Interval(0.35, 1, curve: Curves.easeOut)),
    );
  }

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  /// How far apart the cover and the names are, the names and the seek bar,
  /// and the rows of controls under it.
  static const _underCover = Space.xl;
  static const _underNames = Space.md;
  static const _betweenRows = Space.xs;

  /// How high the transport is, and the volume; the seek bar's height
  /// depends on its times' text: see [_controlsHeight].
  static const _transportHeight = 72.0;
  static const _volumeHeight = kMinInteractiveDimension;

  /// How high everything under the names is, with text at the size it is.
  static double _controlsHeight(BuildContext context) {
    final times = Theme.of(context).textTheme.bodySmall;
    final line = MediaQuery.textScalerOf(context)
        .scale((times?.fontSize ?? 12) * (times?.height ?? 1.4));
    return _underNames +
        SlimSlider.height +
        line +
        _betweenRows +
        _transportHeight +
        _betweenRows +
        _volumeHeight;
  }

  /// How far apart shuffle and repeat are from previous and next, and
  /// previous and next from play; and so the least width the names and the
  /// controls under the cover are given, however small it is.
  static const _outerGap = 28.0;
  static const _innerGap = 20.0;
  static const _cluster =
      2 * kMinInteractiveDimension +
      2 * _outerGap +
      2 * (40.0 + 16) +
      2 * _innerGap +
      _transportHeight;
  static const _leastColumn = _cluster + Space.xs;

  /// The largest the cover is drawn, however large the window: about as
  /// sharp as the largest picture there is of it.
  static const _largestCover = 840.0;

  /// Whether [title], set large, needs two lines at [width] beside the
  /// heart and the add button.
  bool _twoLines(BuildContext context, String title, double width) {
    final painter = TextPainter(
      text: TextSpan(
        text: title,
        style: Theme.of(context).textTheme.displaySmall,
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: math.max(0, width - 2 * kMinInteractiveDimension));
    final two = painter.didExceedMaxLines;
    painter.dispose();
    return two;
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final onClose = widget.onClose;
    final failed = ref.watch(
      playbackProvider.select((state) => state.error != null),
    );
    // What leads to the devices from elsewhere in the player turns to
    // their tab.
    ref.listen(playerShowingProvider, (_, showing) {
      final tab = _tabOf(showing);
      if (_tab.index == tab) return;
      Motion.reduced(context) ? _tab.index = tab : _tab.animateTo(tab);
    });
    final risen = _risen;
    Widget rises(Widget child) => risen == null
        ? child
        : AnimatedBuilder(
            animation: risen,
            builder: (context, child) => Opacity(
              opacity: risen.value,
              child: Transform.translate(
                offset: Offset(0, Space.lg * (1 - risen.value)),
                child: child,
              ),
            ),
            child: child,
          );
    final flown = _flown;
    final width = MediaQuery.sizeOf(context).width;
    // The panel is as wide as its rows need, and no wider however wide the
    // window: the rest is the cover's.
    final panel = (width * 0.3).clamp(340.0, 460.0);
    const body = EdgeInsets.fromLTRB(Space.xxl, Space.md, Space.xl, Space.xl);
    // Beside the panel, where the cover and what is under it are.
    final stage = EdgeInsets.only(
      left: body.left,
      right: Space.xxl + panel + body.right,
    );

    final top = Stack(
      children: [
        // Where the music is from, over the middle of the cover rather
        // than of the window.
        Positioned.fill(
          child: Padding(
            padding: stage.copyWith(top: Space.sm),
            child: Center(
              child: IgnorePointer(child: _PlayingFrom(current: current)),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            Space.sm,
            Space.sm,
            Space.sm + ref.watch(playerCornerRoomProvider),
            0,
          ),
          child: Row(
            children: [
              _CloseButton(onPressed: onClose),
              const Spacer(),
              const PartyButton(size: 24),
              const DevicesButton(size: 24),
              const _PlayerMenu(),
            ],
          ),
        ),
      ],
    );

    Widget nowPlaying(BoxConstraints constraints) {
      // The cover as large as there is the room for over the names and
      // the controls, the names on one line where they fit on one beside
      // a cover that large, and on two where they do not.
      double coverFor(int lines) => math
          .min(
            math.min(
              constraints.maxWidth,
              constraints.maxHeight -
                  _underCover -
                  _Titles.heightOf(
                    context,
                    large: true,
                    lines: lines,
                    failedLines: failed ? 2 : 0,
                  ) -
                  _controlsHeight(context),
            ),
            _largestCover,
          )
          .clamp(160.0, _largestCover);
      double columnFor(double cover) =>
          math.min(constraints.maxWidth, math.max(cover, _leastColumn));
      var lines = 1;
      var cover = coverFor(1);
      if (_twoLines(context, current.track.title, columnFor(cover))) {
        lines = 2;
        cover = coverFor(2);
      }
      final column = columnFor(cover);
      final art = DecoratedBox(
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
      );
      // Where even the least cover leaves too little room, as with text
      // very large in a short window, all of it is drawn smaller to fit.
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox(
          width: column,
          // From the foot up, so that the cover is drawn last, over the
          // rest, as it flies over them on the way in and out.
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            verticalDirection: VerticalDirection.up,
            children: [
              rises(
                const Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SeekBar(wide: true),
                    SizedBox(height: _betweenRows),
                    // Play in the middle, under the middle of the cover,
                    // with shuffle and repeat close by rather than out at
                    // the edges.
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        ShuffleButton(size: 22),
                        SizedBox(width: _outerGap),
                        TransportControls(large: true, gap: _innerGap),
                        SizedBox(width: _outerGap),
                        RepeatButton(size: 22),
                      ],
                    ),
                    SizedBox(height: _betweenRows),
                    // As wide as the buttons over it: what mutes it under
                    // shuffle, the loud end under repeat.
                    Center(
                      child: SizedBox(width: _cluster, child: _Volume()),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: _underNames),
              rises(
                Row(
                  children: [
                    Expanded(
                      child: _Titles(
                        current: current,
                        large: true,
                        lines: lines,
                      ),
                    ),
                    FavoriteButton(track: current.listed, iconSize: 28),
                    _AddToPlaylist(current: current, size: 28),
                  ],
                ),
              ),
              const SizedBox(height: _underCover),
              Center(
                child: flown == null
                    ? art
                    : CoverFlight(
                        progress: flown,
                        covers: ref.watch(playingCoversProvider),
                        child: art,
                      ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Where the app has the window's title bar, what is not pressed on
        // the row moves the window, as its own buttons sit at its end.
        rises(WindowDragArea(child: top)),
        Expanded(
          child: Padding(
            padding: body,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => nowPlaying(constraints),
                  ),
                ),
                const SizedBox(width: Space.xxl),
                SizedBox(
                  width: panel,
                  // Material rather than a plain color: rows' ink shows
                  // on it.
                  child: rises(
                    Material(
                      color: const Color(0x40000000),
                      borderRadius: BorderRadius.circular(Radii.panel),
                      clipBehavior: Clip.antiAlias,
                      // What is up next first; the lyrics and the devices
                      // a tab away.
                      child: Column(
                        children: [
                          TabBar(
                            controller: _tab,
                            tabs: const [
                              Tab(text: 'Up next'),
                              Tab(text: 'Lyrics'),
                              Tab(text: 'Devices'),
                              Tab(child: PartyTabLabel()),
                            ],
                          ),
                          Expanded(
                            child: TabBarView(
                              controller: _tab,
                              children: const [
                                QueueView(),
                                LyricsView(large: true),
                                DevicesList(),
                                PartyList(),
                              ],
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
      ],
    );
  }
}

/// How loud it plays, under the transport in a wide window's player, over
/// the bar that has it otherwise: a button that mutes it, the level as a
/// thin line like the seek bar's, quieter, and what the loud end is.
class _Volume extends ConsumerStatefulWidget {
  const _Volume();

  @override
  ConsumerState<_Volume> createState() => _VolumeState();
}

class _VolumeState extends ConsumerState<_Volume> {
  bool _held = false;

  @override
  Widget build(BuildContext context) {
    final volume = ref.watch(volumeProvider);
    final change = ref.read(volumeProvider.notifier);
    final colors = ModuloColors.of(context);
    return Row(
      children: [
        IconButton(
          tooltip: volume == 0 ? 'Unmute' : 'Mute',
          iconSize: 20,
          color: colors.textSecondary,
          icon: Icon(volume == 0 ? Icons.volume_off : Icons.volume_down),
          onPressed: change.toggleMute,
        ),
        Expanded(
          child: SliderOverlay(
            child: Semantics(
              label: 'Volume',
              child: SizedBox(
                height: SlimSlider.height,
                child: SlimSlider(
                  quiet: true,
                  held: _held,
                  child: Slider(
                    value: volume,
                    padding: EdgeInsets.zero,
                    onChanged: change.set,
                    onChangeStart: (_) => setState(() => _held = true),
                    onChangeEnd: (_) => setState(() => _held = false),
                    semanticFormatterCallback: (value) =>
                        '${(value * 100).round()}%',
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          width: kMinInteractiveDimension,
          child: ExcludeSemantics(
            child: Icon(Icons.volume_up, size: 20, color: colors.textMuted),
          ),
        ),
      ],
    );
  }
}

/// What only the full player has comes in over the last half of its way
/// out of the mini player, and what only the mini player has is gone at
/// the start. Between the two there is the cover, growing, with the names
/// beside it as the mini player has them. Once the full player's controls
/// begin to show, the names go under the cover, and there the mini
/// player's give way to the full player's.
final _arriving = CurveTween(curve: const Interval(MorphFlight.under, 0.9));
final _leaving = Tween<double>(
  begin: 1,
  end: 0,
).chain(CurveTween(curve: const Interval(0, 0.1)));
final _namesArriving = CurveTween(
  curve: const Interval(MorphFlight.under, 0.6),
);
const _namesLeaving = _SmallNamesShown();

/// How much the mini player's names show on the way up: wholly while they
/// are beside the cover, faintly as they pass behind it on their way under
/// it, wholly again there, and then not at all once the full player's have
/// taken over.
class _SmallNamesShown extends Animatable<double> {
  const _SmallNamesShown();

  @override
  double transform(double t) {
    const from = MorphFlight.stillBeside;
    const to = MorphFlight.under;
    final passing = ((t - from) / (to - from)).clamp(0.0, 1.0);
    final handedOver = ((t - to) / (0.6 - to)).clamp(0.0, 1.0);
    return (1 - 0.8 * math.sin(math.pi * passing)) * (1 - handedOver);
  }
}

/// How far back towards the mini player Android's back gesture takes the
/// player before it is let go, as a share of the way.
const _backPeek = 0.25;

/// How many times larger text set in [large] is than the same in [small].
double? _grows(TextStyle? large, TextStyle? small) {
  final from = small?.fontSize;
  final to = large?.fontSize;
  return from == null || to == null || from <= 0 ? null : to / from;
}

/// The player on a phone: the cover, or the lyrics or what is up next in
/// its place, and every control below it. On its side, in any window wider
/// than high and too short for the player to stand up (see [_sideways]),
/// the controls are beside the cover instead, at the right.
///
/// It is the mini player grown: see [PlayerMorph]. With as little as can
/// be to move there is none of that, and it is simply there.
class _PhonePlayer extends ConsumerStatefulWidget {
  const _PhonePlayer({
    required this.current,
    required this.onClose,
    this.typing = false,
  });

  final QueueItem current;
  final VoidCallback onClose;

  /// Whether the keyboard is up, as for a listen party's code.
  final bool typing;

  @override
  ConsumerState<_PhonePlayer> createState() => _PhonePlayerState();
}

class _PhonePlayerState extends ConsumerState<_PhonePlayer>
    with WidgetsBindingObserver {
  /// Shows [showing] in the cover's place, or the cover again.
  void _show(PlayerShowing showing) =>
      ref.read(playerShowingProvider.notifier).toggle(showing);

  final _places = MorphPlaces();

  /// Where the full layout, and the folded one, have the track's names,
  /// for them to glide between: see [_Folding].
  final _fullNames = _NamesSlot();
  final _compactNames = _NamesSlot();

  /// What shows in the cover's place, kept as it is wherever the player
  /// puts it: a listen party's code being typed stays, and so does the
  /// keyboard, as the player makes room for it.
  final _inPlace = GlobalKey();

  /// How far out of the mini player it is, if it moves at all.
  PlayerMorph? _morph;
  ModalRoute<Object?>? _route;

  /// The player, while a finger has hold of it.
  PlayerHold? _holding;

  /// How far down the finger has gone from where it came down, and whether
  /// it has moved at all.
  double _pulled = 0;
  bool _dragged = false;

  /// The player, while Android's back gesture has hold of it, and how far
  /// up it was when that began.
  PlayerHold? _backing;
  double _backedFrom = 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _morph = PlayerMorph.maybeOf(context);
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _dragDown(DragDownDetails details) {
    _pulled = 0;
    _dragged = false;
    _holding = null;
    // Caught on its way up or down, it stops under the finger.
    final hold = _morph?.hold;
    if (hold != null && hold.settling && hold.take()) _holding = hold;
  }

  void _dragStart(DragStartDetails details) {}

  void _dragUpdate(DragUpdateDetails details) {
    final by = details.primaryDelta ?? 0;
    if (by == 0) return;
    _dragged = true;
    _pulled += by;
    final holding = _holding;
    if (holding != null) return holding.dragBy(-by);
    // At rest it is taken once the finger is below where it came down,
    // and from there goes with the finger, either way. A finger's first
    // movement is not to be trusted to say which way it is going.
    final hold = _morph?.hold;
    if (_pulled > 0 && hold != null && hold.take()) {
      _holding = hold;
      hold.dragBy(-_pulled);
    }
  }

  void _dragEnd(DragEndDetails details) {
    final speed = details.primaryVelocity ?? 0;
    final holding = _holding;
    _holding = null;
    if (holding != null) {
      // Caught and let go where it was, it goes on as it was going.
      _dragged ? holding.letGo(speed: -speed) : holding.resume();
    } else if (_morph == null &&
        _pulled > 0 &&
        (speed > Motion.flick || _pulled > 80)) {
      // With as little as can be to move, it closes when let go.
      widget.onClose();
    }
  }

  void _dragCancel() {
    _holding?.resume();
    _holding = null;
  }

  // --- Android's back gesture ---------------------------------------------
  //
  // It shows the player on its way back into the mini player before it is
  // let go. Without this the gesture still closes the player when let go.

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final morph = _morph;
    if (!mounted || morph == null || !morph.usable) return false;
    // Something over the player, such as a menu, goes back first.
    if (_holding != null || !(_route?.isCurrent ?? false)) return false;
    if (!morph.hold.take()) return false;
    _backing = morph.hold;
    _backedFrom = morph.progress.value;
    _peek(backEvent.progress);
    return true;
  }

  void _peek(double progress) => _backing?.moveTo(
    _backedFrom *
        (1 - _backPeek * Curves.easeOut.transform(progress.clamp(0.0, 1.0))),
  );

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) =>
      _peek(backEvent.progress);

  @override
  void handleCommitBackGesture() {
    _backing?.send(open: false);
    _backing = null;
  }

  @override
  void handleCancelBackGesture() {
    _backing?.send(open: true);
    _backing = null;
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final colors = ModuloColors.of(context);
    final morph = _morph;
    final shown = ref.watch(playerShowingProvider);
    Widget pill(
      String label,
      IconData? icon,
      PlayerShowing showing, {
      bool bare = false,
    }) {
      final on = shown == showing;
      final scheme = Theme.of(context).colorScheme;
      // Its icon alone, as large as a thumb needs, with its name said when
      // pointed at or read out.
      if (bare) {
        return Semantics(
          selected: on,
          child: IconButton(
            tooltip: label,
            iconSize: 24,
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            style: on
                ? IconButton.styleFrom(
                    backgroundColor: scheme.onSurface,
                    foregroundColor: colors.panel,
                  )
                : null,
            color: on ? colors.panel : scheme.onSurface,
            icon: Icon(icon),
            onPressed: () => _show(showing),
          ),
        );
      }
      final mark = icon == null ? null : Icon(icon, size: _pillIcon);
      return Padding(
        padding: const EdgeInsets.only(left: Space.sm),
        child: Semantics(
          selected: on,
          child: on
              ? FilledButton.icon(
                  onPressed: () => _show(showing),
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.onSurface,
                    foregroundColor: colors.panel,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(
                      horizontal: _pillPadding,
                    ),
                  ),
                  icon: mark,
                  label: Text(label),
                )
              : OutlinedButton.icon(
                  onPressed: () => _show(showing),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(
                      horizontal: _pillPadding,
                    ),
                  ),
                  icon: mark,
                  label: Text(label),
                ),
        ),
      );
    }

    final content = SafeArea(child: _content(context, current, shown, pill));
    // Dragged down by a finger, anywhere that does not scroll, the player
    // goes back down into the mini player, with the finger. The button at
    // its top does the same, and is what assistive technology is told
    // about. On its way up or down it is the finger's alone, to catch:
    // nothing on it is pressed until it is nearly up.
    final player = FingerDrag(
      axis: Axis.vertical,
      behavior: HitTestBehavior.opaque,
      onDown: _dragDown,
      onStart: _dragStart,
      onUpdate: _dragUpdate,
      onEnd: _dragEnd,
      onCancel: _dragCancel,
      child: morph == null
          ? content
          : MorphGate(
              progress: morph.progress,
              usable: morph.usable,
              child: content,
            ),
    );
    if (morph == null) {
      return Stack(
        children: [
          Positioned.fill(child: _Backdrop(current: current, blurred: false)),
          player,
        ],
      );
    }
    return _Rising(
      morph: morph,
      places: _places,
      current: current,
      coverTravels: shown == PlayerShowing.cover,
      child: player,
    );
  }

  /// How large the pills' icons are, and the room either side of what is
  /// in them.
  static const _pillIcon = 18.0;
  static const _pillPadding = 14.0;

  /// How wide the pills are, with their icons or without, with text at the
  /// size it is: for whether there is room for the icons.
  static double _pillsWidth(BuildContext context, {required bool icons}) {
    final style = Theme.of(context).outlinedButtonTheme.style?.textStyle
        ?.resolve(const {});
    var width = 0.0;
    for (final label in const ['Lyrics', 'Up next']) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textScaler: MediaQuery.textScalerOf(context),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      width +=
          Space.sm +
          2 * _pillPadding +
          painter.width +
          // The icon, and the gap after it.
          (icons ? _pillIcon + Space.sm : 0);
      painter.dispose();
    }
    // For what is rounded.
    return width + Space.xs;
  }

  Widget _content(
    BuildContext context,
    QueueItem current,
    PlayerShowing shown,
    Widget Function(
      String label,
      IconData? icon,
      PlayerShowing showing, {
      bool bare,
    })
    pill,
  ) {
    final morph = _morph;
    final text = Theme.of(context).textTheme;
    // What the mini player has nothing of: it spreads out from the card to
    // its place, and fades in. What is beside the names, or under them,
    // keeps its place by them on the way.
    Widget arrives(Widget child, {bool byNames = false}) => morph == null
        ? child
        : MorphSpread(
            progress: morph.progress,
            places: _places,
            follows: byNames ? MorphPiece.names : null,
            child: FadeTransition(
              opacity: morph.progress.drive(_arriving),
              // There for assistive technology from the start, as a page's
              // contents are.
              alwaysIncludeSemantics: true,
              child: child,
            ),
          );
    // What the mini player has too, smaller and beside its cover: the
    // names come from there, growing, taking over from the mini player's
    // own on the way.
    Widget Function(Widget child)? flown(TextStyle? to) => morph == null
        ? null
        : (Widget child) => FadeTransition(
            opacity: morph.progress.drive(_namesArriving),
            alwaysIncludeSemantics: true,
            child: MorphFlight(
              progress: morph.progress,
              places: _places,
              piece: MorphPiece.names,
              other: MorphPiece.smallNames,
              grows: _grows(to, text.titleSmall),
              beside: const (MorphPiece.smallCover, MorphPiece.cover),
              child: child,
            ),
          );
    final names = flown(text.headlineSmall);

    final size = MediaQuery.sizeOf(context);
    final sideways = _sideways(size);

    // The cover, or the lyrics, what is up next or the devices fading in
    // over it.
    final inPlace = AnimatedSwitcher(
      duration: Motion.reduced(context) ? Duration.zero : Motion.page,
      layoutBuilder: (current, previous) =>
          Stack(fit: StackFit.expand, children: [...previous, ?current]),
      child: KeyedSubtree(
        key: ValueKey(shown),
        child: switch (shown) {
          PlayerShowing.lyrics => arrives(const LyricsView()),
          PlayerShowing.queue => arrives(const QueueView()),
          // With the volume of the device the player controls on its row,
          // the one place it is on a phone.
          PlayerShowing.devices => arrives(const DevicesList(atFoot: true)),
          PlayerShowing.party => arrives(const PartyList(atFoot: true)),
          PlayerShowing.cover => LayoutBuilder(
            builder: (context, constraints) {
              final cover = math.max(
                120.0,
                math.min(constraints.maxWidth - 48, constraints.maxHeight - 24),
              );
              // The covers of the queue side by side: swiped sideways, the
              // one before or after comes with the finger, and its track
              // plays.
              Widget pager({required bool up}) => QueuePager(
                // The cover is drawn outside these pages on its way from
                // the mini player, and back. Up, they are cut off at their
                // edges, so that on its side, with the controls beside
                // them, the cover coming or going is not drawn under those.
                clipBehavior: up ? Clip.hardEdge : Clip.none,
                // The cover going and the one coming fade and blur at the
                // edges of the room they have, rather than being sliced.
                fades: true,
                page: (context, item, current) {
                  final art = ArtImage(
                    source: item.art,
                    size: cover,
                    icon: Icons.music_note,
                    // The mini player's, until this one is ready.
                    standIn: current ? MiniPlayerSummary.artSize : null,
                  );
                  return Center(
                    child: current && morph != null
                        // It is the mini player's cover, grown. Its corners
                        // are cut as round as a cover's are at each size.
                        ? MorphFlight(
                            progress: morph.progress,
                            places: _places,
                            piece: MorphPiece.cover,
                            other: MorphPiece.smallCover,
                            corners: const (4, 8),
                            child: RepaintBoundary(child: art),
                          )
                        : art,
                  );
                },
              );
              return morph == null
                  ? pager(up: true)
                  : _WhenUp(
                      progress: morph.progress,
                      builder: (context, up) => pager(up: up),
                    );
            },
          ),
        },
      ),
    );

    // The track's names, with up to [lines] of title and [failedLines] of
    // why it could not be played, and the heart beside them. Where it plays,
    // when that is not here, is the devices button's to say.
    Widget titled({
      required EdgeInsets padding,
      int lines = 2,
      int failedLines = 2,
      bool flies = true,
    }) => Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _FoldNames(
                  slot: _fullNames,
                  child: _Titles(
                    current: current,
                    around: flies ? names : null,
                    lines: lines,
                    failedLines: failedLines,
                  ),
                ),
              ],
            ),
          ),
          arrives(
            FavoriteButton(track: current.listed, iconSize: 28, forThumb: true),
            byNames: true,
          ),
        ],
      ),
    );

    // With something in the cover's place on a phone standing up, the rest
    // of the player folds under it, for it to have the room: the track's
    // names on a line, how far along it is, and play and next. The cover
    // unfolds it again.
    Widget folded({bool flies = true}) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.sm, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: _FoldNames(
                  slot: _compactNames,
                  child: _Titles(
                    current: current,
                    folded: true,
                    around: flies ? flown(text.titleMedium) : null,
                  ),
                ),
              ),
              arrives(
                byNames: true,
                const TransportControls(showPrevious: false),
              ),
            ],
          ),
          arrives(
            byNames: true,
            const Padding(
              padding: EdgeInsets.only(top: Space.sm, right: Space.sm),
              child: _Along(),
            ),
          ),
        ],
      ),
    );

    Widget footRow(EdgeInsets foot) => arrives(
      byNames: true,
      Padding(
        padding: foot,
        child: Row(
          children: [
            const PartyButton(size: 24, forThumb: true),
            const DevicesButton(size: 24, forThumb: true),
            _AddToPlaylist(current: current, atFoot: true),
            // Without their icons where they would not fit with them;
            // where their names would not fit even so, as on the
            // narrowest phones, icons alone, as the buttons beside
            // them are.
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final icons =
                      _pillsWidth(context, icons: true) <= constraints.maxWidth;
                  if (_pillsWidth(context, icons: false) >
                      constraints.maxWidth) {
                    return Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        pill(
                          'Lyrics',
                          Icons.lyrics_outlined,
                          PlayerShowing.lyrics,
                          bare: true,
                        ),
                        pill(
                          'Up next',
                          Icons.queue_music,
                          PlayerShowing.queue,
                          bare: true,
                        ),
                      ],
                    );
                  }
                  return FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        pill(
                          'Lyrics',
                          icons ? Icons.lyrics_outlined : null,
                          PlayerShowing.lyrics,
                        ),
                        pill(
                          'Up next',
                          icons ? Icons.queue_music : null,
                          PlayerShowing.queue,
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );

    Widget transport() => arrives(
      byNames: true,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: Space.lg),
            child: SeekBar(forThumb: true),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.md),
            child: LayoutBuilder(
              builder: (context, constraints) => Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const ShuffleButton(size: 26),
                  TransportControls(
                    large: true,
                    // Closer together on the narrowest phones, which have
                    // no room for more.
                    gap: TransportControls.gapWithin(
                      constraints.maxWidth - 2 * kMinInteractiveDimension,
                    ),
                  ),
                  const RepeatButton(size: 26),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    // The seek bar and the buttons, at the foot where the thumb is, with
    // [foot] around the last row of them.
    Widget controls({required EdgeInsets foot}) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [transport(), footRow(foot)],
    );

    // Typing, as a listen party's code is, the keyboard takes the room of
    // all that is under what shows in the cover's place: that alone shows,
    // over the keyboard, with the way out of the player above it.
    if (widget.typing) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: _CloseButton(onPressed: widget.onClose),
          ),
          Expanded(
            child: KeyedSubtree(key: _inPlace, child: inPlace),
          ),
        ],
      );
    }

    if (sideways) {
      // On its side, the cover, or what is in its place, at the left, and
      // everything that is pressed at the right, under the right thumb:
      // where the music is along the top, and the names over the controls
      // at the foot.
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                arrives(
                  Padding(
                    padding: const EdgeInsets.only(left: Space.xs),
                    child: Row(
                      children: [
                        _CloseButton(onPressed: widget.onClose),
                        Expanded(
                          child: Center(child: _PlayingFrom(current: current)),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: KeyedSubtree(key: _inPlace, child: inPlace),
                ),
                const SizedBox(height: Space.sm),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                arrives(
                  const Padding(
                    padding: EdgeInsets.only(left: Space.lg, right: Space.xs),
                    child: Row(children: [Spacer(), _PlayerMenu()]),
                  ),
                ),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // As many lines as there is the height for.
                      Flexible(
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            const padding = EdgeInsets.fromLTRB(
                              Space.lg,
                              Space.xs,
                              Space.md,
                              Space.xs,
                            );
                            final failed = ref.watch(
                              playbackProvider.select(
                                (state) => state.error != null,
                              ),
                            );
                            final (lines, failedLines) =
                                [
                                  (2, failed ? 2 : 0),
                                  (1, failed ? 2 : 0),
                                  (1, failed ? 1 : 0),
                                ].firstWhere(
                                  (lines) =>
                                      padding.vertical +
                                          _Titles.heightOf(
                                            context,
                                            lines: lines.$1,
                                            failedLines: lines.$2,
                                          ) <=
                                      constraints.maxHeight,
                                  orElse: () => (1, failed ? 1 : 0),
                                );
                            return titled(
                              padding: padding,
                              lines: lines,
                              failedLines: failedLines,
                            );
                          },
                        ),
                      ),
                      controls(
                        foot: const EdgeInsets.fromLTRB(
                          Space.xs,
                          0,
                          Space.md,
                          Space.sm,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    // Under what is in the cover's place: the track's names and every
    // control, or, with something else there, the same folded.
    final isFolded = shown != PlayerShowing.cover;
    final underneath = _Folding(
      folded: isFolded,
      full: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          titled(
            padding: const EdgeInsets.fromLTRB(
              Space.xl,
              Space.lg,
              Space.md,
              Space.sm,
            ),
            flies: !isFolded,
          ),
          transport(),
        ],
      ),
      compact: folded(flies: isFolded),
      fullNames: _fullNames,
      compactNames: _compactNames,
      // The names between the two, their type between the two sizes, on as
      // many lines as the nearer has.
      glide: (t) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            current.track.title,
            style: TextStyle.lerp(text.headlineSmall, text.titleMedium, t),
            maxLines: t < 0.5 ? 2 : 1,
            overflow: TextOverflow.ellipsis,
          ),
          SizedBox(height: ui.lerpDouble(Space.xs, 0, t)),
          LinkedText(
            playingParts(current),
            style: TextStyle.lerp(
              text.bodyLarge,
              text.bodySmall,
              t,
            )?.copyWith(color: ModuloColors.of(context).textSecondary),
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        arrives(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.xs),
            child: Row(
              children: [
                _CloseButton(onPressed: widget.onClose),
                Expanded(
                  child: Center(child: _PlayingFrom(current: current)),
                ),
                const _PlayerMenu(),
              ],
            ),
          ),
        ),
        Expanded(
          child: KeyedSubtree(key: _inPlace, child: inPlace),
        ),
        underneath,
        footRow(
          const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.lg, Space.lg),
        ),
      ],
    );
  }
}

/// Builds [builder] with whether the player is all the way out of the mini
/// player, again only when that changes.
class _WhenUp extends StatefulWidget {
  const _WhenUp({required this.progress, required this.builder});

  final Animation<double> progress;
  final Widget Function(BuildContext context, bool up) builder;

  @override
  State<_WhenUp> createState() => _WhenUpState();
}

class _WhenUpState extends State<_WhenUp> {
  late bool _up = widget.progress.isCompleted;

  @override
  void initState() {
    super.initState();
    widget.progress.addStatusListener(_statusChanged);
  }

  @override
  void didUpdateWidget(_WhenUp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.progress, widget.progress)) return;
    oldWidget.progress.removeStatusListener(_statusChanged);
    widget.progress.addStatusListener(_statusChanged);
    _up = widget.progress.isCompleted;
  }

  @override
  void dispose() {
    widget.progress.removeStatusListener(_statusChanged);
    super.dispose();
  }

  void _statusChanged(AnimationStatus status) {
    if (status.isCompleted != _up) setState(() => _up = status.isCompleted);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _up);
}

/// The phone's player as far out of the mini player as it is: the card's
/// shape and color growing to fill the screen behind [child], and, until
/// it is all the way up, the mini player's likeness where the mini player
/// is, for the player to grow out of and go back into.
class _Rising extends StatefulWidget {
  const _Rising({
    required this.morph,
    required this.places,
    required this.current,
    required this.coverTravels,
    required this.child,
  });

  final PlayerMorph morph;
  final MorphPlaces places;
  final QueueItem current;

  /// Whether the player is showing its cover, which is then the mini
  /// player's, grown; otherwise the mini player's stays where it is.
  final bool coverTravels;
  final Widget child;

  @override
  State<_Rising> createState() => _RisingState();
}

class _RisingState extends State<_Rising> {
  /// Where the mini player's card is; `null` with no mini player.
  Rect? _card;

  /// Whether the player is all the way up, where nothing of the mini
  /// player is left to draw.
  late bool _up = _progress.isCompleted;

  Animation<double> get _progress => widget.morph.progress;

  @override
  void initState() {
    super.initState();
    _progress.addStatusListener(_statusChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // For the first frame; each one after tells where it found the card.
    _card ??= miniPlayerCardIn(
      Navigator.of(context).context.findRenderObject(),
    );
  }

  @override
  void didUpdateWidget(_Rising oldWidget) {
    super.didUpdateWidget(oldWidget);
    final was = oldWidget.morph.progress;
    if (identical(was, _progress)) return;
    was.removeStatusListener(_statusChanged);
    _progress.addStatusListener(_statusChanged);
    _up = _progress.isCompleted;
  }

  @override
  void dispose() {
    _progress.removeStatusListener(_statusChanged);
    super.dispose();
  }

  void _statusChanged(AnimationStatus status) {
    final up = status.isCompleted;
    if (mounted && up != _up) setState(() => _up = up);
  }

  void _cardFound(Rect? card) {
    if (mounted && card != _card) setState(() => _card = card);
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuloColors.of(context);
    final card = _card;
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(
        end: ArtColorsScope.of(context)?.tint ?? palette.selected,
      ),
      duration: Motion.tint,
      builder: (context, tint, child) => MorphFrame(
        progress: _progress,
        places: widget.places,
        tint: tint ?? palette.selected,
        ground: palette.canvas,
        onCard: _cardFound,
        child: child,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!_up && card != null)
            Positioned.fromRect(
              rect: card,
              child: _Likeness(
                progress: _progress,
                places: widget.places,
                current: widget.current,
                coverTravels: widget.coverTravels,
              ),
            ),
          KeyedSubtree(key: const ValueKey('player'), child: widget.child),
        ],
      ),
    );
  }
}

/// The mini player as it lies under the full player, drawn in the full
/// player for it to grow out of. Its heart, play and progress are gone at
/// the start of the way up. Its title and who made it stay beside the
/// cover as it grows, then go under it, behind it on the way, where the
/// full player's take over. Its cover is the full player's, which starts
/// from here.
class _Likeness extends ConsumerWidget {
  const _Likeness({
    required this.progress,
    required this.places,
    required this.current,
    required this.coverTravels,
  });

  final Animation<double> progress;
  final MorphPlaces places;
  final QueueItem current;
  final bool coverTravels;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    final error = ref.watch(playbackProvider.select((state) => state.error));
    Widget leaves(Widget child) =>
        FadeTransition(opacity: progress.drive(_leaving), child: child);
    // The heart, play and progress go as the names go, up with the cover,
    // so that the row they make is one row for as long as it shows.
    Widget rises(Widget child) => MorphSpread(
      progress: progress,
      places: places,
      follows: MorphPiece.smallNames,
      level: true,
      child: leaves(child),
    );
    // To look at only: the mini player itself is under it.
    return IgnorePointer(
      child: ExcludeFocus(
        child: ExcludeSemantics(
          child: MiniPlayerFace(
            current: current,
            rest: rises,
            // The bars go with the heart and play, at the start of the way
            // up, and come back at the end of the way down.
            backdrop: leaves,
            summary: MiniPlayerSummary(
              item: current,
              error: error,
              art: (art) => MorphFlight(
                progress: progress,
                places: places,
                piece: MorphPiece.smallCover,
                child: coverTravels
                    ? const SizedBox.square(
                        dimension: MiniPlayerSummary.artSize,
                      )
                    : leaves(art),
              ),
              names: (names) => MorphFlight(
                progress: progress,
                places: places,
                piece: MorphPiece.smallNames,
                other: MorphPiece.names,
                lands: false,
                grows: _grows(text.headlineSmall, text.titleSmall),
                beside: const (MorphPiece.smallCover, MorphPiece.cover),
                child: FadeTransition(
                  opacity: progress.drive(_namesLeaving),
                  child: names,
                ),
              ),
            ),
          ),
        ),
      ),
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
                    ? 'More radio songs are coming.'
                    : 'Empty. Add songs with Play next, Add to queue or Start '
                          'radio.',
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
