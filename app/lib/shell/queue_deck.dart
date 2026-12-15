import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind, clampDouble, lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/devices/devices_list.dart' show agoInWords;
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/set_large.dart';
import 'package:modulo/widgets/wheel_glide.dart';

/// What plays as a card, with what played stacked behind it as a deck:
/// the last three songs' edges over its top, each in its cover's color,
/// the rest counted.
///
/// The played songs are a list like any other, over what plays, and the
/// list the deck heads rests scrolled to just under them (see [restOffset]
/// and [DeckScrollController]). The stack stays at the top of the screen
/// over that list. Scrolled back, as anything is scrolled, the songs come
/// out from under the stack as rows, one after another, each card growing
/// into its row as it leaves; what is left stays a stack, the next three
/// named on its edges. Scrolled down again they go back in, before the
/// list moves on. Let go, the list comes to rest with a whole song out
/// (see [DeckPhysics]). A row pressed plays from there; so does what
/// plays, to gather the deck.
///
/// A tap on the stack brings five more out. Where a mouse points rather
/// than a finger touches, the deck is [spread]: each card of the stack
/// shows its name and when it played, and is clicked to play from it, and
/// the count is what is clicked for five more.
///
/// A played song is carried out of the deck to play again: by the handle
/// on its row, or dragged with a mouse. Carried, it is a row of what is
/// next (see [DeckCarryLayer]), which the rows there part for as they do
/// for one of their own (see [UpNextSlot]); let go, it settles into the
/// room made for it and the deck closes over where it was.
class QueueDeck extends ConsumerStatefulWidget {
  const QueueDeck({
    super.key,
    this.leaving,
    this.pull,
    this.spread = false,
    this.front = true,
  });

  /// Whether what plays is the deck's front card. Not where it is set
  /// large beside the list already: there the played songs stand alone,
  /// the last of them whole, over whatever heads what is next.
  final bool front;

  /// For a mouse: the cards of the stack show their names and when they
  /// played, and each is clicked, dragged and has its menu as a row does.
  final bool spread;

  /// How far down the list a deck heads rests, with [played] songs behind
  /// what plays: the stack just over it, and the rows of what played off
  /// the top.
  static double restOffset(
    BuildContext context, {
    required int played,
    bool front = true,
    bool spread = false,
  }) => _Deal.of(context, front: front, spread: spread).rest(played);

  /// How much of a stacked card shows over the next, at rest.
  static double _edgeFor(TextScaler scaler) =>
      math.max(20.0, scaler.scale(14) + 6);

  /// Puts the player away, for a menu's entry that goes to another page.
  final VoidCallback? leaving;

  /// What joins it to the list it heads.
  final DeckPull? pull;

  @override
  ConsumerState<QueueDeck> createState() => _QueueDeckState();
}

/// A deck's measures: how tall a row of what played is and how far it is
/// to the next, how much of a stacked card shows and how far in the one
/// behind is set, and the room over the stack and over the deck.
@immutable
class _Deal {
  const _Deal({
    required this.row,
    required this.edge,
    required this.inset,
    required this.top,
    required this.head,
    required this.frontHeight,
  });

  factory _Deal.of(
    BuildContext context, {
    required bool front,
    required bool spread,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final large = SetLarge.of(context);
    final edge = QueueDeck._edgeFor(scaler);
    return _Deal(
      // Tall enough for its cover with room around it, where that is set
      // larger than its words are.
      row: math.max(math.max(58.0, scaler.scale(34) + 24), 58 * large),
      // Spread, a card shows enough of itself to be read.
      edge: spread ? edge * 2 : edge,
      inset: spread ? 4 : 10,
      top: _QueueDeckState._top * large,
      head: front ? Space.sm : 0,
      frontHeight: front ? math.max(80.0, scaler.scale(36) + 40) : 0,
    );
  }

  final double row;
  final double edge;
  final double inset;
  final double top;
  final double head;
  final double frontHeight;

  /// From the top of one row to the top of the next.
  double get pitch => row + 6;

  /// How far down the deck what plays is, with [played] songs over it.
  double nowTop(int played) => head + played * pitch;

  /// How far the list is scrolled with [left] of [played] songs still in
  /// the stack. A song takes a row's room to come out, less an edge for
  /// each of the last three, as the stack gets shorter, and less the room
  /// over the stack for the last.
  double posOf(int played, double left) {
    left = clampDouble(left, 0, played.toDouble());
    if (left >= 3) return left * pitch - top - 3 * edge;
    if (left >= 1) return left * (pitch - edge) - top;
    return left * (pitch - edge - top);
  }

  /// How far the list is scrolled at rest: nothing out of the stack.
  double rest(int played) => posOf(played, played.toDouble());

  /// How many of [played] songs are still in the stack with the list
  /// scrolled to [pixels]: all of them at rest and on down the list.
  double leftAt(int played, double pixels) {
    if (played == 0) return 0;
    final at = clampDouble(pixels, 0, rest(played));
    final double left;
    if (played >= 3 && at >= posOf(played, 3)) {
      left = (at + top + 3 * edge) / pitch;
    } else if (at >= posOf(played, 1)) {
      left = (at + top) / (pitch - edge);
    } else {
      left = at / (pitch - edge - top);
    }
    return clampDouble(left, 0, played.toDouble());
  }
}

typedef _Played = ({int index, QueueItem item});

/// Joins a [QueueDeck] to the list it heads: with [DeckPhysics] on that
/// list and a [DeckScrollController] scrolling it, the list comes to rest
/// with whole songs out of the stack, and a wheel turns them out two at a
/// time.
class DeckPull {
  _QueueDeckState? _deck;

