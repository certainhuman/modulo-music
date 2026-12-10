import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind, clampDouble, lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/devices/devices_list.dart' show agoInWords;
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/set_large.dart';

/// What plays as a card, with what played stacked behind it as a deck:
/// the last three songs' edges over its top, each in its cover's color,
/// the rest counted.
///
/// The deck opens like an accordion, in one motion: every card slides from
/// its place in the stack to its place in a list, newest nearest what
/// plays. A tap opens it; so does pulling the list it heads down past its
/// top, what plays following the finger as the deck stretches (see
/// [DeckPull]). Open, a card tapped plays from there.
///
/// Held on a phone, the stack lifts so that each card shows its name and
/// when it played; let go on one, and it plays from there.
///
/// Where a mouse points rather than a finger holds, the deck is [spread]:
/// nothing opens or closes. Every played song is a card over what plays,
/// each showing its name and when it played, and they are part of the
/// list: it rests with the last three showing (see [restOffset] and
/// [DeckScrollController]), and scrolled up, a wheel's turn at a time as
/// anything is scrolled, the ones before them come into view. A card is
/// clicked to play from it, and nothing moves for being pointed at.
///
/// A played song is carried out of the deck to play again: dragged with a
/// mouse, by its handle in the open deck, or slid down out of the held
/// stack. Carried, it is a row of what is next (see [DeckCarryLayer]),
/// which the rows there part for as they do for one of their own (see
/// [UpNextSlot]); let go, it settles into the room made for it and the
/// deck closes over where it was.
class QueueDeck extends ConsumerStatefulWidget {
  const QueueDeck({
    super.key,
    this.leaving,
    this.pull,
    this.viewport,
    this.spread = false,
    this.front = true,
  });

  /// Whether what plays is the deck's front card. Not where it is set
  /// large beside the list already: there the played songs stand alone,
  /// the last of them whole, over whatever heads what is next.
  final bool front;

  /// For a mouse: every played song is a card over what plays, showing
  /// its name and when it played without being held, and each is clicked,
  /// dragged and has its menu as a row would. They are scrolled to, and
  /// nothing opens.
  final bool spread;

  /// How far down a list a [spread] deck heads rests, with [played] songs
  /// behind what plays: the last three of them showing over it, and an
  /// edge of the one before, to say there are more above.
  static double restOffset(
    BuildContext context, {
    required int played,
    bool front = true,
  }) {
    final shown = math.min(played, _QueueDeckState._spreadShown);
    if (shown <= _QueueDeckState._shown) return 0;
    final large = SetLarge.of(context);
    final strip = 2 * _edgeFor(MediaQuery.textScalerOf(context));
    return (front ? Space.sm : 0) +
        (played > shown ? _QueueDeckState._earlier : 0) +
        _QueueDeckState._spreadRoom * large +
        (shown - _QueueDeckState._shown) * strip -
        _QueueDeckState._peek;
  }

  /// How much of a stacked card shows over the next, at rest.
  static double _edgeFor(TextScaler scaler) =>
      math.max(20.0, scaler.scale(14) + 6);

  /// Puts the player away, for a menu's entry that goes to another page.
  final VoidCallback? leaving;

  /// The list it heads, pulled down past its top, opens it; and dragged
  /// back up, closes it.
  final DeckPull? pull;

  /// How tall that list's viewport is: opened, the deck shows as many
  /// played songs as leave what plays on screen, until more are asked for.
  final double? viewport;

  @override
  ConsumerState<QueueDeck> createState() => _QueueDeckState();
}

typedef _Played = ({int index, QueueItem item});

/// Joins a [QueueDeck] to the list it heads: with [DeckPullPhysics] on
/// that list, a finger dragging at its top opens or closes the deck rather
/// than scrolling, what plays following the finger.
class DeckPull {
  _QueueDeckState? _deck;

  /// Whether a drag has hold of the deck.
  bool get pulling => _deck?._from != null;

  /// Gives the deck [offset] of a drag at the list's top, down for more
  /// than nothing, and says how much of it is left over: all of it where
  /// the deck has nowhere further to go that way.
  double take(double offset) => _deck?._take(offset) ?? offset;

  /// The finger is let go at [velocity], as a scroll counts it: up for
  /// more than nothing. Whether the deck was part way, and settles.
  bool release(double velocity) => _deck?._release(velocity) ?? false;

  /// The list was scrolled down some other way than by a finger on it, as
  /// by a mouse's wheel: the deck closes.
  void scrolledDown() => _deck?._scrolledDown();

  /// A played song picked up out of the deck: where it would go among what
  /// is next, for the rows there to part around it.
  final carrying = ValueNotifier<DeckCarry?>(null);

  /// The same song as it is drawn, a row of what is next wherever it has
  /// got to.
  final carried = ValueNotifier<DeckCarried?>(null);

  /// The rows take their places at once rather than gliding to them, as
  /// what was carried becomes one of them.
  bool snap = false;

  /// Room to leave over the rows of what is next, closing as a song that
  /// was the first of them rises to be what plays.
  final gap = ValueNotifier<double>(0);

  final _slots = <_UpNextSlotState>{};
  _UpNextEndState? _end;
  _DeckCarryLayerState? _layer;

  /// Whether there is anywhere to draw what is carried.
  bool get _carries => _layer != null;

  /// How tall a row of what is next is.
  double get _rowHeight {
    for (final slot in _slots) {
      if (slot._rect case final rect?) return rect.height;
    }
    return _layer?._rowHeight ?? 64;
  }

  /// The row of what is next that something centered at [y] is over, as
  /// the rows are with none of them parted: carried there, it goes in
  /// before that row. Over none, before the first or after the last; and
  /// `null` with no rows at all.
  int? _placeAt(double y) {
    int? first;
    int? last;
    double? top;
    double? bottom;
    for (final slot in _slots) {
      final rect = slot._rect;
      if (rect == null) continue;
      final index = slot.widget.index;
      if (y >= rect.top && y < rect.bottom) return index;
      if (top == null || rect.top < top) {
        top = rect.top;
        first = index;
      }
      if (bottom == null || rect.bottom > bottom) {
        bottom = rect.bottom;
        last = index;
      }
    }
    if (top == null) return null;
    return y < top ? first : last! + 1;
  }

  /// The middle of where a row of [height] put in at [to] comes to rest:
  /// where the row there is now, or the end of the list. `null` where that
  /// is not on screen.
  Offset? _restOf(int to, double height) {
    for (final slot in _slots) {
      if (slot.widget.index != to) continue;
      if (slot._rect case final rect?) {
        return Offset(rect.center.dx, rect.top + height / 2);
      }
    }
    if (_end?._rect case final rect?) {
      return Offset(rect.center.dx, rect.top + height / 2);
    }
    return null;
  }
}

/// A played song picked up out of the deck: the place in the queue it
/// would go [to], counted as the queue is before it is taken out, `null`
/// over nowhere it can go; and how much [room] it needs there.
@immutable
class DeckCarry {
  const DeckCarry({this.to, required this.room});

  final int? to;
  final double room;

  @override
  bool operator ==(Object other) =>
      other is DeckCarry && other.to == to && other.room == room;

  @override
  int get hashCode => Object.hash(to, room);
}

/// A song carried out of the deck, as it is drawn: its middle [at] a point
/// on the screen, how far it has [come] out of the card it was, and how
/// far it is [lifted] off the list.
@immutable
class DeckCarried {
  const DeckCarried({
    required this.item,
    required this.at,
    required this.come,
    required this.lifted,
  });

