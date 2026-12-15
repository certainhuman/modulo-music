import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/year/year.dart';
import 'package:modulo/features/year/year_cards.dart';
import 'package:modulo/features/year/year_pieces.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/adaptive_shell.dart' show desktopBreakpoint;
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/tokens.dart';

/// Opens the look back at [year] over everything else, as the full player
/// opens: a story of cards, one at a time. What is playing plays on.
Future<void> showYearStory(BuildContext context, int year) =>
    Navigator.of(context).push(YearStoryRoute(year));

/// The story over the whole window. On a phone it comes up from the foot
/// of the screen; in a wide window, or with as little as can be to move,
/// it fades in.
class YearStoryRoute extends PageRoute<void> {
  YearStoryRoute(this.year) : super(fullscreenDialog: true);

  final int year;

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
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => YearStory(year: year);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final size = MediaQuery.sizeOf(context);
    if (Motion.reduced(context) || YearStory.wideIn(size)) {
      return FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Motion.enter),
        child: child,
      );
    }
    return SlideTransition(
      position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(
        CurvedAnimation(
          parent: animation,
          curve: Motion.enter,
          reverseCurve: Motion.leave.flipped,
        ),
      ),
      child: child,
    );
  }
}

/// A year looked back at: its cards one at a time, each over a backdrop of
/// its own, with ticks along the top for how far along it is.
///
/// On a phone a tap on the right two thirds goes on and one on the left
/// third goes back; a finger held down stops it. In a wide window the
/// arrow keys and the round buttons at the sides do the same, Space stops
/// it and sets it going, and Esc leaves. Left alone, each card gives way
/// to the next after [cardFor], unless as little as can be is to move.
class YearStory extends ConsumerStatefulWidget {
  const YearStory({super.key, required this.year});

  final int year;

  /// How long a card stays before the next comes by itself.
  static const cardFor = Duration(seconds: 8);

  /// Whether a window this size has the cards in two parts side by side,
  /// rather than as a phone holds them.
  static bool wideIn(Size size) =>
      size.width >= 700 && size.width >= size.height * 1.15;

  @override
  ConsumerState<YearStory> createState() => _YearStoryState();
}

class _YearStoryState extends ConsumerState<YearStory> {
  /// The year as it was last told: it goes on being told while it is asked
  /// for again, and if the server can no longer be reached.
  YearSummary? _year;

  @override
  void initState() {
    super.initState();
    // Opened is seen: Home's row for it gives way to a shortcut.
    final container = ProviderScope.containerOf(context, listen: false);
    unawaited(_seen(container));
  }

  Future<void> _seen(ProviderContainer container) async {
    try {
      await container
          .read(serverApiProvider)
          .markYearSeen(
            widget.year,
            utcOffset: container.read(clockProvider)().timeZoneOffset,
          );
    } on ServerException {
      // Still to be seen, the next time it is opened.
      return;
    }
    container.invalidate(yearsProvider);
  }

  void _close() => Navigator.of(context).maybePop();

  @override
  Widget build(BuildContext context) {
    final summary = ref.watch(yearProvider(widget.year));
    final year = _year = summary.value ?? _year;
    return Scaffold(
      backgroundColor: yearNight,
      body: switch (summary) {
        _ when year != null => _Told(year: year, onClose: _close),
        AsyncLoading() => _Waiting(onClose: _close, child: null),
        _ => _Waiting(
          onClose: _close,
          child: Text(
            "This year can't be shown right now.",
            textAlign: TextAlign.center,
            style: YearType.body(),
          ),
        ),
      },
    );
  }
}

/// The story before there is anything to tell, or with nothing to tell.
class _Waiting extends StatelessWidget {
  const _Waiting({required this.onClose, required this.child});

  final VoidCallback onClose;

