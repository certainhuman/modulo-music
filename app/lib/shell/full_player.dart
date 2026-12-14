import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/drop_bar.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/cover_flight.dart';
import 'package:modulo/shell/desktop_player.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/player_morph.dart';
import 'package:modulo/shell/player_showing.dart';
import 'package:modulo/shell/queue_deck.dart';
import 'package:modulo/shell/queue_pager.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/shell/visualizer.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/finger_drag.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/widgets/set_large.dart';
import 'package:modulo/widgets/song_line.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/widgets/actions_menu.dart';

/// Opens the full player over everything else.
///
/// In a wide window the playing track fills it, over its cover blurred: the
/// cover and the lyrics, large, with one line of controls that comes with
/// the pointer ([DesktopPlayer]). On a phone it is the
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

  /// The player in a wide window, which has keys of its own.
  final _desktop = GlobalKey<DesktopPlayerState>();

  /// Told when it comes up and goes, for the window's buttons over it.
  late final FullPlayersUp _up;
  bool _isUp = false;

  /// How tall the controls at a phone player's foot are, for what is said
  /// in passing to float over them rather than on them.
  final _foot = _Foot();
  late final _overFoot = _OverFoot(_foot);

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
    // On a phone the player stays as it is with nothing playing, the devices
    // where they were: going from another device to this one, or back, is
    // no reason for what is pressed to move.
    final phone = !wide || _sideways(size);
    if (current == null && !phone) {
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
    final art = current?.art;
    final colors = art == null ? null : ref.watch(artColorsProvider(art)).value;
    return ArtColorsScope(
      colors: colors,
      // Esc, on a desktop, goes back to where the player was opened from.
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          // In a wide window: the lyrics and the panel, along the song,
          // over the whole screen. What it leaves is the app's, and Esc's.
          onKeyEvent: (node, event) =>
              _desktop.currentState?.handleKey(
                event,
                onPlayer: node.hasPrimaryFocus,
              ) ??
              KeyEventResult.ignored,
          child: Scaffold(
            // On its way out of the mini player, what it is over shows
            // around it.
            backgroundColor: morph == null && coming == null
                ? ModuloColors.of(context).canvas
                : Colors.transparent,
            // On a phone what is said in passing, as that a song was added
            // to a playlist, floats over the controls at the foot, where
            // the thumb is, rather than on them: over this mark, which is
            // nothing to see or press, kept at their top.
            floatingActionButton: !phone
                ? null
                : const IgnorePointer(
                    child: ExcludeSemantics(
                      child: SizedBox.square(dimension: 1),
                    ),
                  ),
            floatingActionButtonLocation: _overFoot,
            floatingActionButtonAnimator: _StaysPut.animator,
            // On its side, it is a phone's, however wide.
            body: !phone
                ? SafeArea(
                    child: DesktopPlayer(
                      key: _desktop,
                      current: current!,
                      onClose: _close,
                      coming: coming,
                    ),
                  )
                : _PhonePlayer(
                    current: current,
                    onClose: _close,
                    foot: _foot,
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
              // Controlling another device, the devices themselves say
              // which, by the thumb.
              if (remote == null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Space.lg,
                    Space.sm,
                    Space.lg,
                    Space.md,
                  ),
                  child: Text(
                    'Nothing playing',
                    style: theme.textTheme.titleLarge,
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

/// Behind the phone's player: its cover's color fading into the dark.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.current});

  final QueueItem current;

  @override
  Widget build(BuildContext context) {
    final palette = ModuloColors.of(context);
    final tint = ArtColorsScope.of(context)?.tint ?? palette.selected;
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: tint),
      duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
      builder: (context, tint, _) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [tint ?? palette.canvas, palette.canvas],
          ),
        ),
      ),
    );
  }
}

/// The track's title, who made it and its album, each name opening its
/// page; the player goes out of the way of the page a name opens.
class _Titles extends ConsumerWidget {
  const _Titles({
    required this.current,
    this.folded = false,
    this.around,
    this.lines = 2,
    this.failedLines = 2,
  });

  /// What plays; `null` with nothing playing, which is what they say then,
  /// on the same lines, so that nothing around them moves.
  final QueueItem? current;