  /// Where the list comes to rest, let go on its way to [pixels] among the
  /// played songs: with a whole song out of the stack. `null` down in the
  /// list, which rests anywhere.
  double? settleAt(double pixels) => _deck?._settleAt(pixels);

  /// Where the list comes to rest, thrown from [from] on its way to [end]:
  /// as [settleAt], and stopping where it rests on its way there from
  /// either side. `null` down in the list, which rests anywhere.
  double? landAt(double from, double end) => _deck?._landAt(from, end);

  /// Where a wheel's turn of [delta] sends the list from [from]: whole
  /// songs out of the stack or back into it, where it is among them, and
  /// as far as it turns down in the list.
  double wheelTo(double from, double delta) =>
      _deck?._wheelTo(from, delta) ?? from + delta;

  /// Whether what plays is off the foot of the list, so many of the played
  /// songs being out over it.
  final nowBelow = ValueNotifier<bool>(false);

  /// Puts the played songs back in the stack, what plays under it.
  void gather() => _deck?._gather();

  /// How far down the list rests: the stack just over what plays.
  double get rest => _deck?._rest ?? 0;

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

  /// Where something dragged in from elsewhere, centered at [y], goes in
  /// the queue: before the row it is over, as [carrying] has it, for the
  /// rows to part there. `null` with no rows at all.
  int? placeAt(double y) => _placeAt(y);

  /// How much room a row of what is next takes, to part for another.
  double get rowHeight => _rowHeight;

  /// The middle of where a row put in at [to] comes to rest, in the window:
  /// in the room the rows part for it. `null` where that is not on screen.
  Offset? restOf(int to) => _restOf(to, _rowHeight);