  final QueueItem item;
  final Offset at;
  final double come;
  final double lifted;
}

/// How long the rows of what is next take to part, or to close up.
const _parting = Duration(milliseconds: 180);

Rect? _rectOf(BuildContext context) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// A row of what is next, at [index] in the queue: a song carried out of
/// the deck goes in before the row it is over, which moves down with those
/// after it to make room, as rows do for one of their own dragged.
class UpNextSlot extends StatefulWidget {
  const UpNextSlot({
    super.key,
    required this.pull,
    required this.index,
    required this.child,
  });

  final DeckPull pull;
  final int index;
  final Widget child;

  @override
  State<UpNextSlot> createState() => _UpNextSlotState();
}

class _UpNextSlotState extends State<UpNextSlot> {
  @override
  void initState() {
    super.initState();
    widget.pull._slots.add(this);
  }

  @override
  void didUpdateWidget(UpNextSlot old) {
    super.didUpdateWidget(old);
    if (old.pull != widget.pull) {
      old.pull._slots.remove(this);
      widget.pull._slots.add(this);
    }
  }

  @override
  void dispose() {
    widget.pull._slots.remove(this);
    super.dispose();
  }

  /// Where it is on screen with nothing parted: what moves is inside it.
  Rect? get _rect => _rectOf(context);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<DeckCarry?>(
    valueListenable: widget.pull.carrying,
    child: widget.child,
    builder: (context, carry, child) {
      final to = carry?.to;
      final parted = to != null && widget.index >= to;
      return TweenAnimationBuilder<double>(
        tween: Tween(end: parted ? carry!.room : 0),
        duration: widget.pull.snap || Motion.reduced(context)
            ? Duration.zero
            : _parting,
        curve: Curves.easeOutCubic,
        child: child,
        builder: (context, by, child) =>
            Transform.translate(offset: Offset(0, by), child: child),
      );
    },
  );
}

/// The end of what is next: where a song carried past the last row goes,
/// with room for the rows parted over it to be scrolled to.
class UpNextEnd extends StatefulWidget {
  const UpNextEnd({super.key, required this.pull});

  final DeckPull pull;

  @override
  State<UpNextEnd> createState() => _UpNextEndState();
}

class _UpNextEndState extends State<UpNextEnd> {
  @override
  void initState() {
    super.initState();
    widget.pull._end = this;
  }

  @override
  void didUpdateWidget(UpNextEnd old) {
    super.didUpdateWidget(old);
    if (old.pull != widget.pull) {
      if (old.pull._end == this) old.pull._end = null;
      widget.pull._end = this;
    }
  }

  @override
  void dispose() {
    if (widget.pull._end == this) widget.pull._end = null;
    super.dispose();
  }

  Rect? get _rect => _rectOf(context);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<DeckCarry?>(
    valueListenable: widget.pull.carrying,
    builder: (context, carry, _) => TweenAnimationBuilder<double>(
      tween: Tween(end: carry?.to == null ? 0 : carry!.room),
      duration: widget.pull.snap || Motion.reduced(context)
          ? Duration.zero
          : _parting,
      curve: Curves.easeOutCubic,
      builder: (context, room, _) => SizedBox(height: room),
    ),
  );
}

/// Where a song carried out of the deck is drawn, over the list the deck
/// heads: as the row of what is next that [row] makes of it, lifted off
/// the list as one of those rows is when it is dragged. A child of the
/// stack that list is in.
class DeckCarryLayer extends StatefulWidget {
  const DeckCarryLayer({super.key, required this.pull, required this.row});

  final DeckPull pull;
  final Widget Function(QueueItem item) row;

  @override
  State<DeckCarryLayer> createState() => _DeckCarryLayerState();
}