  /// What is said in place of the cards; `null` while they are fetched.
  final Widget? child;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
    child: Focus(
      autofocus: true,
      child: Stack(
        fit: StackFit.expand,
        children: [
          YearBackdrop(
            light: YearCard.opening.light,
            deep: YearCard.opening.deep,
          ),
          Center(
            child: Padding(
              padding: const EdgeInsets.all(Space.xl),
              child:
                  child ?? const CircularProgressIndicator(color: Colors.white),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 6, top: 28),
                child: _CloseButton(onPressed: onClose),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _CloseButton extends StatelessWidget {
  const _CloseButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Close the look back',
    iconSize: 30,
    color: Colors.white,
    icon: const Icon(Icons.expand_more),
    onPressed: onPressed,
  );
}

class _Told extends ConsumerStatefulWidget {
  const _Told({required this.year, required this.onClose});

  final YearSummary year;
  final VoidCallback onClose;

  @override
  ConsumerState<_Told> createState() => _ToldState();
}

class _ToldState extends ConsumerState<_Told>
    with SingleTickerProviderStateMixin {
  /// How far through the card on screen its time is.
  late final _along = AnimationController(
    vsync: this,
    duration: YearStory.cardFor,
    // Eight seconds whatever the system says of animations: with as little
    // as can be to move, it is not run at all.
    animationBehavior: AnimationBehavior.preserve,
  )..addStatusListener(_ended);
  final _focus = FocusNode(debugLabel: 'the year story');

  int _index = 0;

  /// A finger is down on it.
  bool _held = false;

  /// Stopped with Space.
  bool _stopped = false;

  List<YearCard> get _cards => yearCards(widget.year);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  @override
  void didUpdateWidget(_Told old) {
    super.didUpdateWidget(old);
    // Asked for again, it may have a card fewer.
    _index = _index.clamp(0, _cards.length - 1);
  }

  @override
  void dispose() {
    _along.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Sets the card's time going, or stops it, as things now stand.
  void _run() {
    final moving = !_held && !_stopped && !Motion.reduced(context);
    if (!moving) {
      _along.stop();
    } else if (!_along.isAnimating && _along.value < 1) {
      _along.forward();
    }
  }

  void _ended(AnimationStatus status) {
    // The last card stays.
    if (status == AnimationStatus.completed && _index < _cards.length - 1) {
      _go(_index + 1);
    }
  }

  void _go(int index) {
    if (index < 0 || index >= _cards.length || index == _index) return;
    setState(() => _index = index);
    _along.value = 0;
    _run();
  }

  void _hold(bool held) {
    if (_held == held) return;
    _held = held;
    _run();
  }

  void _toggle() {
    setState(() => _stopped = !_stopped);
    _run();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight) {
      _go(_index + 1);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _go(_index - 1);
    } else if (key == LogicalKeyboardKey.space) {
      if (event is! KeyRepeatEvent) _toggle();
    } else if (key == LogicalKeyboardKey.escape) {
      if (event is! KeyRepeatEvent) widget.onClose();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final cards = _cards;
    final card = cards[_index];
    final reduced = Motion.reduced(context);
    final media = MediaQuery.of(context);
    final offset = ref.watch(clockProvider)().timeZoneOffset;
    // Its own title bar, in a wide window, has the window's buttons over
    // its corners, and is what the window is moved by.
    final ownFrame =
        media.size.width >= desktopBreakpoint &&
        ref.watch(windowChromeProvider) != null &&
        !ref.watch(windowStateProvider.select((window) => window.fullscreen));
    final endButtons = ref.watch(windowButtonsProvider).appEnd.length;
    final startButtons = ref.watch(startButtonsWidthProvider);
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _key,
      child: LayoutBuilder(
        builder: (context, box) {
          final window = box.biggest;
          final wide = YearStory.wideIn(window);
          // Drawn at one size and made to fit, as a picture is: a phone's
          // is 390 by at least 780, a wide window's 1280 by at least 800.
          final design = wide ? const Size(1280, 800) : const Size(390, 780);
          final by = math.min(
            window.width / design.width,
            window.height / design.height,
          );
          final canvas = window / by;
          final inset = EdgeInsets.fromLTRB(
            media.padding.left / by,
            media.padding.top / by,
            media.padding.right / by,
            media.padding.bottom / by,
          );
          final buttons = wide && ownFrame && endButtons > 0
              ? (SeamlessButtons.widthOf(endButtons) +
                        SeamlessButtons.inset(player: false) +
                        Space.lg) /
                    by
              : 0.0;
          // And at the start, on macOS the system's.
          final startRoom = wide && ownFrame
              ? StartButtons.reach(startButtons) / by
              : 0.0;
          // The whole of the window, whatever it is given to be in.
          return SizedBox.fromSize(
            size: window,
            child: FittedBox(
              fit: BoxFit.fill,
              child: SizedBox.fromSize(
                size: canvas,
                child: MediaQuery(
                  // Pictures are asked for at the size they come out.
                  data: media.copyWith(
                    devicePixelRatio: media.devicePixelRatio * by,
                    textScaler: TextScaler.noScaling,
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        // Told of, and moved through, by the ticks.
                        excludeFromSemantics: true,
                        onTapDown: (_) => _hold(true),
                        onTapCancel: () => _hold(false),
                        onTapUp: (details) {
                          _hold(false);
                          _go(
                            details.localPosition.dx < canvas.width / 3
                                ? _index - 1
                                : _index + 1,
                          );
                        },
                        onLongPressStart: (_) => _hold(true),
                        onLongPressEnd: (_) => _hold(false),
                        onLongPressCancel: () => _hold(false),
                        child: AnimatedSwitcher(
                          duration: reduced ? Duration.zero : Motion.page,
                          layoutBuilder: (current, previous) => Stack(
                            fit: StackFit.expand,
                            children: [...previous, ?current],
                          ),
                          child: YearCardView(
                            key: ValueKey(card),
                            card: card,
                            year: widget.year,
                            canvas: canvas,
                            wide: wide,
                            inset: inset,
                            offset: offset,
                            onStart: () => _go(_index + 1),
                            onLeave: widget.onClose,
                          ),
                        ),
                      ),
                      if (wide && ownFrame)
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          height: 56 / by,
                          child: const WindowDragArea(child: SizedBox.expand()),
                        ),
                      Positioned(
                        left: (wide ? 24 : 14) + inset.left + startRoom,
                        right: (wide ? 24 : 14) + inset.right + buttons,
                        top: (wide ? 18 : 14) + inset.top,
                        child: _Ticks(
                          count: cards.length,
                          index: _index,
                          along: reduced ? null : _along,
                          gap: wide ? 6 : 4,
                          onGo: _go,
                        ),
                      ),
                      Positioned(
                        left: (wide ? 20 : 6) + inset.left + startRoom,
                        top: (wide ? 34 : 28) + inset.top,
                        child: _CloseButton(onPressed: widget.onClose),
                      ),
                      if (wide) ...[
                        if (_index > 0)
                          Positioned(
                            left: 24 + inset.left,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: _ArrowButton(
                                tooltip: 'Previous',
                                icon: Icons.chevron_left,
                                onPressed: () => _go(_index - 1),
                              ),
                            ),
                          ),
                        if (_index < cards.length - 1)
                          Positioned(
                            right: 24 + inset.right,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: _ArrowButton(
                                tooltip: 'Next',
                                icon: Icons.chevron_right,
                                onPressed: () => _go(_index + 1),
                              ),
                            ),
                          ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 22 + inset.bottom,
                          child: IgnorePointer(
                            child: Text(
                              reduced
                                  ? '← → or click to move · Esc leaves'
                                  : _stopped
                                  ? '← → or click to move · Space goes on · '
                                        'Esc leaves'
                                  : '← → or click to move · Space stops · '
                                        'Esc leaves',
                              textAlign: TextAlign.center,
                              style: YearType.of(
                                12,
                                16,
                                FontWeight.w600,
                                alpha: .62,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// A tick for each card along the top: full for those gone by, filling as
/// the one on screen has its time, empty for those to come. To a screen
/// reader, which card of how many this is, and the way to the others.
class _Ticks extends StatelessWidget {
  const _Ticks({
    required this.count,
    required this.index,
    required this.along,
    required this.gap,
    required this.onGo,
  });

  final int count;
  final int index;

  /// How far through its time the card on screen is; `null` where cards
  /// do not give way by themselves, and its tick is full.
  final Animation<double>? along;
  final double gap;
  final ValueChanged<int> onGo;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: 'Card',
    value: '${index + 1} of $count',
    increasedValue: index < count - 1 ? '${index + 2} of $count' : null,
    decreasedValue: index > 0 ? '$index of $count' : null,
    onIncrease: index < count - 1 ? () => onGo(index + 1) : null,
    onDecrease: index > 0 ? () => onGo(index - 1) : null,
    child: Row(
      children: [
        for (var tick = 0; tick < count; tick++) ...[
          if (tick > 0) SizedBox(width: gap),
          Expanded(
            child: ClipRRect(
              key: ValueKey('year-tick-$tick'),
              borderRadius: BorderRadius.circular(2),
              child: SizedBox(
                height: 3,
                child: ColoredBox(
                  color: const Color(0x47FFFFFF),
                  child: tick > index
                      ? null
                      : tick < index || along == null
                      ? const ColoredBox(color: Colors.white)
                      : AnimatedBuilder(
                          animation: along!,
                          builder: (context, _) => FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: along!.value,
                            child: const ColoredBox(color: Colors.white),
                          ),
                        ),
                ),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

/// A round button at the side of a wide window, to the card before or the
/// one after.
class _ArrowButton extends StatelessWidget {
  const _ArrowButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    iconSize: 24,
    constraints: const BoxConstraints.tightFor(width: 44, height: 44),
    padding: EdgeInsets.zero,
    style: const ButtonStyle(
      backgroundColor: WidgetStatePropertyAll(Color(0x47000000)),
      foregroundColor: WidgetStatePropertyAll(Colors.white),
    ),
    icon: Icon(icon),
  );
}