  /// What is said where the title would be, with nothing playing.
  static const nothing = 'Nothing playing';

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
    final (notice, failure) = ref.watch(
      playbackProvider.select((state) => (state.notice, state.error != null)),
    );
    // Why it could not play, or that it waits for the server.
    final noticeColor = failure
        ? theme.colorScheme.error
        : ModuloColors.of(context).textSecondary;
    final current = this.current;
    if (folded) {
      final names = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            current?.track.title ?? nothing,
            style: theme.textTheme.titleMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (notice == null)
            PlaysWhere(
              otherwise: current == null
                  // A line all the same, for nothing around it to move.
                  ? Text(' ', style: theme.textTheme.bodySmall)
                  : LinkedText(
                      playingParts(current),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: ModuloColors.of(context).textSecondary,
                      ),
                      onOpen: () => Navigator.of(context).pop(),
                    ),
            )
          else
            Text(
              notice,
              style: theme.textTheme.bodySmall?.copyWith(color: noticeColor),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      );
      final shown = around?.call(names) ?? names;
      return current == null
          ? shown
          : PlayingMenuArea(current: current, inPlayer: true, child: shown);
    }
    final title = Text(
      current?.track.title ?? nothing,
      style: theme.textTheme.headlineSmall,
      maxLines: lines,
      overflow: TextOverflow.ellipsis,
    );
    final creditsStyle = theme.textTheme.bodyLarge?.copyWith(
      color: ModuloColors.of(context).textSecondary,
    );
    final credits = current == null
        ? Text(' ', style: creditsStyle)
        : LinkedText(
            playingParts(current),
            style: creditsStyle,
            onOpen: () => Navigator.of(context).pop(),
          );
    final failed = notice == null
        ? null
        : Text(
            notice,
            style: theme.textTheme.bodySmall?.copyWith(color: noticeColor),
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
    final shown = around?.call(names) ?? names;
    return current == null
        ? shown
        : PlayingMenuArea(current: current, inPlayer: true, child: shown);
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
      child: SongLine(
        progress: along,
        playing: ref.watch(playbackProvider.select((state) => state.playing)),
      ),
    );
  }
}

/// Adds what is playing to a playlist, which needs the server.
class _AddToPlaylist extends ConsumerWidget {
  const _AddToPlaylist({required this.current, this.atFoot = false});

  final QueueItem current;

  /// At the foot of a phone's player, in the color of the buttons and
  /// pills beside it there.
  final bool atFoot;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AddToPlaylistButton(
    iconSize: 26,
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
    final remote = ref.watch(
      playbackProvider.select((state) => state.remote?.name),
    );
    final (from, name) = switch (station) {
      // Another device's music: where it plays matters more than from.
      _ when remote != null => ('PLAYING ON', remote),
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
    if (current == null) return const SizedBox(width: 48);
    return PlayingMoreButton(current: current, inPlayer: true);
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
    required this.foot,
    this.typing = false,
  });

  /// What plays; `null` with nothing playing on the device controlled, when
  /// the devices, or the listen party, are in the cover's place, and the
  /// rest is folded under them with nothing to play: as the player is with
  /// them there while something plays, so that nothing moves from one to
  /// the other.
  final QueueItem? current;
  final VoidCallback onClose;