class _DeckCarryLayerState extends State<DeckCarryLayer> {
  final _rowKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    widget.pull._layer = this;
  }

  @override
  void didUpdateWidget(DeckCarryLayer old) {
    super.didUpdateWidget(old);
    if (old.pull != widget.pull) {
      if (old.pull._layer == this) old.pull._layer = null;
      widget.pull._layer = this;
    }
  }

  @override
  void dispose() {
    if (widget.pull._layer == this) widget.pull._layer = null;
    super.dispose();
  }

  Rect? get _rect => _rectOf(context);

  double? get _rowHeight => switch (_rowKey.currentContext) {
    final context? => _rectOf(context)?.height,
    null => null,
  };

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: IgnorePointer(
      child: ExcludeSemantics(
        child: ValueListenableBuilder<DeckCarried?>(
          valueListenable: widget.pull.carried,
          builder: (context, carried, _) {
            final box = this.context.findRenderObject();
            if (carried == null || box is! RenderBox || !box.hasSize) {
              return const SizedBox.expand();
            }
            return Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: box.globalToLocal(carried.at).dy,
                  // Its middle there, however tall the row is.
                  child: FractionalTranslation(
                    translation: const Offset(0, -0.5),
                    child: Opacity(
                      opacity: carried.come.clamp(0.0, 1.0),
                      child: Material(
                        key: _rowKey,
                        elevation: 6 * carried.lifted.clamp(0.0, 1.0),
                        child: widget.row(carried.item),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

/// What scrolls a list headed by a spread [QueueDeck]: it starts at
/// [rest], no further than the list goes, and stays where it is as the
/// played songs over what plays come and go.
class DeckScrollController extends ScrollController {
  DeckScrollController({required double rest})
    : super(initialScrollOffset: rest, keepScrollOffset: false);

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _DeckScrollPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );
}

class _DeckScrollPosition extends ScrollPositionWithSingleContext {
  _DeckScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  /// Moved to keep its place, or not laid out yet: it is to be within the
  /// list once that is known, at once and with no springing back to it.
  bool _settles = true;

  /// What is over what plays grew by [by]: scrolled as much further, what
  /// is on screen stays where it is.
  void keepPlace(double by) {
    if (!hasPixels || by == 0) return;
    correctBy(by);
    _settles = true;
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (_settles && hasPixels) {
      _settles = false;
      final within = clampDouble(pixels, minScrollExtent, maxScrollExtent);
      if (within != pixels) {
        correctPixels(within);
        super.applyContentDimensions(minScrollExtent, maxScrollExtent);
        // Laid out for where it was: to be laid out again for where it is.
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

/// A list's scrolling with a [QueueDeck] at its head: dragged at its top,
/// it gives the drag to the deck, to open or to close, with nothing
/// stretching or glowing meanwhile.
class DeckPullPhysics extends ScrollPhysics {
  const DeckPullPhysics(this.pull, {super.parent});

  final DeckPull pull;

  @override
  DeckPullPhysics applyTo(ScrollPhysics? ancestor) =>
      DeckPullPhysics(pull, parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (position.pixels > position.minScrollExtent) {
      return super.applyPhysicsToUserOffset(position, offset);
    }
    final left = pull.take(offset);
    if (left == 0) return 0;
    return super.applyPhysicsToUserOffset(position, left);
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    // Let go part way, the deck settles, and the list stays where it is.
    if (pull.pulling && pull.release(velocity)) {
      return super.createBallisticSimulation(position, 0);
    }
    return super.createBallisticSimulation(position, velocity);
  }
}

class _QueueDeckState extends ConsumerState<QueueDeck>
    with TickerProviderStateMixin {
  /// How far open the deck is: 0 stacked, 1 a list.
  late final _fan = AnimationController(vsync: this);

  /// How far the stack is lifted: held on a phone, or pointed at.
  late final _lift = AnimationController(
    vsync: this,
    duration: Motion.hover + Motion.hover,
  );

  /// A song going between what plays and the stack: 0 as things were, 1
  /// settled. [_shiftWay] is 1 where what played has gone behind, -1 where
  /// one came forward; [_shiftGhost] is the song that was playing, where it
  /// only went one place; [_edgesWere] how many edges showed before.
  late final _shift = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
    value: 1,
  )..addListener(_shifted);
  int _shiftWay = 0;
  QueueItem? _shiftGhost;
  int _edgesWere = 0;

  /// What is picked up out of the deck: where the pointer has it, the
  /// middle of the card it was, and the place in the queue it would go.
  /// [_nowFoot] is the foot of what plays, under which it can be let go.
  _Played? _carried;
  Offset _carryAt = Offset.zero;
  Offset _carryFrom = Offset.zero;
  int? _carryPlace;
  double _nowFoot = 0;

  /// How far what is carried has come out of the card it was: 1 a row
  /// under the pointer. Let go over nowhere, it goes back the way it came.
  late final _rise = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
  )..addListener(_carryDrawn);
  bool _returning = false;

  /// Let go over a place among what is next, how far it has gone from
  /// where it was held into that place.
  late final _land = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  )..addListener(_carryDrawn);
  Offset? _landFrom;
  Offset? _landTo;

  /// Scrolls the list while what is carried is held at an end of it.
  EdgeDraggingAutoScroller? _scroller;

  /// The deck closing over where a card was carried out of it: 1 with its
  /// place still there. [_holeAt] is where in the queue it was;
  /// [_holeShrank] whether the deck is a card shorter for it, rather than
  /// showing one earlier; [_holeEdgesWere] how many edges showed.
  late final _hole = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  int _holeAt = 0;
  bool _holeShrank = true;
  int _holeEdgesWere = 0;

  /// How many played songs are drawn, and how many more there are.
  int _count = 0;
  int _hidden = 0;

  /// How far open it was as a drag took hold of it; `null` with none.
  double? _from;

  /// Dragged far enough that letting go carries on the way it was going.
  bool _far = false;

  /// The card under the finger while the stack is held, by its place among
  /// those shown; and whether it is held.
  int? _over;
  bool _held = false;

  /// Spread: how far down the deck what plays is, as it was last laid
  /// out. Where that changes, the list is scrolled by as much, so that
  /// what is on screen stays where it is while the played songs over it
  /// come and go.
  double? _aboveWas;

  /// Spread: how many played songs are drawn until more are asked for,
  /// how much room is over them, and how much of the fourth back shows at
  /// the top of the list as it rests.
  static const _spreadShown = 60;
  static const _spreadRoom = 8.0;
  static const _peek = 10.0;

  /// How many more played songs are drawn than fit with what plays on
  /// screen: asked for, a lot at a time.
  int _extra = 0;
  static const _step = 30;

  /// Whether the open deck fits on screen with what plays. Taller, a drag
  /// up scrolls through it rather than closing it.
  bool _fits = true;

  /// How far what plays travels from stacked to open, which a pull covers
  /// with the finger; and whether there is anything to open.
  double _span = 1;
  bool _takes = false;

  /// Room over the stack for its count, and the height of the heading over
  /// the open deck.
  static const _top = 8.0;

  static const _heading = 44.0;
  static const _earlier = 36.0;

  /// How many played songs show as edges.
  static const _shown = 3;

  /// How far a pull must go for letting go to open the deck.
  static const _commit = 56.0;

  static final _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 320,
  );

  @override
  void initState() {
    super.initState();
    widget.pull?._deck = this;
  }

  @override
  void didUpdateWidget(QueueDeck old) {
    super.didUpdateWidget(old);
    if (old.pull != widget.pull) {
      if (old.pull?._deck == this) old.pull?._deck = null;
      widget.pull?._deck = this;
    }
  }

  @override
  void dispose() {
    final pull = widget.pull;
    if (pull?._deck == this) pull?._deck = null;
    _scroller?.stopAutoScroll();
    if (_carried != null && pull != null) {
      // Not while the tree is being taken down.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        pull.carrying.value = null;
        pull.carried.value = null;
      });
    }
    _fan.dispose();
    _lift.dispose();
    _shift.dispose();
    _rise.dispose();
    _land.dispose();
    _hole.dispose();
    super.dispose();
  }

  /// How much of the place a card was carried out of is still there.
  double get _holeToGo =>
      _hole.value == 0 ? 0 : 1 - Curves.easeOutCubic.transform(1 - _hole.value);

  /// How far a shift still has to go, eased: 1 as things were, 0 settled.
  double get _toGo =>
      _shiftWay == 0 ? 0 : 1 - Curves.easeOutCubic.transform(_shift.value);

  void _shifted() {
    if (_shift.isCompleted) _shiftWay = 0;
    // The rows of what is next close up over the one that left them.
    widget.pull?.gap.value = _shiftWay == 1 ? _toGo * 64 : 0;
  }

  /// What plays changed: where the song that was playing is still in the
  /// queue, it is seen going behind, or the one that plays coming forward.
  void _changed(PlaybackState? before, PlaybackState after) {
    final was = before?.current;
    final now = after.current;
    if (before == null || was == null || now == null || identical(was, now)) {
      return;
    }
    final at = after.queue.indexWhere((item) => identical(item, was));
    if (at < 0 || !mounted || Motion.reduced(context)) return;
    _shiftWay = at < after.index ? 1 : -1;
    _shiftGhost = (after.index - at).abs() == 1 ? was : null;
    _edgesWere = math.min(before.index, _shown);
    _shift.forward(from: 0);
  }

  // --- Carrying a played song out, to let go among what is next -----------

  /// Picks [entry] up, the pointer [at] a point on the screen, out of the
  /// card that is [from] there.
  void _carry(_Played entry, Offset at, Rect from) {
    final pull = widget.pull;
    // One at a time: not while the last is still going where it was let go.
    if (pull == null || !pull._carries || _carried != null) return;
    HapticFeedback.selectionClick();
    setState(() => _carried = entry);
    _carryAt = at;
    _carryFrom = from.center;
    _carryPlace = null;
    _returning = false;
    _landFrom = _landTo = null;
    _scroller = EdgeDraggingAutoScroller(
      Scrollable.of(context),
      onScrollViewScrolled: () => _carryTo(_carryAt),
      velocityScalar: 50,
    );
    if (Motion.reduced(context)) {
      _rise.value = 1;
    } else {
      _rise.forward(from: 0);
    }
    _carryTo(at);
  }

  /// The middle of the row it is carried as, with the pointer where it is:
  /// across the list, and no further up or down than the list goes.
  Offset _carryWhere() {
    final pull = widget.pull;
    final layer = pull?._layer?._rect;
    if (pull == null || layer == null) return _carryAt;
    final half = pull._rowHeight / 2;
    final top = layer.top + half;
    return Offset(
      layer.center.dx,
      _carryAt.dy.clamp(top, math.max(top, layer.bottom - half)),
    );
  }

  void _carryTo(Offset at) {
    final pull = widget.pull;
    if (!mounted ||
        pull == null ||
        _carried == null ||
        _landTo != null ||
        _returning) {
      return;
    }
    _carryAt = at;
    final where = _carryWhere();
    // Only under what plays: over the deck it goes nowhere.
    final box = context.findRenderObject();
    final foot = box is RenderBox && box.attached
        ? box.localToGlobal(Offset(0, _nowFoot)).dy
        : double.infinity;
    final room = pull._rowHeight;
    // Nor well off to the side of the list, as a mouse can take it.
    final layer = pull._layer?._rect;
    final aside =
        layer != null && (at.dx < layer.left - 80 || at.dx > layer.right + 80);
    // By where the pointer is, which may be past where the row can be
    // drawn: under the last of the list, it goes after the last.
    final under = math.max(where.dy, at.dy);
    _carryPlace = where.dy > foot && !aside
        ? pull._placeAt(under) ?? ref.read(playbackProvider).queue.length
        : null;
    pull.carrying.value = DeckCarry(to: _carryPlace, room: room);
    _carryDrawn();
    // Held at an end of the list, the list scrolls under it: once it is
    // under what plays, not while it is still among the played songs,
    // which are at the list's top.
    if (where.dy > foot) {
      _scroller?.startAutoScrollIfNecessary(
        Rect.fromCenter(center: at, width: 1, height: room),
      );
    } else {
      _scroller?.stopAutoScroll();
    }
  }

  /// Says where what is carried is to be drawn.
  void _carryDrawn() {
    final pull = widget.pull;
    final entry = _carried;
    if (pull == null || entry == null) return;
    final rise = Curves.easeOutCubic.transform(_rise.value);
    final Offset at;
    var lifted = rise;
    if (_landTo case final to?) {
      final land = Curves.easeOutCubic.transform(_land.value);
      at = Offset.lerp(_landFrom, to, land)!;
      // Down onto the list as it gets there.
      lifted = 1 - land;
    } else {
      at = Offset.lerp(_carryFrom, _carryWhere(), rise)!;
    }
    pull.carried.value = DeckCarried(
      item: entry.item,
      at: at,
      come: _landTo != null ? 1 : rise * 1.5,
      lifted: lifted,
    );
  }

  /// Lets go of what is carried: into the queue where it is over a place
  /// in it, and otherwise back where it was.
  void _drop({bool cancel = false}) {
    final pull = widget.pull;
    if (pull == null || _carried == null || _landTo != null || _returning) {
      return;
    }
    _scroller?.stopAutoScroll();
    // Where it is now, should the queue have moved under it.
    if (!cancel) _carryTo(_carryAt);
    final to = cancel ? null : _carryPlace;
    final reduced = Motion.reduced(context);
    if (to == null) {
      // The rows close up, and it goes back into the card it was.
      pull.carrying.value = null;
      _returning = true;
      if (reduced || _rise.value == 0) {
        _carryOver();
      } else {
        _rise.reverse().whenCompleteOrCancel(() {
          if (mounted && _returning) _carryOver();
        });
      }
      return;
    }
    HapticFeedback.selectionClick();
    final from = Offset.lerp(
      _carryFrom,
      _carryWhere(),
      Curves.easeOutCubic.transform(_rise.value),
    )!;
    _landFrom = from;
    // No further than the list goes, where its place is part off it.
    final rest = pull._restOf(to, pull._rowHeight);
    final layer = pull._layer?._rect;
    final half = pull._rowHeight / 2;
    _landTo = rest == null || layer == null
        ? from
        : Offset(
            rest.dx,
            rest.dy.clamp(
              layer.top + half,
              math.max(layer.top + half, layer.bottom - half),
            ),
          );
    if (reduced) {
      _landed();
    } else {
      _land.forward(from: 0).whenCompleteOrCancel(() {
        if (mounted && _landTo != null) _landed();
      });
    }
  }

  /// Back in the card it was: nothing is carried.
  void _carryOver() {
    _returning = false;
    widget.pull?.carrying.value = null;
    widget.pull?.carried.value = null;
    if (!mounted) return;
    setState(() => _carried = null);
    _carryEnded();
  }

  /// With nothing carried any longer, the stack it came out of is let
  /// down, unless it is held still or pointed at.
  void _carryEnded() {
    if (_held) return;
    _liftTo(false);
    if (_over != null) setState(() => _over = null);
  }

  void _liftTo(bool up) {
    if (widget.spread) return;
    if (Motion.reduced(context)) {
      _lift.value = up ? 1 : 0;
    } else if (up) {
      _lift.forward();
    } else {
      _lift.reverse();
    }
  }

  /// In its place among what is next: it is put there in the queue, a row
  /// like the others where it was drawn, and the deck closes over where it
  /// came from.
  void _landed() {
    final pull = widget.pull;
    final entry = _carried;
    final to = _carryPlace;
    _landFrom = _landTo = null;
    if (pull == null || entry == null || to == null) {
      _carryOver();
      return;
    }
    // The rows are where they are to be already: none of them glides.
    pull.snap = true;
    pull.carrying.value = null;
    pull.carried.value = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => pull.snap = false);
    _holeAt = entry.index;
    _holeShrank = _hidden == 0;
    _holeEdgesWere = math.min(_count, _shown);
    setState(() => _carried = null);
    _carryEnded();
    if (!Motion.reduced(context)) _hole.reverse(from: 1);
    // The last of them gone, there is no deck to be open.
    if (_count == 1 && _hidden == 0 && !widget.spread) _settle(false);
    // Counted as the queue is with it taken out: it is from before there.
    ref.read(playbackProvider.notifier).moveInQueue(entry.index, to - 1);
  }

  bool get _open => _fan.value > 0.999;
  bool get _stacked => _fan.value < 0.001;

  /// Opens the deck, or gathers it, from wherever it is, carrying on at
  /// [velocity] where a finger let it go.
  void _settle(bool open, {double velocity = 0}) {
    final target = open ? 1.0 : 0.0;
    _from = null;
    _far = false;
    if (!mounted) return;
    if (Motion.reduced(context)) {
      _fan.value = target;
      return;
    }
    _fan
        .animateWith(SpringSimulation(_spring, _fan.value, target, velocity))
        .then((_) => _fan.value = target);
  }

  double _take(double offset) {
    if (!_takes) return offset;
    final double used;
    if (offset > 0) {
      if (_open) return offset;
      used = math.min(offset, (1 - _fan.value) * _span);
    } else {
      if (_stacked) return offset;
      // Taller than the screen, it is scrolled through; a drag that has
      // hold of it already carries on.
      if (_from == null && !_fits) return offset;
      used = math.max(offset, -_fan.value * _span);
    }
    if (_from == null) {
      _fan.stop();
      _from = _fan.value;
    }
    _fan.value += used / _span;
    // A tick as it goes far enough to carry on when let go.
    final far = ((_fan.value - _from!) * _span).abs() >= _commit;
    if (far && !_far) HapticFeedback.selectionClick();
    _far = far;
    return offset - used;
  }

  bool _release(double velocity) {
    final from = _from;
    if (from == null) return false;
    _from = null;
    if (_open || _stacked) {
      _settle(_open);
      return false;
    }
    // Flung, it goes the way it was flung; far enough, the way it was
    // going; otherwise back to where it was.
    final bool open;
    if (velocity.abs() > 350) {
      open = velocity < 0;
    } else if (_far) {
      open = _fan.value > from;
    } else {
      open = from > 0.5;
    }
    _settle(open, velocity: -velocity / _span);
    return true;
  }

  void _scrolledDown() {
    // Spread, a list is only scrolled. Nor as it scrolls under a card
    // carried out of it.
    if (widget.spread || _carried != null) return;
    if (_open && _fits && _from == null) _settle(false);
  }

  void _play(int index) {
    if (!widget.spread) {
      setState(() => _over = null);
      _lift.value = 0;
      _settle(false);
    }
    ref.read(playbackProvider.notifier).jumpTo(index);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(playbackProvider, _changed);
    final playback = ref.watch(playbackProvider);
    final current = playback.current;
    if (current == null) return const SizedBox.shrink();
    final all = <_Played>[
      for (var at = 0; at < playback.index && at < playback.queue.length; at++)
        (index: at, item: playback.queue[at]),
    ];
    final scaler = MediaQuery.textScalerOf(context);
    // Sizes that follow the text: what plays, a card of the open deck, and
    // how much of a stacked card shows over the next.
    final frontHeight = widget.front
        ? math.max(80.0, scaler.scale(36) + 40)
        : 0.0;
    // Tall enough for its cover with room around it, where that is set
    // larger than its words are.
    final row = math.max(
      math.max(58.0, scaler.scale(34) + 24),
      58 * SetLarge.of(context),
    );
    final edge = QueueDeck._edgeFor(scaler);
    final controller = ref.read(playbackProvider.notifier);
    final now = ref.read(clockProvider)();
    String? agoOf(QueueItem item) => switch (controller.beganAt(item)) {
      final at? => agoInWords(now.difference(at)),
      null => null,
    };
    if (widget.spread) {
      return _spread(
        current: current,
        all: all,
        frontHeight: frontHeight,
        strip: edge * 2,
        agoOf: agoOf,
      );
    }
    // As many as leave what plays on screen, with a little of what is next.
    final room =
        (widget.viewport ?? double.infinity) -
        Space.sm -
        _heading -
        _earlier -
        frontHeight -
        56;
    final fit = room.isFinite ? math.max(_shown, room ~/ (row + 6)) : 6;
    final hidden = math.max(0, all.length - fit - _extra);
    final played = all.sublist(hidden);
    final count = played.length;
    final edges = math.min(count, _shown);
    _count = count;
    _hidden = hidden;
    final above = _heading + (hidden > 0 ? _earlier : 0);
    final openTop = above + count * (row + 6);
    _span = math.max(1, openTop - (_top + edges * edge));
    _takes = count > 0;
    _fits =
        Space.sm + openTop + frontHeight <=
        (widget.viewport ?? double.infinity);
    // Set large, as the list it heads is: what is not words is larger too.
    final large = SetLarge.of(context);
    final headRoom = widget.front ? Space.sm : 0.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.md, headRoom, Space.md, 0),
      child: AnimatedBuilder(
        animation: Listenable.merge([_fan, _lift, _shift, _hole]),
        builder: (context, _) {
          final t = _fan.value;
          final lift = _lift.value;
          final stackedEdge = lerpDouble(edge, edge * 2, lift)!;
          final insetBy = lerpDouble(10, 4, lift)!;
          // A song going behind, or coming forward: every card is a step
          // from where it will be, and as many edges show as did.
          final way = _shiftWay;
          final toGo = _toGo;
          // A card carried out: the deck closes over where it was.
          final hole = _holeToGo;
          final holeRoom = hole * (row + 6);
          final edgesNow =
              edges +
              (_edgesWere - edges) * toGo +
              (_holeEdgesWere - edges) * hole;
          final stacked = _stacked;
          final open = _open;
          final openNow = openTop + (_holeShrank ? holeRoom : 0);
          // With nothing behind what plays, no room is kept over it.
          final room = _top * large;
          final top = count == 0 ? room * math.max(toGo, hole) : room;
          // Where a card [depth] back in the stack is: 0 is what plays.
          double topAt(double depth) =>
              top + (edgesNow - depth.clamp(0, edgesNow)) * stackedEdge;
          // With no card in front of them, the nearest is the front: all
          // of its edge shows, and the rest reach under the next's corners.
          final lead = widget.front ? 0.0 : 1.0;
          double insetAt(double depth) =>
              (depth - lead).clamp(0, edgesNow) * insetBy;
          double heightAt(double depth) => widget.front
              ? lerpDouble(frontHeight, frontHeight - 10, depth.clamp(0, 1))!
              : stackedEdge + 14 * (depth - 1).clamp(0, 1);
          final nowTop = lerpDouble(topAt(0), openNow, t)!;
          _nowFoot = headRoom + nowTop + frontHeight;
          final ghost = _shiftGhost;

          final plays = open;

          Widget card(int place) {
            final entry = played[place];
            final back = count - place;
            // A step nearer the front than it will be, as one goes behind;
            // a step further, as one comes forward.
            // Older than one carried out, it was a place further back.
            final older = hole > 0 && entry.index < _holeAt;
            final depth = back - way * toGo + (older ? hole : 0);
            // Open, those after it close up; or, with more than are
            // shown, those before it make room for one earlier.
            final openAt =
                above +
                place * (row + 6) +
                (_holeShrank
                    ? (older ? 0 : holeRoom)
                    : (older ? -holeRoom : 0));
            final carried = identical(_carried?.item, entry.item);
            return Positioned(
              key: ValueKey(entry.index),
              top: lerpDouble(topAt(depth), openAt, t),
              left: lerpDouble(insetAt(depth), 0, t),
              right: lerpDouble(insetAt(depth), 0, t),
              height: lerpDouble(heightAt(depth), row, t),
              child: Opacity(
                // Those behind the edges come out of the stack once there
                // is room for their names; one going behind them fades.
                opacity:
                    (carried ? 0.35 : 1) *
                    (!_holeShrank && place == 0 ? 1 - hole : 1) *
                    // With nothing in front to come out from under.
                    (widget.front ? 1 : depth.clamp(0.0, 1.0)) *
                    math.max(
                      (1 - (depth - edgesNow)).clamp(0.0, 1.0),
                      ((t - 0.18) / 0.25).clamp(0.0, 1.0),
                    ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _DeckCard(
                      item: entry.item,
                      open: t,
                      lift: lift,
                      depth: depth.clamp(0.0, edgesNow),
                      over: stacked && back <= edges && _over == edges - back,
                      ago: agoOf(entry.item),
                      onTap: plays ? () => _play(entry.index) : null,
                      menu: plays
                          ? (context) => queuedSongMenu(
                              context,
                              ref,
                              entry.item,
                              leaving: widget.leaving,
                            )
                          : null,
                      // Whether there is anywhere to carry it is asked as it is
                      // picked up: what draws it may not be there yet.
                      onCarry: plays && widget.pull != null
                          ? (at, from) => _carry(entry, at, from)
                          : null,
                      onCarryTo: _carryTo,
                      onDrop: _drop,
                    ),
                    // As it goes behind, what it looked like playing fades
                    // from over it.
                    if (widget.front &&
                        way == 1 &&
                        back == 1 &&
                        ghost != null &&
                        toGo > 0)
                      IgnorePointer(
                        child: Opacity(
                          opacity: toGo,
                          child: _NowGhost(item: ghost, height: frontHeight),
                        ),
                      ),
                  ],
                ),
              ),
            );
          }

          final front = _NowCard(
            item: current,
            leaving: widget.leaving,
            onTap: open ? () => _settle(false) : null,
          );
          if (count == 0 && way == 0 && hole == 0) {
            return widget.front
                ? SizedBox(height: frontHeight, child: front)
                : const SizedBox.shrink();
          }
          // Stacked, only the edges that show are there, and the one going
          // behind them.
          final firstPlace = stacked
              ? math.max(0, count - edges - (way == 1 ? 1 : 0))
              : 0;
          return SizedBox(
            height: nowTop + frontHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (!stacked)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: _heading,
                    child: Opacity(
                      opacity: ((t - 0.75) / 0.25).clamp(0.0, 1.0),
                      child: IgnorePointer(
                        ignoring: !open,
                        child: _Heading(
                          count: all.length,
                          onStack: () => _settle(false),
                        ),
                      ),
                    ),
                  ),
                if (!stacked && hidden > 0)
                  Positioned(
                    top: _heading,
                    left: 0,
                    right: 0,
                    height: _earlier,
                    child: Opacity(
                      opacity: ((t - 0.75) / 0.25).clamp(0.0, 1.0),
                      child: IgnorePointer(
                        ignoring: !open,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton(
                            onPressed: () => setState(() => _extra += _step),
                            child: Text(
                              'Show ${math.min(hidden, _step)} earlier',
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                // Oldest first, so that each is over the one before.
                for (var place = firstPlace; place < count; place++)
                  card(place),
                // What was playing, as one comes forward in its place:
                // down to the head of what is next.
                if (widget.front && way == -1 && ghost != null && toGo > 0)
                  Positioned(
                    top: nowTop + (1 - toGo) * (frontHeight + 48),
                    left: 0,
                    right: 0,
                    height: frontHeight,
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: toGo,
                        child: _NowGhost(item: ghost, height: frontHeight),
                      ),
                    ),
                  ),
                // The edge it was, fading as it comes forward to play.
                if (way == -1 && toGo > 0)
                  Positioned(
                    top: lerpDouble(topAt(toGo), openNow, t),
                    left: lerpDouble(insetAt(toGo), 0, t),
                    right: lerpDouble(insetAt(toGo), 0, t),
                    height: heightAt(toGo),
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: toGo,
                        child: _DeckCard(
                          item: current,
                          open: t,
                          lift: lift,
                          depth: toGo,
                          over: false,
                          ago: null,
                          onTap: null,
                          menu: null,
                        ),
                      ),
                    ),
                  ),
                // What plays: rising from what is next as the last goes
                // behind, or coming forward out of the stack.
                if (widget.front)
                  Positioned(
                    top: way == 1
                        ? nowTop + toGo * frontHeight * 0.9
                        : way == -1
                        ? lerpDouble(topAt(toGo), openNow, t)
                        : nowTop,
                    left: way == -1 ? lerpDouble(insetAt(toGo), 0, t) : 0,
                    right: way == -1 ? lerpDouble(insetAt(toGo), 0, t) : 0,
                    height: frontHeight,
                    child: way == 0
                        ? front
                        : Opacity(opacity: 1 - toGo, child: front),
                  ),
                if (stacked && count > 0)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: _top + edges * stackedEdge,
                    child: _stackHandle(
                      played,
                      edges: edges,
                      edge: edge,
                      total: all.length,
                    ),
                  ),
                // How many more there are.
                if (stacked && way == 0 && hole == 0 && all.length > edges)
                  Positioned(
                    top: 0,
                    right: edges * 10.0 + Space.md,
                    child: IgnorePointer(child: _Count(all.length - edges)),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Keeps what is on screen where it is as what is over what plays comes
  /// to [above] of the deck: the list is scrolled by as much as that grew.
  void _keepPlace(double above) {
    final was = _aboveWas;
    _aboveWas = above;
    if (was == null || was == above) return;
    final position = Scrollable.maybeOf(context)?.position;
    if (position is _DeckScrollPosition) position.keepPlace(above - was);
  }

  /// The deck for a mouse: every played song a card over what plays, the
  /// oldest at the top, none of it opening or closing. A song that ends
  /// comes out from under what plays as the cards before it go up, and one
  /// gone back to goes under it again; one carried out leaves a place that
  /// closes. The list keeps its place through all of it ([_keepPlace]).
  Widget _spread({
    required QueueItem current,
    required List<_Played> all,
    required double frontHeight,
    required double strip,
    required String? Function(QueueItem item) agoOf,
  }) {
    final large = SetLarge.of(context);
    final headRoom = widget.front ? Space.sm : 0.0;
    final hidden = math.max(0, all.length - _spreadShown - _extra);
    final played = all.sublist(hidden);
    final count = played.length;
    _count = count;
    _hidden = hidden;
    // Nothing of it is pulled open.
    _takes = false;
    _fits = true;
    final earlier = hidden > 0 ? _earlier : 0.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.md, headRoom, Space.md, 0),
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: Listenable.merge([_shift, _hole]),
          builder: (context, _) {
            final way = _shiftWay;
            final toGo = _toGo;
            final hole = _holeToGo;
            final ghost = _shiftGhost;
            // Each card's place, and how much of it is there: all of it
            // but for one coming out from under what plays, one going back
            // under it, and where one was carried out.
            final slots = <({_Played? entry, QueueItem? item, double part})>[];
            var holed = hole == 0;
            for (var place = 0; place < count; place++) {
              final entry = played[place];
              if (!holed && entry.index >= _holeAt) {
                slots.add((entry: null, item: null, part: hole));
                holed = true;
              }
              final double part;
              if (way == 1 && place == count - 1) {
                part = 1 - toGo;
              } else if (hole > 0 && !_holeShrank && place == 0) {
                // One more than were drawn, in for the one carried out.
                part = 1 - hole;
              } else {
                part = 1;
              }
              slots.add((entry: entry, item: entry.item, part: part));
            }
            if (!holed) slots.add((entry: null, item: null, part: hole));
            if (way == -1 && toGo > 0) {
              slots.add((entry: null, item: current, part: toGo));
            }
            final parts = slots.fold<double>(0, (sum, slot) => sum + slot.part);
            // With nothing behind what plays, no room is kept over it.
            final room = _spreadRoom * large * math.min(1.0, parts);
            final nowTop = earlier + room + parts * strip;
            _nowFoot = headRoom + nowTop + frontHeight;
            _keepPlace(headRoom + nowTop);
            if (slots.isEmpty && way == 0) {
              return widget.front
                  ? SizedBox(
                      height: frontHeight,
                      child: _NowCard(item: current, leaving: widget.leaving),
                    )
                  : const SizedBox.shrink();
            }
            // With no card in front of them, the nearest is the front.
            final lead = widget.front ? 0.0 : 1.0;
            final cards = <Widget>[];
            var top = earlier + room;
            var behind = parts;
            for (final slot in slots) {
              // How far back it is: 1 just behind what plays.
              behind -= slot.part;
              final depth = behind + 1;
              final entry = slot.entry;
              final item = slot.item;
              if (item != null) {
                final inset = (depth - lead).clamp(0.0, _shown.toDouble()) * 4;
                final carried = identical(_carried?.item, item);
                cards.add(
                  Positioned(
                    key: ValueKey(entry?.index ?? -1),
                    top: top,
                    left: inset,
                    right: inset,
                    // Its edge, and on under the next card's corners: all
                    // of it, where nothing is in front of it.
                    height: widget.front
                        ? strip + 30
                        : strip + 14 * (depth - 1).clamp(0.0, 1.0),
                    child: Opacity(
                      opacity:
                          (carried ? 0.35 : 1) *
                          (entry == null ? toGo : 1) *
                          (widget.front ? 1 : slot.part.clamp(0.0, 1.0)),
                      child: _DeckCard(
                        item: item,
                        open: 0,
                        lift: 1,
                        depth: depth.clamp(0.0, _shown.toDouble()),
                        over: false,
                        ago: agoOf(item),
                        onTap: entry == null ? null : () => _play(entry.index),
                        menu: entry == null
                            ? null
                            : (context) => queuedSongMenu(
                                context,
                                ref,
                                item,
                                leaving: widget.leaving,
                              ),
                        onCarry: entry == null || widget.pull == null
                            ? null
                            : (at, from) => _carry(entry, at, from),
                        onCarryTo: _carryTo,
                        onDrop: _drop,
                      ),
                    ),
                  ),
                );
              }
              top += slot.part * strip;
            }
            return SizedBox(
              height: nowTop + frontHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  if (hidden > 0)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: _earlier,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () => setState(() => _extra += _step),
                          child: Text(
                            'Show ${math.min(hidden, _step)} earlier',
                          ),
                        ),
                      ),
                    ),
                  // Oldest first, so that each is over the one before.
                  ...cards,
                  if (widget.front) ...[
                    // What was playing, fading where it was as the next
                    // comes up in its place; or going down to the head of
                    // what is next as one comes forward.
                    if (ghost != null && toGo > 0)
                      Positioned(
                        top: way == 1
                            ? nowTop
                            : nowTop + (1 - toGo) * (frontHeight + 48),
                        left: 0,
                        right: 0,
                        height: frontHeight,
                        child: IgnorePointer(
                          child: Opacity(
                            opacity: toGo,
                            child: _NowGhost(item: ghost, height: frontHeight),
                          ),
                        ),
                      ),
                    Positioned(
                      top: way == 1
                          ? nowTop + toGo * frontHeight * 0.9
                          : nowTop,
                      left: 0,
                      right: 0,
                      height: frontHeight,
                      child: Opacity(
                        opacity: way == 0 ? 1 : 1 - toGo,
                        child: _NowCard(item: current, leaving: widget.leaving),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// Over the stack's edges: tapped, the deck opens; held, it lifts, and
  /// what the finger is let go on plays. Slid on down past what plays, the
  /// card it was on comes with it, to let go among what is next. A mouse
  /// clicks it open as a finger taps it, and drags the card under it out.
  /// [edge] is how much of a card shows at rest: held, twice that.
  Widget _stackHandle(
    List<_Played> played, {
    required int edges,
    required double edge,
    required int total,
  }) {
    final back = played.sublist(played.length - edges);
    int? cardIn(double dy, double each) {
      final at = ((dy - _top) / each).floor();
      return at >= 0 && at < edges ? at : null;
    }

    // Held, where each card will be once the stack is lifted.
    int? cardAt(double dy) => cardIn(dy, edge * 2);
    final lift = _liftTo;
    return Semantics(
      button: true,
      label: total == 1 ? '1 played song' : '$total played songs',
      hint: 'show them',
      onTap: () => _settle(true),
      excludeSemantics: true,
      child: _MouseCarry(
        // A mouse's drag carries the card under it, as the stack is.
        onStart: widget.pull == null
            ? null
            : (details) {
                final at = cardIn(
                  details.localPosition.dy,
                  lerpDouble(edge, edge * 2, _lift.value)!,
                );
                if (at != null) {
                  _carry(
                    back[at],
                    details.globalPosition,
                    details.globalPosition & Size.zero,
                  );
                }
              },
        onUpdate: (details) => _carryTo(details.globalPosition),
        onEnd: (_) => _drop(),
        onCancel: () => _drop(cancel: true),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            final at = _lift.value > 0.5
                ? cardAt(details.localPosition.dy)
                : null;
            if (at != null) {
              _play(back[at].index);
            } else {
              _lift.value = 0;
              _settle(true);
            }
          },
          onLongPressStart: (details) {
            _held = true;
            HapticFeedback.selectionClick();
            lift(true);
            setState(() => _over = cardAt(details.localPosition.dy));
          },
          onLongPressMoveUpdate: (details) {
            final at = cardAt(details.localPosition.dy);
            // Past the foot of the stack as it is lifted.
            final below = details.localPosition.dy >= _top + edges * edge * 2;
            if (_carried != null) {
              // Back on the stack, it is put back, to choose again.
              if (at != null) {
                _drop(cancel: true);
                setState(() => _over = at);
              } else {
                _carryTo(details.globalPosition);
              }
            } else if (below && _over != null && widget.pull != null) {
              _carry(
                back[_over!],
                details.globalPosition,
                details.globalPosition & Size.zero,
              );
            } else if (at != _over && !below) {
              setState(() => _over = at);
            }
          },
          onLongPressCancel: () => _held = false,
          onLongPressEnd: (_) {
            _held = false;
            if (_carried != null) {
              // Lifted until it is where it goes: nothing moves under it.
              _drop();
              if (_carried == null) _carryEnded();
              return;
            }
            final at = _over;
            if (at != null) {
              _play(back[at].index);
            } else {
              lift(false);
            }
          },
        ),
      ),
    );
  }
}

/// A mouse's drag, to carry a card with: not begun until it has gone far
/// enough to be no click with a little movement in it.
class _CarryRecognizer extends PanGestureRecognizer {
  _CarryRecognizer({super.debugOwner})
    : super(supportedDevices: const {PointerDeviceKind.mouse});

  static const _far = 8.0;

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) => globalDistanceMoved.abs() > _far;
}

class _MouseCarry extends StatelessWidget {
  const _MouseCarry({
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
    required this.child,
  });

  final GestureDragStartCallback? onStart;
  final GestureDragUpdateCallback? onUpdate;
  final GestureDragEndCallback? onEnd;
  final GestureDragCancelCallback? onCancel;
  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    behavior: HitTestBehavior.translucent,
    gestures: {
      _CarryRecognizer: GestureRecognizerFactoryWithHandlers<_CarryRecognizer>(
        () => _CarryRecognizer(debugOwner: this),
        (recognizer) => recognizer
          ..onStart = onStart
          ..onUpdate = onUpdate
          ..onEnd = onEnd
          ..onCancel = onCancel,
      ),
    },
    child: child,
  );
}

/// Over the open deck: that these played, how many, and what gathers them
/// back.
class _Heading extends StatelessWidget {
  const _Heading({required this.count, required this.onStack});

  final int count;
  final VoidCallback onStack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: Space.xs),
      child: Row(
        children: [
          Semantics(
            header: true,
            child: Text('Played', style: theme.textTheme.titleMedium),
          ),
          const SizedBox(width: Space.sm),
          Text(
            '$count',
            style: theme.textTheme.labelMedium?.copyWith(
              color: ModuloColors.of(context).textMuted,
            ),
          ),
          const Spacer(),
          TextButton.icon(
            onPressed: onStack,
            icon: const Icon(Icons.expand_less, size: 18),
            label: const Text('Stack'),
          ),
        ],
      ),
    );
  }
}