  /// The row of what is next that something centered at [y] is over, as
  /// the rows are with none of them parted: carried there, it goes in
  /// before that row. Over none, before the nearest row under it, as over
  /// the line between what was queued and what a station added, or after
  /// the last; and `null` with no rows at all.
  int? _placeAt(double y) {
    // The nearest row under [y], and the last row.
    int? under;
    double? underTop;
    int? last;
    double? bottom;
    for (final slot in _slots) {
      final rect = slot._rect;
      if (rect == null) continue;
      final index = slot.widget.index;
      if (y >= rect.top && y < rect.bottom) return index;
      if (rect.top > y && (underTop == null || rect.top < underTop)) {
        underTop = rect.top;
        under = index;
      }
      if (bottom == null || rect.bottom > bottom) {
        bottom = rect.bottom;
        last = index;
      }
    }
    if (last == null) return null;
    return under ?? last + 1;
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

/// What scrolls a list headed by a [QueueDeck]: it starts at [rest], no
/// further than the list goes, and stays where it is as the played songs
/// over what plays come and go.
class DeckScrollController extends ScrollController {
  DeckScrollController({required double rest, this.pull})
    : super(initialScrollOffset: rest, keepScrollOffset: false);

  /// What joins the list to its deck, which says where a wheel's turn
  /// sends it.
  final DeckPull? pull;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _DeckScrollPosition(
    pull: pull,
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );
}

class _DeckScrollPosition extends ScrollPositionWithSingleContext
    implements WheelGlided {
  _DeckScrollPosition({
    required this.pull,
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  final DeckPull? pull;

  /// Moved to keep its place, or not laid out yet: it is to be within the
  /// list once that is known, at once and with no springing back to it.
  bool _settles = true;

  /// Moved by a touchpad, or by a wheel that does not glide: it comes to
  /// rest on a whole song once that has stopped, not at every nudge.
  bool _nudged = false;
  Timer? _rests;

  /// Let go by a finger, and still on its way: such a throw stops where the
  /// list rests (see [DeckPull.landAt]). Settling after its contents change,
  /// it stays where it was put.
  bool _thrown = false;

  @override
  void goBallistic(double velocity) {
    if (activity is DragScrollActivity) {
      _thrown = true;
    } else if (activity is! BallisticScrollActivity) {
      _thrown = false;
    }
    super.goBallistic(velocity);
  }

  /// The list is to be [by] further down it, so that what is on screen
  /// stays where it is as what is over it grows.
  void keepPlace(double by) {
    if (!hasPixels || by == 0) return;
    correctBy(by);
    _settles = true;
    // Coasting, it was heading for a place that has moved with it.
    if (activity is BallisticScrollActivity) {
      final velocity = activity!.velocity;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (hasPixels && activity is BallisticScrollActivity) {
          goBallistic(velocity);
        }
      });
    }
  }

  @override
  double wheelTo(double from, double delta) =>
      pull?.wheelTo(from, delta) ?? from + delta;

  @override
  void pointerScroll(double delta) {
    _nudged = true;
    super.pointerScroll(delta);
    _nudged = false;
    _rests?.cancel();
    _rests = Timer(const Duration(milliseconds: 160), () {
      if (!hasPixels || activity is! IdleScrollActivity) return;
      final to = pull?.settleAt(pixels);
      if (to == null) return;
      // Gliding, not springing: a mouse is over it, and what it points at
      // keeps answering. At once for someone who asks for less motion.
      if (MediaQuery.maybeDisableAnimationsOf(context.storageContext) ??
          false) {
        jumpTo(to);
      } else {
        glideTo(this, to);
      }
    });
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // It goes as far as where it rests, however little is under what plays
    // to fill the screen there.
    maxScrollExtent = math.max(maxScrollExtent, pull?.rest ?? 0);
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

  @override
  void dispose() {
    _rests?.cancel();
    super.dispose();
  }
}

/// A list's scrolling with a [QueueDeck] at its head: let go among the
/// played songs, it comes to rest with a whole song out of the stack, as a
/// wheel of dates comes to rest on a date. Thrown back from what is next,
/// or in from the played songs, it stops at rest, the stack just over what
/// plays. Further down the list it scrolls as any list does.
class DeckPhysics extends ScrollPhysics {
  const DeckPhysics(this.pull, {super.parent});

  final DeckPull pull;

  @override
  DeckPhysics applyTo(ScrollPhysics? ancestor) =>
      DeckPhysics(pull, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final coast = super.createBallisticSimulation(position, velocity);
    if (position is _DeckScrollPosition && position._nudged) return coast;
    if (position.outOfRange) return coast;
    // Where it would come to rest left to itself, were the list to go on,
    // and the whole song nearest where it does.
    final coasts = coast?.x(30) ?? position.pixels;
    final end = clampDouble(
      coasts,
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final thrown = position is! _DeckScrollPosition || position._thrown;
    final to = thrown
        ? pull.landAt(position.pixels, coasts)
        : pull.settleAt(end);
    if (to == null) return coast;
    final tolerance = toleranceFor(position);
    if ((to - position.pixels).abs() < tolerance.distance &&
        velocity.abs() < tolerance.velocity) {
      // As good as there, as when a throw that is all but over is begun
      // again as what is over the list grows: put there exactly, at once.
      return to == position.pixels
          ? null
          : ScrollSpringSimulation(
              spring,
              position.pixels,
              to,
              0,
              tolerance: tolerance,
            );
    }
    // On its way past where it is to stop, it slows to a stop there, rather
    // than springing past it and back.
    final heading = to - position.pixels;
    if (velocity * heading > 0 && (coasts - to) * heading > 0) {
      return _Brake(position.pixels, to, velocity, tolerance: tolerance);
    }
    return ScrollSpringSimulation(
      spring,
      position.pixels,
      to,
      velocity,
      tolerance: tolerance,
    );
  }
}

/// Going at [velocity] from [from], slowing to a stop at [to] as a list
/// thrown on Android slows, short of where it would have gone on to: as
/// fast as the finger let go, its speed falling away as the time left to
/// the power of [_power] less one, which is how Android's own fling slows.
class _Brake extends Simulation {
  _Brake(this.from, this.to, double velocity, {super.tolerance})
    : _time = _power * (to - from) / velocity;

  static const _power = 2.37;

  final double from;
  final double to;
  final double _time;

  @override
  double x(double time) {
    if (time >= _time) return to;
    return to - (to - from) * math.pow(1 - time / _time, _power);
  }

  @override
  double dx(double time) {
    if (time >= _time) return 0;
    return (to - from) *
        _power /
        _time *
        math.pow(1 - time / _time, _power - 1);
  }

  @override
  bool isDone(double time) => time >= _time;
}

class _QueueDeckState extends ConsumerState<QueueDeck>
    with TickerProviderStateMixin {
  /// A song going between what plays and the deck: 0 as things were, 1
  /// settled. [_shiftWay] is 1 where what played has gone behind, -1 where
  /// one came forward; [_shiftGhost] is the song that was playing, where
  /// it only went one place, which is when the deck moves a place with it;
  /// [_edgesWere] how many edges of the stack showed before.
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

  /// What a pointer has hold of, to be carried once it has moved: by its
  /// handle, with a finger or a mouse, or anywhere on it with a mouse. The
  /// pointer is followed from here rather than from the card it went down
  /// on, which may be anything by the time it is let go: a row gone back
  /// into the stack, or scrolled out of sight.
  _Played? _grasped;
  Rect? _graspedFrom;
  late final _byHandle = _carrying(
    VerticalDragGestureRecognizer(debugOwner: this),
  );
  late final _byMouse = _carrying(_CarryRecognizer(debugOwner: this));

  /// The deck closing over where a card was carried out of it: 1 with its
  /// place still there. [_holeAt] is where in the queue it was;
  /// [_holeInRows] whether it was one of the rows, which close up from
  /// over it, rather than a card of the stack, where those behind it step
  /// forward; [_holeEdgesWere] how many edges of the stack showed.
  late final _hole = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  int _holeAt = 0;
  bool _holeInRows = false;
  int _holeEdgesWere = 0;

  /// What it was last laid out with: its measures, how many played songs
  /// there are, and how many of them are out of the stack.
  _Deal? _deal;
  int _count = 0;
  double _out = 0;

  /// The list it heads, as that is scrolled.
  ScrollPosition? _position;

  /// Where the list rested, and how far down the deck what plays was, as
  /// last laid out. Where those change, the list is scrolled by as much,
  /// so that what is on screen stays where it is. [_toRest] has it go to
  /// rest instead, as when a played song is gone back to.
  double? _restWas;
  double? _nowWas;
  bool _toRest = false;

  /// Room over the stack for its count.
  static const _top = 8.0;

  /// How many played songs show as edges.
  static const _shown = 3;

  /// How many songs a press of the stack brings out.
  static const _hand = 5;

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
    _position?.removeListener(_scrolled);
    _scroller?.stopAutoScroll();
    if (pull != null) {
      final carrying = _carried != null;
      // Not while the tree is being taken down.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (carrying) {
          pull.carrying.value = null;
          pull.carried.value = null;
        }
        if (pull._deck == null) pull.nowBelow.value = false;
      });
    }
    _byHandle.dispose();
    _byMouse.dispose();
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

  // --- The list the deck heads --------------------------------------------

  void _listenTo(ScrollPosition? position) {
    if (identical(position, _position)) return;
    _position?.removeListener(_scrolled);
    _position = position;
    position?.addListener(_scrolled);
  }

  double get _rest => _deal?.rest(_count) ?? 0;

  /// How far the list is scrolled; at rest, with no list to say.
  double get _pixels {
    final position = _position;
    if (position != null && position.hasPixels) return position.pixels;
    return _deal?.rest(_count) ?? 0;
  }

  void _scrolled() => _saysWhereNowIs();

  /// Tells the list whether what plays is off its foot, to offer a way
  /// back to it.
  void _saysWhereNowIs() {
    final pull = widget.pull;
    final deal = _deal;
    final position = _position;
    if (pull == null || deal == null) return;
    final below =
        widget.front &&
        position != null &&
        position.hasPixels &&
        position.hasViewportDimension &&
        deal.nowTop(_count) - position.pixels > position.viewportDimension - 40;
    pull.nowBelow.value = below;
  }

  /// Takes the list to [pixels], no further than it goes.
  void _glideTo(double pixels) {
    final position = _position;
    if (position == null ||
        !position.hasPixels ||
        !position.hasContentDimensions) {
      return;
    }
    final to = clampDouble(
      pixels,
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (Motion.reduced(context)) {
      position.jumpTo(to);
    } else {
      // As a wheel's turn takes it, and with what the pointer is over
      // still answering it on the way.
      glideTo(position, to);
    }
  }

  /// Brings the next few songs out of the stack.
  void _dealMore() {
    final deal = _deal;
    if (deal == null || _count == 0) return;
    HapticFeedback.selectionClick();
    final left = deal.leftAt(_count, _pixels).roundToDouble();
    _glideTo(deal.posOf(_count, math.max(0, left - _hand)));
  }

  /// Puts them all back in it, what plays under the stack.
  void _gather() {
    final deal = _deal;
    if (deal != null) _glideTo(deal.rest(_count));
  }

  double? _settleAt(double pixels) {
    final deal = _deal;
    if (deal == null || _count == 0) return null;
    if (pixels >= deal.rest(_count) - 0.5) return null;
    return deal.posOf(_count, deal.leftAt(_count, pixels).roundToDouble());
  }

  double? _landAt(double from, double end) {
    final deal = _deal;
    if (deal == null || _count == 0) return null;
    final rest = deal.rest(_count);
    if (end >= rest - 0.5) {
      // Down in the list it rests anywhere, but close by it comes to rest
      // where the stack is just over what plays, and coming in from the
      // played songs it stops there: going on is a push of its own.
      return from < rest - 0.5 || end <= rest + deal.pitch / 2 ? rest : null;
    }
    // Coming back from what is next, it stops there too.
    if (from > rest + 0.5) return rest;
    final left = deal.leftAt(_count, end);
    return deal.posOf(_count, left.roundToDouble());
  }

  double _wheelTo(double from, double delta) {
    final deal = _deal;
    if (deal == null || _count == 0) return from + delta;
    final rest = deal.rest(_count);
    // Down in the list, or on down it, a wheel scrolls as it does anywhere.
    if (delta > 0 ? from >= rest - 0.5 : from + delta >= rest) {
      return from + delta;
    }
    // Two songs for an ordinary turn, however far the system has one go.
    final songs = math.max(1, (delta.abs() / 50).round());
    final left = deal.leftAt(_count, from).roundToDouble();
    final to = deal.posOf(_count, left + (delta > 0 ? songs : -songs));
    // Coming forward stops where the list begins: the next turn is its own.
    return delta > 0 ? math.min(to, rest) : to;
  }

  /// Keeps what is on screen where it is as the played songs over what
  /// plays come and go: at rest the list stays at rest, among the played
  /// songs what plays stays put, and down in the list so does everything.
  void _keepPlace(_Deal deal, int count) {
    final rest = deal.rest(count);
    final now = deal.nowTop(count);
    final restWas = _restWas;
    final nowWas = _nowWas;
    _restWas = rest;
    _nowWas = now;
    final toRest = _toRest;
    _toRest = false;
    final position = _position;
    if (position is! _DeckScrollPosition || !position.hasPixels) return;
    if (restWas == null || nowWas == null) return;
    if (rest == restWas && now == nowWas && !toRest) return;
    final pixels = position.pixels;
    final double to;
    if (toRest || (pixels - restWas).abs() < 0.5) {
      to = rest;
    } else if (pixels < restWas) {
      to = math.max(0, math.min(pixels + now - nowWas, rest));
    } else {
      to = pixels + now - nowWas;
    }
    position.keepPlace(to - pixels);
  }

  // --- Carrying a played song out, to let go among what is next -----------

  /// A pointer went down on [entry]'s card, on its handle or not, which
  /// was [from] there on screen if it was a row.
  void _grasp(
    _Played entry,
    PointerDownEvent event, {
    required bool byHandle,
    Rect? from,
  }) {
    if (_carried != null || widget.pull == null) return;
    _grasped = entry;
    _graspedFrom = from;
    (byHandle ? _byHandle : _byMouse).addPointer(event);
  }

  /// Has [recognizer]'s drag carry what was grasped. Only the one that
  /// began it: the other, given the same pointer, gives up and says so.
  T _carrying<T extends DragGestureRecognizer>(T recognizer) {
    var mine = false;
    return recognizer
      ..onStart = (details) {
        final entry = _grasped;
        if (entry == null || _carried != null) return;
        mine = true;
        _carry(
          entry,
          details.globalPosition,
          _graspedFrom ?? details.globalPosition & Size.zero,
        );
      }
      ..onUpdate = (details) {
        if (mine) _carryTo(details.globalPosition);
      }
      ..onEnd = (_) {
        if (!mine) return;
        mine = false;
        _drop();
      }
      ..onCancel = () {
        if (!mine) return;
        mine = false;
        _drop(cancel: true);
      };
  }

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
    // Held at an end of the list, the list scrolls under it. While it is
    // still among the played songs, only at the list's foot: that puts
    // them back in the stack, and brings what is next up to it.
    final atFoot = layer != null && at.dy > layer.bottom - room;
    if (where.dy > foot || atFoot) {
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
    _scroller?.stopAutoScroll();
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
    _holeInRows = _count - entry.index <= _out + 0.5;
    _holeEdgesWere = math.min(_count, _shown);
    setState(() => _carried = null);
    if (!Motion.reduced(context)) _hole.reverse(from: 1);
    // Counted as the queue is with it taken out: it is from before there.
    ref.read(playbackProvider.notifier).moveInQueue(entry.index, to - 1);
  }

  void _play(int index) {
    // Gone back to, the deck is whole again around it.
    _toRest = true;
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
    final deal = _Deal.of(context, front: widget.front, spread: widget.spread);
    _deal = deal;
    _count = all.length;
    final position = Scrollable.maybeOf(context)?.position;
    _listenTo(position);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _saysWhereNowIs();
    });
    final controller = ref.read(playbackProvider.notifier);
    final now = ref.read(clockProvider)();
    String? agoOf(QueueItem item) => switch (controller.beganAt(item)) {
      final at? => agoInWords(now.difference(at)),
      null => null,
    };
    Widget card(
      _Played entry, {
      required double open,
      required double depth,
      required bool pressed,
    }) => _DeckCard(
      item: entry.item,
      open: open,
      lift: widget.spread ? 1 : 0,
      depth: depth,
      over: false,
      ago: agoOf(entry.item),
      onTap: pressed ? () => _play(entry.index) : null,
      menu: pressed
          ? (context) => queuedSongMenu(
              context,
              ref,
              entry.item,
              leaving: widget.leaving,
            )
          : null,
      // Whether there is anywhere to carry it is asked as it is picked
      // up: what draws it may not be there yet.
      onGrasp: pressed && widget.pull != null
          ? (event, {required byHandle, from}) =>
                _grasp(entry, event, byHandle: byHandle, from: from)
          : null,
    );
    // A row is made once for each time this is built, and not again for
    // every frame the list is scrolled through.
    final rows = <int, Widget>{};
    Widget row(int place) =>
        rows[place] ??= card(all[place], open: 1, depth: 0, pressed: true);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.md),
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: Listenable.merge([?position, _shift, _hole]),
          builder: (context, _) => _laid(
            deal: deal,
            all: all,
            current: current,
            position: position,
            card: card,
            row: row,
          ),
        ),
      ),
    );
  }

  /// The deck as it is with the list scrolled to where it is. The played
  /// songs out of the stack are rows where a list would have them, and do
  /// not move as it scrolls; the stack is laid out at the top of what
  /// shows, with the card that is leaving it part way to its row.
  Widget _laid({
    required _Deal deal,
    required List<_Played> all,
    required QueueItem current,
    required ScrollPosition? position,
    required Widget Function(
      _Played entry, {
      required double open,
      required double depth,
      required bool pressed,
    })
    card,
    required Widget Function(int place) row,
  }) {
    final count = all.length;
    final way = _shiftWay;
    final toGo = _toGo;
    final hole = _holeToGo;
    final ghost = _shiftGhost;
    _keepPlace(deal, count);
    final nowTop = deal.nowTop(count);
    if (count == 0 && way == 0 && hole == 0) {
      _out = 0;
      _nowFoot = nowTop + deal.frontHeight;
      return Padding(
        padding: EdgeInsets.only(top: deal.head),
        child: widget.front
            ? SizedBox(
                height: deal.frontHeight,
                child: _NowCard(item: current, leaving: widget.leaving),
              )
            : const SizedBox.shrink(),
      );
    }
    final rest = deal.rest(count);
    final pixels = position != null && position.hasPixels
        ? math.max(0.0, position.pixels)
        : rest;
    final viewport = position != null && position.hasViewportDimension
        ? position.viewportDimension
        : double.infinity;
    // How many are still in the stack: fewer, the further back the list is
    // scrolled.
    final settled = deal.leftAt(count, pixels);
    _out = count - settled;
    // At rest, and on down the list, all of them are in it.
    final resting = _out < 0.001;
    final whole = math.min(_shown, count).toDouble();
    // A place, where the deck moves one with what plays.
    final slides = ghost == null ? 0 : way;
    final double left;
    // How many edges of the stack show, and the room over it for its count.
    final double edges;
    final double room;
    // How much further back each card is than it will be, and how much
    // further down each row.
    final double behind;
    final double drift;
    if (resting) {
      // A song going behind what plays, or coming forward: every card is a
      // step from where it will be, and as many edges show as did. The
      // same where one was carried out of the stack: those behind it step
      // forward into its place.
      left = count.toDouble();
      edges =
          whole +
          (way == 0 ? 0 : (_edgesWere - whole) * toGo) +
          (_holeInRows ? 0 : (_holeEdgesWere - whole) * hole);
      room = count == 0 ? deal.top * math.max(toGo, hole) : deal.top;
      behind = -way * toGo;
      drift = 0;
    } else {
      // With rows out, what plays stays where it is and the rows move a
      // place instead: for the moment that takes, as many are in the stack
      // as were. The same where one was carried out of the rows, which
      // close up from over it as the stack gives them another.
      final wanted = settled - slides * toGo + (_holeInRows ? hole : 0);
      left = clampDouble(wanted, 0, count.toDouble());
      // With all of them in it already, they are a place further back.
      behind = math.max(0.0, wanted - left);
      edges = math.min(_shown.toDouble(), left);
      room = clampDouble(left, 0, 1) * deal.top;
      drift = slides * toGo * deal.pitch;
    }
    final out = count - left;
    // The stack goes with the list once that is scrolled on down.
    final stackTop = math.min(pixels, rest) + deal.head + room;
    final frontY = stackTop + edges * deal.edge;
    // Where what plays is: under the stack, or under the rows out of it.
    final nowAt = resting ? frontY : nowTop;
    _nowFoot = nowAt + deal.frontHeight;
    // With no card in front of them, the nearest is the front: all of its
    // edge shows, and the rest reach under the next's corners. Not once
    // there are rows, the first of which is the front.
    final lead = widget.front ? 0.0 : 1 - clampDouble(out, 0, 1);
    double insetAt(double depth) =>
        clampDouble(depth - lead, 0, math.max(0, edges)) * deal.inset;
    double topAt(double depth) =>
        stackTop + (edges - clampDouble(depth, 0, edges)) * deal.edge;
    double heightAt(double depth) => widget.front
        ? (widget.spread ? deal.edge + 30 : deal.frontHeight - 10)
        : deal.edge + 14 * clampDouble(depth - 1, 0, 1);

    final cards = <Widget>[];
    // Where the last of them is, for what it looked like playing to fade
    // from over it as it goes behind.
    Rect? last;
    // Oldest first, so that each is over the one before.
    for (var place = 0; place < count; place++) {
      final entry = all[place];
      // 1 is the last that played.
      final back = count - place;
      final older = hole > 0 && entry.index < _holeAt;
      final depth = back - out + behind + (!_holeInRows && older ? hole : 0);
      final faint = identical(_carried?.item, entry.item) ? 0.35 : 1.0;
      final double top;
      final double inset;
      final double height;
      final Widget child;
      if (resting || depth >= 1) {
        // In the stack: only as deep as shows.
        if (depth >= edges + 1 || depth <= -0.5) continue;
        top = topAt(depth);
        inset = insetAt(depth);
        height = heightAt(depth);
        child = Opacity(
          opacity:
              faint *
              (lead > 0 ? clampDouble(depth, 0, 1) : 1) *
              clampDouble(1 - (depth - edges), 0, 1),
          child: card(
            entry,
            open: 0,
            depth: clampDouble(depth, 0, math.max(0, edges)),
            pressed: widget.spread && depth > 0.5 && depth < edges + 0.5,
          ),
        );
      } else if (depth > 0) {
        // On its way out: from the nearest edge into the row over the rest.
        final come = 1 - depth;
        top = lerpDouble(frontY - deal.edge, frontY, come)!;
        inset = lerpDouble(insetAt(1), 0, come)!;
        height = lerpDouble(heightAt(1), deal.row, come)!;
        child = Opacity(
          opacity: faint,
          child: card(
            entry,
            open: come,
            depth: 1,
            pressed: widget.spread || come > 0.5,
          ),
        );
      } else {
        // Out: a row, where a list would have it.
        top =
            deal.head +
            place * deal.pitch +
            drift -
            (_holeInRows && older ? hole * deal.pitch : 0);
        // Not those the list has scrolled out of sight.
        if (top + deal.row < pixels - 48 || top > pixels + viewport + 48) {
          continue;
        }
        inset = 0;
        height = deal.row;
        child = Opacity(opacity: faint, child: row(place));
      }
      if (back == 1) last = Rect.fromLTWH(inset, top, 0, height);
      cards.add(
        Positioned(
          key: ValueKey(entry.index),
          top: top,
          left: inset,
          right: inset,
          height: height,
          child: child,
        ),
      );
    }

    // What is left in the stack once the one on its way out has gone.
    final int gone = math.min(count, (out - 0.001).ceil());
    final int shown = math.min(_shown, count - gone);
    final int more = count - gone - shown;
    final front = _NowCard(
      item: current,
      leaving: widget.leaving,
      // With rows out over it, pressed, it gathers them.
      onTap: _out > 0.5 ? _gather : null,
    );
    return SizedBox(
      height: nowAt + deal.frontHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          ...cards,
          // As it goes behind, what it looked like playing fades from over
          // it.
          if (widget.front && way == 1 && ghost != null && toGo > 0)
            if (last case final rect?)
              Positioned(
                top: rect.top,
                left: rect.left,
                right: rect.left,
                height: rect.height,
                child: IgnorePointer(
                  child: Opacity(
                    opacity: toGo,
                    child: _NowGhost(item: ghost, height: deal.frontHeight),
                  ),
                ),
              ),
          // A finger's tap on the stack brings more of it out.
          if (!widget.spread && left >= 1 && way == 0 && hole == 0)
            Positioned(
              top: stackTop - room,
              left: 0,
              right: 0,
              height: room + edges * deal.edge,
              child: Semantics(
                button: true,
                label: count == 1 ? '1 played song' : '$count played songs',
                hint: 'show more of them',
                onTap: _dealMore,
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _dealMore,
                ),
              ),
            ),
          // How many more there are.
          if (way == 0 && hole == 0 && left >= 1 && more > 0)
            Positioned(
              top: stackTop - deal.top,
              right: shown * deal.inset + Space.md,
              child: widget.spread
                  ? _Count(more, onTap: _dealMore)
                  : IgnorePointer(child: _Count(more)),
            ),
          // What was playing, as one comes forward in its place: down to
          // the head of what is next.
          if (widget.front && way == -1 && ghost != null && toGo > 0)
            Positioned(
              top: nowAt + (1 - toGo) * (deal.frontHeight + 48),
              left: 0,
              right: 0,
              height: deal.frontHeight,
              child: IgnorePointer(
                child: Opacity(
                  opacity: toGo,
                  child: _NowGhost(item: ghost, height: deal.frontHeight),
                ),
              ),
            ),
          // The edge it was, fading as it comes forward to play.
          if (way == -1 && resting && toGo > 0)
            Positioned(
              top: topAt(toGo),
              left: insetAt(toGo),
              right: insetAt(toGo),
              height: heightAt(toGo),
              child: IgnorePointer(
                child: Opacity(
                  opacity: toGo,
                  child: _DeckCard(
                    item: current,
                    open: 0,
                    lift: widget.spread ? 1 : 0,
                    depth: toGo,
                    over: false,
                    ago: null,
                    onTap: null,
                    menu: null,
                  ),
                ),
              ),
            ),
          // What plays: rising from what is next as the last goes behind,
          // or coming forward, out of the stack or from the row over it.
          if (widget.front)
            Positioned(
              top: way == 1
                  ? nowAt + toGo * deal.frontHeight * 0.9
                  : way == -1 && resting
                  ? topAt(toGo)
                  : slides == -1
                  ? nowAt - toGo * deal.pitch
                  : nowAt,
              left: way == -1 && resting ? insetAt(toGo) : 0,
              right: way == -1 && resting ? insetAt(toGo) : 0,
              height: deal.frontHeight,
              child: way == 1
                  ? Opacity(opacity: 1 - toGo, child: front)
                  : front,
            ),
        ],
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