  /// Told how tall the controls at its foot are.
  final _Foot foot;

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
    // From the lyrics, what is up next or the like, it goes back to the
    // cover (see [PopScope] in [build]); with nothing playing, the player
    // closes as a page does.
    if (ref.read(playerShowingProvider) != PlayerShowing.cover ||
        widget.current == null) {
      return false;
    }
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
    final asked = ref.watch(playerShowingProvider);
    // With nothing playing, there is nothing for the cover, the lyrics or
    // what is up next to show.
    final shown = current != null || asked == PlayerShowing.party
        ? asked
        : PlayerShowing.devices;
    // And its button says so, and they stay once something plays.
    if (shown != asked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.current == null) {
          ref.read(playerShowingProvider.notifier).show(PlayerShowing.devices);
        }
      });
    }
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
            onPressed: current == null ? null : () => _show(showing),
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
                  onPressed: current == null ? null : () => _show(showing),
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
                  onPressed: current == null ? null : () => _show(showing),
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
    // Back, from the lyrics, what is up next or anything else in the
    // cover's place, shows the cover again; from the cover, it closes.
    return PopScope(
      canPop: shown == PlayerShowing.cover || current == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) {
          ref.read(playerShowingProvider.notifier).show(PlayerShowing.cover);
        }
      },
      child: current == null
          // With no song to come out of the mini player, it fades.
          ? Stack(
              children: [
                Positioned.fill(child: ColoredBox(color: colors.canvas)),
                if (morph == null)
                  player
                else
                  FadeTransition(opacity: morph.progress, child: player),
              ],
            )
          : morph == null
          ? Stack(
              children: [
                Positioned.fill(child: _Backdrop(current: current)),
                player,
              ],
            )
          : _Rising(
              morph: morph,
              places: _places,
              current: current,
              coverTravels: shown == PlayerShowing.cover,
              child: player,
            ),
    );
  }

  /// With less room than this under the cover, what moves with the music
  /// is not drawn there.
  static const _leastUnderCover = 48.0;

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
    QueueItem? current,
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

    // While a finger drags the seek bar with the cover showing, the lyrics
    // come into its place, following the finger, as the setting has it;
    // the cover comes back when it lets go. The rest stays as it is, the
    // bar under the finger with it.
    final dragLyrics =
        current != null &&
        shown == PlayerShowing.cover &&
        !current.isUpcoming &&
        ref.watch(seekLyricsProvider) &&
        ref.watch(seekingProvider.select((at) => at != null)) &&
        (ref.watch(lyricsProvider(current.track.id)).value?.lines?.isNotEmpty ??
            false);

    // The cover, or the lyrics, what is up next or the devices fading in
    // over it.
    final inPlace = AnimatedSwitcher(
      duration: Motion.reduced(context) ? Duration.zero : Motion.page,
      layoutBuilder: (current, previous) =>
          Stack(fit: StackFit.expand, children: [...previous, ?current]),
      child: KeyedSubtree(
        key: ValueKey(dragLyrics ? PlayerShowing.lyrics : shown),
        child: switch (dragLyrics ? PlayerShowing.lyrics : shown) {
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
              // What moves with the music has the room under the cover,
              // which moves up to give it what there is to spare. The cover
              // stays as large as it is: it is as wide as the names under
              // it. Where too little is to spare, as on a short phone,
              // nothing is drawn here.
              final spare = constraints.maxHeight - cover - 24;
              final room = math.min(
                Visualizer.roomUnderCover(context, ref),
                spare,
              );
              final under = room >= _leastUnderCover ? room : 0.0;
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
              final covers = morph == null
                  ? pager(up: true)
                  : _WhenUp(
                      progress: morph.progress,
                      builder: (context, up) => pager(up: up),
                    );
              if (under == 0) return covers;
              final above = Size(
                constraints.maxWidth,
                constraints.maxHeight - under,
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  // There once the player is up, as what the mini player
                  // has nothing of is.
                  arrives(
                    Visualizer(
                      place: VisualizerPlace.phone,
                      cover: Rect.fromCenter(
                        center: above.center(Offset.zero),
                        width: cover,
                        height: cover,
                      ),
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.only(bottom: under),
                    child: covers,
                  ),
                ],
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
          if (current != null)
            arrives(
              FavoriteButton(
                track: current.listed,
                iconSize: 28,
                forThumb: true,
              ),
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
            if (current != null) _AddToPlaylist(current: current, atFoot: true),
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
      widget.foot.height = 0;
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
                    padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                    child: Row(
                      children: [
                        _CloseButton(onPressed: widget.onClose),
                        Expanded(
                          child: Center(
                            child: current == null
                                ? null
                                : _PlayingFrom(current: current),
                          ),
                        ),
                        // As much at its other end as the way out takes at
                        // this one, so that it is over the middle of the
                        // cover under it.
                        const SizedBox(width: kMinInteractiveDimension),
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
                                (state) => state.notice != null,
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
                      _MeasuredFoot(
                        foot: widget.foot,
                        child: controls(
                          foot: const EdgeInsets.fromLTRB(
                            Space.xs,
                            0,
                            Space.md,
                            Space.sm,
                          ),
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
            current?.track.title ?? _Titles.nothing,
            style: TextStyle.lerp(text.headlineSmall, text.titleMedium, t),
            maxLines: t < 0.5 ? 2 : 1,
            overflow: TextOverflow.ellipsis,
          ),
          SizedBox(height: ui.lerpDouble(Space.xs, 0, t)),
          LinkedText(
            current == null ? const [] : playingParts(current),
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
                  child: Center(
                    child: current == null
                        ? null
                        : _PlayingFrom(current: current),
                  ),
                ),
                const _PlayerMenu(),
              ],
            ),
          ),
        ),
        Expanded(
          child: KeyedSubtree(key: _inPlace, child: inPlace),
        ),
        _MeasuredFoot(
          foot: widget.foot,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              underneath,
              footRow(
                const EdgeInsets.fromLTRB(
                  Space.md,
                  Space.sm,
                  Space.lg,
                  Space.lg,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// How tall the controls at a phone player's foot are, as last laid out.
class _Foot {
  double height = 0;
}

/// Tells [foot] how tall [child] is each time it is laid out: as it folds
/// and unfolds, with nothing built again.
class _MeasuredFoot extends SingleChildRenderObjectWidget {
  const _MeasuredFoot({required this.foot, required super.child});

  final _Foot foot;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasuredFoot(foot);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMeasuredFoot renderObject,
  ) => renderObject.foot = foot;
}

class _RenderMeasuredFoot extends RenderProxyBox {
  _RenderMeasuredFoot(this.foot);

  _Foot foot;

  @override
  void performLayout() {
    super.performLayout();
    foot.height = size.height;
  }
}

/// Where a phone player's [Scaffold] keeps the mark that what is said in
/// passing floats over: at the top of the controls at its foot, which
/// reach down to where the screen's own controls begin.
class _OverFoot extends FloatingActionButtonLocation {
  const _OverFoot(this.foot);

  final _Foot foot;

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry scaffoldGeometry) {
    final bottom = math.min(
      scaffoldGeometry.contentBottom,
      scaffoldGeometry.scaffoldSize.height -
          scaffoldGeometry.minViewPadding.bottom,
    );
    return Offset(
      0,
      bottom - foot.height - scaffoldGeometry.floatingActionButtonSize.height,
    );
  }
}

/// The mark moves straight to where it is put, rather than animating there.
class _StaysPut extends FloatingActionButtonAnimator {
  const _StaysPut();

  static const animator = _StaysPut();

  @override
  Offset getOffset({
    required Offset begin,
    required Offset end,
    required double progress,
  }) => end;

  @override
  Animation<double> getScaleAnimation({required Animation<double> parent}) =>
      const AlwaysStoppedAnimation(1);

  @override
  Animation<double> getRotationAnimation({required Animation<double> parent}) =>
      const AlwaysStoppedAnimation(0);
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
    final (notice, failure) = ref.watch(
      playbackProvider.select((state) => (state.notice, state.error != null)),
    );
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
              notice: notice,
              failure: failure,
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

/// Autoplay, in Up next's heading: lit while songs like what played are to
/// follow what is queued, dim while they are not, and pressed to turn it the
/// other way. While a station started by hand plays, it is that station,
/// pressed to stop it.
class AutoplayToggle extends ConsumerWidget {
  const AutoplayToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final accent = accentOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    final controller = ref.read(playbackProvider.notifier);
    final station = ref.watch(playbackProvider.select((state) => state.radio));
    final autoplay = ref.watch(autoplayProvider);
    final radio = station != null && !station.autoplay;
    final on = radio || autoplay;
    final label = radio ? 'Radio' : 'Autoplay';
    final tip = radio
        ? 'Radio based on ${station.title}. Stop it'
        : autoplay
        ? 'Autoplay is on: songs like what you played follow. Turn it off'
        : 'Autoplay is off. Turn it on';
    final ink = on ? accent : colors.textSecondary;
    final chip = AnimatedContainer(
      duration: Motion.reduced(context) ? Duration.zero : Motion.hover,
      height: scaler.scale(24),
      padding: EdgeInsets.symmetric(horizontal: scaler.scale(9)),
      decoration: BoxDecoration(
        color: on ? accent.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: on ? Colors.transparent : colors.selected,
          width: 1.5,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.radio, size: scaler.scale(13), color: ink),
          SizedBox(width: scaler.scale(5)),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: ink,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
    return Tooltip(
      message: tip,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        button: true,
        toggled: radio ? null : autoplay,
        label: radio ? 'Radio based on ${station.title}' : 'Autoplay',
        hint: radio ? 'stop it' : null,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => radio
                ? controller.stopRadio(dropSongs: true)
                : controller.setAutoplay(!autoplay),
            // Taller to touch than it looks.
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: scaler.scale(6)),
              child: chip,
            ),
          ),
        ),
      ),
    );
  }
}

/// Where what was queued by hand ends in Up next: Autoplay, to turn on or
/// off, then a rule; a station started by hand says what it is based on.
/// Before the first song a station added, or after the last where none
/// has yet.
class _AutoplayLine extends ConsumerWidget {
  const _AutoplayLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final station = ref.watch(playbackProvider.select((state) => state.radio));
    final text = station != null && !station.autoplay
        ? 'based on ${station.title}'
        : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
      // Its words whole where they fit, and the rule on to the end.
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            const AutoplayToggle(),
            if (text != null) ...[
              SizedBox(width: scaler.scale(8)),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * 0.5),
                child: ExcludeSemantics(
                  child: Text(
                    text,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
            SizedBox(width: scaler.scale(10)),
            Expanded(child: Container(height: 1, color: colors.selected)),
          ],
        ),
      ),
    );
  }
}