/// The color a card of [item] is painted in: its cover's, dark enough for
/// light text, else the raised surface.
Color _cardColor(WidgetRef ref, BuildContext context, QueueItem item) {
  final art = item.art;
  final tint = art == null
      ? null
      : ref.watch(artColorsProvider(art)).value?.tint;
  return tint ?? ModuloColors.of(context).raised;
}

/// A played song's card, anywhere between an edge in the stack and a row of
/// the open deck: its cover and names grow from the one into the other.
/// Lifted, an edge shows its cover and when it played; open, it plays from
/// there when tapped.
class _DeckCard extends ConsumerWidget {
  const _DeckCard({
    required this.item,
    required this.open,
    required this.lift,
    required this.depth,
    required this.over,
    required this.ago,
    required this.onTap,
    required this.menu,
    this.onCarry,
    this.onCarryTo,
    this.onDrop,
  });

  final QueueItem item;

  /// How far open the deck is, and how far its stack is lifted.
  final double open;
  final double lift;

  /// How far back it is in the stack: 1 just behind what plays, and
  /// between places as it goes from one to the next.
  final double depth;

  /// Open, it can be picked up, by its handle or with a mouse anywhere on
  /// it: told where the pointer is as it goes, and when it is let go.
  final void Function(Offset at, Rect from)? onCarry;
  final ValueChanged<Offset>? onCarryTo;
  final void Function({bool cancel})? onDrop;