/// The color a card of [item] is painted in: its cover's, dark enough for
/// light text, else the raised surface.
Color _cardColor(WidgetRef ref, BuildContext context, QueueItem item) {
  final art = item.art;
  final tint = art == null
      ? null
      : ref.watch(artColorsProvider(art)).value?.tint;
  return tint ?? ModuloColors.of(context).raised;
}

/// A played song's card, anywhere between an edge in the stack and a row
/// out of it: its cover and names grow from the one into the other.
/// Lifted, an edge shows its cover and when it played. A row, or a lifted
/// edge, plays from there when pressed, and has a handle to carry it by.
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
    this.onGrasp,
  });

  final QueueItem item;

  /// How far out of the stack it is, 1 a row; and how far the stack is
  /// lifted, 1 where each card of it shows its name.
  final double open;
  final double lift;

  /// How far back it is in the stack: 1 just behind what plays, and
  /// between places as it goes from one to the next.
  final double depth;

  /// It can be picked up, by its handle or with a mouse anywhere on it:
  /// told of a pointer going down on either, and where it is on screen
  /// then if it is a row. What is done with the pointer from there is not
  /// the card's to do.
  final void Function(
    PointerDownEvent event, {
    required bool byHandle,
    Rect? from,
  })?
  onGrasp;

  /// Marked out among the others.
  final bool over;
  final String? ago;
  final VoidCallback? onTap;
  final MenuEntries? menu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final base = _cardColor(ref, context, item);
    // Where it is on screen, as it is picked up: not said in the stack,
    // where most of it is under the next.
    Rect? here() => open > 0.5 ? _rectOf(context) : null;
    final onGrasp = this.onGrasp;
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
          child: ExcludeSemantics(
            child: FittedBox(
              child: ArtImage(
                source: item.art,
                size: 38,
                icon: Icons.music_note,
              ),
            ),
          ),
        ),
        SizedBox(width: lerpDouble(Space.sm, Space.md, open)),
        Expanded(
          // Named as a whole by what holds it.
          child: ExcludeSemantics(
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
        ),
        if (open == 0 && lift > 0 && ago != null)
          ExcludeSemantics(
            child: Opacity(
              opacity: lift,
              child: Text(
                ago,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: Colors.white.withValues(alpha: 0.6),
                ),
              ),
            ),
          ),
        // What a finger picks it up by, as a row of what is next has.
        if (onGrasp != null && (open > 0.5 || lift > 0.5))
          Tooltip(
            message: 'Drag into Up next',
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) =>
                  onGrasp(event, byHandle: true, from: here()),
              child: Padding(
                // Small enough for the edge of a card, on one.
                padding: EdgeInsets.fromLTRB(8, 7 * open, 0, 7 * open),
                child: Icon(
                  Icons.drag_handle,
                  size: lerpDouble(20, 24, open),
                  color: colors.textSecondary,
                ),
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
      // What is drawn on it is left out of what is read, each part where
      // it is, rather than all of it here: its handle says what it is when
      // pointed at, which needs this to be there to say it under.
      child: Semantics(
        container: true,
        button: true,
        label: [
          'Play ${item.track.title}',
          ?ago == null ? null : 'played $ago',
        ].join(', '),
        child: card,
      ),
    );
    if (onGrasp == null) return row;
    // With a mouse, a drag anywhere on it carries it.
    return Listener(
      onPointerDown: (event) => onGrasp(event, byHandle: false, from: here()),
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
  const _Count(this.more, {this.onTap});

  final int more;

  /// For a mouse, it is what is clicked to bring more of them out.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    final onTap = this.onTap;
    final text = Text(
      '+$more',
      style: Theme.of(context).textTheme.labelSmall
          ?.copyWith(color: colors.textSecondary, fontWeight: FontWeight.w700),
    );
    // As tall as its words, where those are set large: at a fixed height
    // they would be cut off.
    final scaler = MediaQuery.textScalerOf(context);
    final chip = Container(
      constraints: BoxConstraints(minWidth: scaler.scale(26), minHeight: 20),
      padding: EdgeInsets.symmetric(horizontal: scaler.scale(6)),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.selected,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors.panel, width: 2),
      ),
      child: onTap == null
          ? text
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                text,
                Icon(
                  Icons.expand_more,
                  size: scaler.scale(12),
                  color: colors.textSecondary,
                ),
              ],
            ),
    );
    if (onTap == null) return chip;
    return Semantics(
      button: true,
      label: more == 1 ? '1 more played song' : '$more more played songs',
      hint: 'show more of them',
      onTap: onTap,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: chip,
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

  /// With played songs out over it, what gathers them back.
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