/// What is playing and what plays after it, which can be reordered by
/// dragging, taken out, jumped to, or cleared.
class QueueView extends ConsumerStatefulWidget {
  const QueueView({
    super.key,
    this.bare = false,
    this.spread = false,
    this.heading,
  });

  /// With [bare], what heads what is up next: under the played songs,
  /// which are over it, and going with the list as it scrolls.
  final Widget? heading;

  /// For a mouse: the cards of the played songs stacked behind what plays
  /// show their names, each to be clicked and dragged.
  final bool spread;

  /// With neither the track playing nor a heading of its own over what is
  /// up next: in a wide window's player, which gives it a [heading], beside
  /// the track itself, large. The played songs are over that heading, with
  /// no card for what plays in front of them.
  final bool bare;

  @override
  ConsumerState<QueueView> createState() => _QueueViewState();
}

class _QueueViewState extends ConsumerState<QueueView> {
  /// Joins the list to the deck at its head, which says where the list
  /// comes to rest and what is carried out of it.
  final _pull = DeckPull();

  /// The played songs are part of the list, over what plays: it starts
  /// scrolled to just under them, the stack of them over what plays, and
  /// keeps its place as they come and go.
  DeckScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  /// Where something dragged in goes, at [at] in the window: before the row
  /// it is over, never before what plays after [start].
  int? _dropTo;