  /// Under the finger, as the stack is held.
  final bool over;
  final String? ago;
  final VoidCallback? onTap;
  final MenuEntries? menu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final base = _cardColor(ref, context, item);
    // Where it is on screen, as it is picked up: in the stack, where the
    // pointer has it, most of it being under the next.
    Rect here(Offset at) =>
        (open > 0.5 ? _rectOf(context) : null) ?? at & Size.zero;
    final color = Color.lerp(
      Color.lerp(base, Colors.black, 0.12 + depth * 0.12),
      Color.lerp(base, colors.raised, 0.55),
      open,
    );
    final ago = this.ago;
    final sub =
        ago ??
        [
          item.track.artist,
          if (item.albumTitle.isNotEmpty) item.albumTitle,
        ].join(' · ');
    final large = SetLarge.of(context);
    final artSize = large * lerpDouble(lerpDouble(14, 22, lift), 38, open)!;
    final names = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox.square(
          dimension: artSize,
          // One picture throughout, scaled: not fetched at every size.
          child: FittedBox(
            child: ArtImage(source: item.art, size: 38, icon: Icons.music_note),
          ),
        ),
        SizedBox(width: lerpDouble(Space.sm, Space.md, open)),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                item.track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle.lerp(
                  theme.textTheme.labelMedium?.copyWith(
                    color: Colors.white.withValues(alpha: 0.88),
                    fontWeight: FontWeight.w600,
                  ),
                  theme.textTheme.bodyMedium,
                  open,
                ),
              ),
              if (open > 0.5)
                Opacity(
                  opacity: ((open - 0.5) / 0.5).clamp(0.0, 1.0),
                  child: Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (open == 0 && lift > 0 && ago != null)
          Opacity(
            opacity: lift,
            child: Text(
              ago,
              style: theme.textTheme.labelSmall?.copyWith(
                color: Colors.white.withValues(alpha: 0.6),
              ),
            ),
          ),
        // What a finger picks it up by, as a row of what is next has.
        if (onCarry != null && open > 0.5)
          Tooltip(
            message: 'Drag into Up next',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragStart: (details) => onCarry!(
                details.globalPosition,
                here(details.globalPosition),
              ),
              onVerticalDragUpdate: (details) =>
                  onCarryTo?.call(details.globalPosition),
              onVerticalDragEnd: (_) => onDrop?.call(),
              onVerticalDragCancel: () => onDrop?.call(cancel: true),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 7, 0, 7),
                child: Icon(Icons.drag_handle, color: colors.textSecondary),
              ),
            ),
          ),
      ],
    );
    final card = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: over ? Border.all(color: accentOf(context), width: 2) : null,
        boxShadow: [
          BoxShadow(
            color: Color.fromRGBO(0, 0, 0, lerpDouble(0.5, 0.25, open)!),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: color,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          // What does not fit an edge is cut off by the card over it.
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.topCenter,
              maxHeight: double.infinity,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  Space.md,
                  large * lerpDouble(lerpDouble(3, 9, lift), 10, open)!,
                  Space.md,
                  0,
                ),
                child: names,
              ),
            ),
          ),
        ),
      ),
    );
    if (onTap == null) return ExcludeSemantics(child: card);
    final row = ContextMenuArea(
      entries: menu,
      subject: TrackMenu.playingSubject(item),
      child: Semantics(
        button: true,
        label: [
          'Play ${item.track.title}',
          ?ago == null ? null : 'played $ago',
        ].join(', '),
        excludeSemantics: true,
        child: card,
      ),
    );
    if (onCarry == null) return row;
    // With a mouse, a drag anywhere on it carries it.
    return _MouseCarry(
      onStart: (details) =>
          onCarry!(details.globalPosition, here(details.globalPosition)),
      onUpdate: (details) => onCarryTo?.call(details.globalPosition),
      onEnd: (_) => onDrop?.call(),
      onCancel: () => onDrop?.call(cancel: true),
      child: row,
    );
  }
}

/// What a song looked like as the one playing, without what only the one
/// playing has: over its card as it goes behind, or going down to what is
/// next as another comes forward.
class _NowGhost extends ConsumerWidget {
  const _NowGhost({required this.item, required this.height});

  final QueueItem item;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: OverflowBox(
        alignment: Alignment.topCenter,
        minHeight: height,
        maxHeight: height,
        child: ColoredBox(
          color: Color.lerp(
            _cardColor(ref, context, item),
            colors.raised,
            0.45,
          )!,
          child: Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Row(
              children: [
                ArtImage(source: item.art, size: 56, icon: Icons.music_note),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      Text(
                        [
                          item.track.artist,
                          if (item.albumTitle.isNotEmpty) item.albumTitle,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// How many more played songs there are than show as edges.
class _Count extends StatelessWidget {
  const _Count(this.more);

  final int more;

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    return Container(
      height: 20,
      constraints: const BoxConstraints(minWidth: 26),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.selected,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.panel, width: 2),
      ),
      child: Text(
        '+$more',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: colors.textSecondary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// What plays, as the front card of the deck: its cover with the playing
/// mark, its names, how far along it is, and its menu.
class _NowCard extends ConsumerWidget {
  const _NowCard({required this.item, this.leaving, this.onTap});

  final QueueItem item;
  final VoidCallback? leaving;

  /// While the deck is fanned out, what gathers it back.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final accent = accentOf(context);
    final base = _cardColor(ref, context, item);
    final playing = ref.watch(
      playbackProvider.select((state) => state.playing),
    );
    final duration = ref.watch(
      playbackProvider.select((state) => state.duration),
    );
    final position = ref.watch(playbackPositionProvider).value ?? Duration.zero;
    final along = duration > Duration.zero
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    MenuEntries menu() =>
        (context) => TrackMenu.forPlaying(context, ref, item, leaving: leaving);
    return ContextMenuArea(
      entries: menu(),
      subject: TrackMenu.playingSubject(item),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [
            BoxShadow(
              color: Color(0x99000000),
              blurRadius: 24,
              offset: Offset(0, 10),
            ),
          ],
        ),
        child: Material(
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          color: Color.lerp(base, colors.raised, 0.45),
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.md,
                Space.md,
                Space.xs,
                Space.md,
              ),
              child: Row(
                children: [
                  ArtImage(
                    source: item.art,
                    size: 56,
                    icon: Icons.music_note,
                    overlay: Center(
                      child: PlayingMark(playing: playing, size: 20),
                    ),
                  ),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: accent,
                          ),
                        ),
                        Text(
                          [
                            item.track.artist,
                            if (item.albumTitle.isNotEmpty) item.albumTitle,
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: Space.sm),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: SizedBox(
                            height: 3,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                ColoredBox(
                                  color: Colors.white.withValues(alpha: 0.16),
                                ),
                                FractionallySizedBox(
                                  alignment: Alignment.centerLeft,
                                  widthFactor: along,
                                  child: ColoredBox(color: accent),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  MoreButton(tooltip: 'Song options', entries: menu()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