  void _dragOver(Offset at, int start) {
    final queue = ref.read(playbackProvider).queue;
    final to = math.max(start, _pull.placeAt(at.dy) ?? queue.length);
    if (to == _dropTo) return;
    _dropTo = to;
    _pull.carrying.value = DeckCarry(to: to, room: _pull.rowHeight);
    final after = to - 1 < queue.length ? queue[to - 1].track.title : null;
    ref
        .read(dropOverProvider.notifier)
        .over(
          DropOver(
            upNextDropId,
            (playable, {required shift}) => after == null
                ? 'Put ${playable.named} in the queue'
                : 'Put ${playable.named} after "$after"',
          ),
        );
  }

  void _dragLeft() {
    _dropTo = null;
    _pull.carrying.value = null;
    ref.read(dropOverProvider.notifier).left(upNextDropId);
  }

  void _dropped(Playable playable) {
    final to = _dropTo;
    ref.read(dropOverProvider.notifier).left(upNextDropId);
    _dropTo = null;
    if (to == null) {
      _pull.carrying.value = null;
      return;
    }
    // Into the room the rows parted for it.
    final rest = _pull.restOf(to);
    final box = context.findRenderObject();
    if (rest != null && box is RenderBox && box.hasSize) {
      landAt(
        ref,
        Rect.fromCenter(
          center: rest,
          width: box.size.width - 2 * Space.lg,
          height: _pull.rowHeight,
        ),
        upNextDropId,
      );
    } else {
      landOn(context, ref, upNextDropId);
    }
    final read = ProviderScope.containerOf(context, listen: false).read;
    unawaited(
      dropIntoPlayerQueue(read, playable, to).whenComplete(() {
        // The rows are where they are to be already: none of them glides.
        _pull
          ..snap = true
          ..carrying.value = null;
        WidgetsBinding.instance.addPostFrameCallback((_) => _pull.snap = false);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bare = widget.bare;
    final theme = Theme.of(context);
    final playback = ref.watch(playbackProvider);
    final controller = ref.read(playbackProvider.notifier);
    final current = playback.current;
    final upNext = playback.upNext;
    final start = playback.index + 1;
    // The first of what is next that a station added, while it plays: the
    // line with Autoplay goes over it, or after the last where there is none.
    final fromStation = playback.radio == null
        ? -1
        : upNext.indexWhere((item) => item.fromRadio);
    // Said by that line, where anything follows: not again where nothing
    // is next.
    final follows = playback.radio != null || ref.watch(autoplayProvider);
    // Going to another page from a song's menu puts the player away, where
    // the queue is in it rather than in a panel beside the page.
    final leaving = ModalRoute.of(context) is FullPlayerRoute
        ? () => Navigator.of(context).pop()
        : null;
    if (current != null) {
      _scroll ??= DeckScrollController(
        pull: _pull,
        rest: QueueDeck.restOffset(
          context,
          played: playback.index,
          front: !bare,
          spread: widget.spread,
        ),
      );
    }
    Widget heading(String text, {Widget? action}) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
      child: Row(
        children: [
          // All the room but the button's, which is so at the end.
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

    final stack = Stack(
      fit: StackFit.expand,
      children: [
        ReorderableListView.builder(
          scrollController: _scroll,
          // Dragged even where it is too short to scroll, as a list is when it
          // is given no physics: a drag on it is never the player's.
          physics: DeckPhysics(
            _pull,
            parent: bare ? null : const AlwaysScrollableScrollPhysics(),
          ),
          buildDefaultDragHandles: false,
          header: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // What plays as a card, what played stacked behind it; not beside
              // the track set large, which is what plays already.
              if (current != null)
                QueueDeck(
                  leaving: leaving,
                  pull: _pull,
                  spread: widget.spread,
                  front: !bare,
                ),
              if (bare)
                if (widget.heading case final heading?)
                  Padding(
                    // Clear of the played songs over it.
                    padding: EdgeInsets.only(
                      top: playback.index > 0 ? Space.md : 0,
                    ),
                    child: heading,
                  ),
              if (!bare)
                heading(
                  'Up next',
                  action: upNext.isEmpty
                      ? null
                      : OutlinedButton(
                          onPressed: controller.clear,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 32),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                          child: const Text('Clear'),
                        ),
                ),
              if (upNext.isEmpty && !follows)
                // Out of the way of a played song carried here, which
                // goes where it was.
                ValueListenableBuilder<DeckCarry?>(
                  valueListenable: _pull.carrying,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: Text(
                      'Empty. Add songs with Play next, Add to queue '
                      'or Start radio.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  builder: (context, carry, child) {
                    final shown = carry?.to == null
                        ? child!
                        : const SizedBox(width: double.infinity);
                    // An animation of no length cannot be laid out.
                    if (Motion.reduced(context)) return shown;
                    return AnimatedSize(
                      duration: Motion.hover,
                      alignment: Alignment.topCenter,
                      child: shown,
                    );
                  },
                ),
              // Closing as the first of what was next rises to play,
              // so that the rest glide up after it.
              ValueListenableBuilder<double>(
                valueListenable: _pull.gap,
                builder: (context, gap, _) => SizedBox(height: gap),
              ),
            ],
          ),
          // Where one carried out of the deck goes, past the last.
          footer: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // First, so that the line after the rows moves down with them
              // as they part.
              UpNextEnd(pull: _pull),
              if (current != null && fromStation < 0) const _AutoplayLine(),
              // The empty line, with Autoplay off, is under it.
              if (upNext.isEmpty && !follows && current != null)
                const SizedBox(height: Space.sm),
            ],
          ),
          // The line where what a station added begins is a place in the
          // list of its own, which songs are dragged past.
          itemCount: upNext.length + (fromStation < 0 ? 0 : 1),
          // `to` is the place among the rows once the dragged one is lifted
          // out, which is how the controller counts it too.
          onReorderItem: (from, to) {
            if (fromStation < 0) {
              controller.moveInQueue(start + from, start + to);
              return;
            }
            // Where the line is once the dragged one is lifted out.
            final line = from < fromStation ? fromStation - 1 : fromStation;
            controller.moveInQueue(
              start + (from > fromStation ? from - 1 : from),
              start + (to > line ? to - 1 : to),
            );
          },
          itemBuilder: (context, at) {
            if (at == fromStation) {
              return _PartsWith(
                key: const ValueKey(_AutoplayLine),
                pull: _pull,
                index: start + fromStation,
                child: const _AutoplayLine(),
              );
            }
            // The song this place is, past the line where there is one.
            final index = fromStation >= 0 && at > fromStation ? at - 1 : at;
            final item = upNext[index];
            final row = Dismissible(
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
              child: UpNextSlot(
                pull: _pull,
                index: start + index,
                child: _QueueTile(
                  item: item,
                  onTap: () => controller.jumpTo(start + index),
                  menu: (context) => [
                    ...queuedSongMenu(context, ref, item, leaving: leaving),
                    const MenuDivider(),
                    MenuAction(
                      'Remove from the queue',
                      () => controller.removeFromQueue(start + index),
                      icon: Icons.remove_circle_outline,
                    ),
                  ],
                  trailing: [
                    IconButton(
                      tooltip: 'Remove from the queue',
                      icon: const Icon(Icons.close),
                      onPressed: () =>
                          controller.removeFromQueue(start + index),
                    ),
                    DragHandle(index: at),
                  ],
                ),
              ),
            );
            return row;
          },
        ),
        // A played song carried out of the deck, as the row it is to be.
        DeckCarryLayer(
          pull: _pull,
          row: (item) => _QueueTile(
            item: item,
            trailing: [
              IconButton(icon: const Icon(Icons.close), onPressed: () {}),
              const Padding(
                padding: EdgeInsets.all(8),
                child: Icon(Icons.drag_handle),
              ),
            ],
          ),
        ),
        // With so many played songs out that what plays is off the
        // foot of the list, a way back to it.
        ValueListenableBuilder<bool>(
          valueListenable: _pull.nowBelow,
          builder: (context, below, _) => below
              ? Positioned(
                  left: 0,
                  right: 0,
                  bottom: Space.md,
                  child: Center(
                    child: FilledButton.tonalIcon(
                      onPressed: _pull.gather,
                      icon: const Icon(Icons.arrow_downward, size: 18),
                      label: const Text('Now playing'),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
    // Something dragged in from a page goes in where it is let go, the rows
    // parting for it as they do for a played song carried out of the deck;
    // held near the list's top or foot, the list scrolls.
    return DragTarget<Playable>(
      onWillAcceptWithDetails: (details) => !details.data.current,
      onMove: (details) => _dragOver(details.offset, start),
      onLeave: (_) => _dragLeft(),
      onAcceptWithDetails: (details) => _dropped(details.data),
      builder: (context, _, _) =>
          DragEdgeScroll(controller: _scroll, builder: (context, _) => stack),
    );
  }
}

/// The line where what a station added begins, among the rows of what is
/// next, at [index] in the queue: it moves down with the rows under it as
/// they part for a song to go in before it.
class _PartsWith extends StatelessWidget {
  const _PartsWith({
    super.key,
    required this.pull,
    required this.index,
    required this.child,
  });

  final DeckPull pull;
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<DeckCarry?>(
    valueListenable: pull.carrying,
    child: child,
    builder: (context, carry, child) {
      final to = carry?.to;
      return TweenAnimationBuilder<double>(
        tween: Tween(end: to != null && index >= to ? carry!.room : 0),
        duration: pull.snap || Motion.reduced(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        child: child,
        builder: (context, by, child) =>
            Transform.translate(offset: Offset(0, by), child: child),
      );
    },
  );
}

class _QueueTile extends ConsumerWidget {
  const _QueueTile({
    required this.item,
    this.onTap,
    this.trailing = const [],
    this.menu,
  });

  final QueueItem item;
  final VoidCallback? onTap;
  final List<Widget> trailing;

  /// Its menu, for a right click or a long press on the row.
  final MenuEntries? menu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Without the server, one that needs it waits, grayed as on its album's
    // page, and is passed over; this device's own playback only.
    final waits =
        ref.watch(playbackProvider.select((state) => state.remote == null)) &&
        !ref.watch(onlineProvider) &&
        !ref.watch(
          audioOnDeviceProvider.select((audio) => audio.has(item.track.id)),
        );
    return TrackRow(
      enabled: !waits,
      availability: waits ? Availability.notDownloaded : null,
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
          // Set large, as in a wide window's player, a row is its cover
          // and names until it is pointed at.
          : SetLarge.of(context) > 1
          ? RevealOnRowHover(
              child: Row(mainAxisSize: MainAxisSize.min, children: trailing),
            )
          : Row(mainAxisSize: MainAxisSize.min, children: trailing),
      contextMenu: menu,
      onTap: onTap,
    );
  }
}
