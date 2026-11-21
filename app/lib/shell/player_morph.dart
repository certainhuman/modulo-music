import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/tokens.dart';

// On a phone the full player is the mini player grown: its card widens and
// rises to fill the screen, its cover grows into the large one, the title
// and who made it go to their places under it, and everything else the
// full player has spreads out from the card and fades in. Going back is
// the same in reverse.
//
// One number says how far that has gone, from 0, the mini player, to 1,
// the full player. A finger moves it directly; let go, a spring takes it
// the rest of the way, at the pace the finger left it.
//
// Nothing here lays anything out again as that number changes. Each piece
// is where the full player has it, and is painted moved, scaled and faded
// from there, by places read as the frame is painted. So a frame of it
// costs little, and nothing is a frame behind.

/// The mini player's card, wherever the phone's shell has it: what the
/// full player grows out of, and goes back into.
final miniPlayerCard = GlobalKey(debugLabel: 'the mini player\'s card');

/// How far the phone's full player has grown out of the mini player, for
/// everything in it that moves as it does, and what a finger takes hold of
/// to move it.
class PlayerMorph extends InheritedWidget {
  const PlayerMorph({
    super.key,
    required this.progress,
    required this.hold,
    required this.usable,
    required super.child,
  });

  /// From 0, the mini player, to 1, the full player.
  final Animation<double> progress;

  final PlayerHold hold;

  /// Whether the player can be used once it is nearly up. Not while it is
  /// only on its way under a finger, before it is a page.
  final bool usable;

  static PlayerMorph? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PlayerMorph>();

  @override
  bool updateShouldNotify(PlayerMorph oldWidget) =>
      progress != oldWidget.progress ||
      hold != oldWidget.hold ||
      usable != oldWidget.usable;
}

/// What a finger has hold of when it moves the player between the mini
/// player and the full one.
abstract interface class PlayerHold {
  /// Whether it is on its way somewhere by itself, with no finger on it.
  bool get settling;

  /// Takes hold of it, stopping it where it is. Whether it could.
  bool take();

  /// Moves it with the finger: [up] in logical pixels, less than nothing
  /// for down.
  void dragBy(double up);

  /// Puts it [share] of the way up.
  void moveTo(double share);

  /// The finger has let go, moving up at [speed] logical pixels a second:
  /// it goes on to where it was heading.
  void letGo({required double speed});

  /// The finger has let go without having moved it: it goes on to where it
  /// was going before.
  void resume();

  /// Lets go of it and sends it all the way up, or down and away.
  void send({required bool open});
}

/// Whether a player let go [share] of the way up, moving up at [speed]
/// logical pixels a second, is on its way up rather than down: a flick
/// decides, and otherwise which end it is nearer.
bool headedUp(double speed, double share) =>
    speed.abs() > Motion.flick ? speed > 0 : share > 0.5;

/// How far a finger moves to take the player all the way: from the top of
/// the mini player to the top of the screen, so that the top of the player
/// stays under the finger.
double morphTravel(NavigatorState stage) {
  final box = stage.context.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return 1;
  final card = _miniPlayerCard();
  if (card != null && card.attached) {
    final top =
        card.localToGlobal(Offset.zero).dy - box.localToGlobal(Offset.zero).dy;
    if (top > 0) return top;
  }
  return box.size.height > 0 ? box.size.height : 1;
}

RenderBox? _miniPlayerCard() {
  final box = miniPlayerCard.currentContext?.findRenderObject();
  return box is RenderBox && box.attached && box.hasSize ? box : null;
}

/// Where the mini player's card is within [stage], as last laid out;
/// `null` with no mini player.
Rect? miniPlayerCardIn(RenderObject? stage) {
  final card = _miniPlayerCard();
  if (card == null || stage is! RenderBox || !stage.attached) return null;
  final at = card.localToGlobal(Offset.zero) - stage.localToGlobal(Offset.zero);
  return at & card.size;
}

final _spring = SpringDescription.withDampingRatio(mass: 1, stiffness: 450);

/// The spring that takes the player from [from] to [to], [velocity] being
/// how fast it is going already, in shares of the way a second. It slows
/// into place without going past.
Simulation playerSpring({
  required double from,
  required double to,
  double velocity = 0,
}) {
  // Aimed a hair past its end, which it then reaches, rather than nearing
  // it for ever.
  const hair = 0.004;
  return SpringSimulation(
    _spring,
    from,
    to >= from ? to + hair : to - hair,
    velocity,
    tolerance: const Tolerance(distance: hair, velocity: double.infinity),
  );
}

/// Moves the player by a finger and, let go, by a spring from where the
/// finger left it: shared by the player on its way up before it is a page
/// and by the page itself.
mixin PlayerCarrying implements PlayerHold {
  /// What says how far up it is; `null` when there is nothing to move.
  AnimationController? get carried;

  /// The navigator it is shown in.
  NavigatorState? get stage;

  /// Whether a finger may take it now.
  bool get takeable => true;

  /// It has come to rest all the way up, or all the way down.
  void arrived({required bool open});

  bool _held = false;
  bool _opens = true;
  VoidCallback? _watch;

  /// Whether a finger has it.
  bool get held => _held;

  @override
  bool get settling => !_held && (carried?.isAnimating ?? false);

  @override
  bool take() {
    final carried = this.carried;
    if (carried == null || !takeable) return false;
    _unwatch();
    carried.stop();
    _held = true;
    return true;
  }

  @override
  void dragBy(double up) {
    final carried = this.carried;
    final stage = this.stage;
    if (!_held || carried == null || stage == null) return;
    moveTo(carried.value + up / morphTravel(stage));
  }

  @override
  void moveTo(double share) {
    if (_held) carried?.value = share.clamp(0.0, 1.0);
  }

  @override
  void letGo({required double speed}) {
    final carried = this.carried;
    if (!_held || carried == null) return;
    settle(open: headedUp(speed, carried.value), speed: speed);
  }

  @override
  void resume() {
    if (_held) settle(open: _opens);
  }

  @override
  void send({required bool open}) => settle(open: open);

  /// Sends it the rest of the way up, or down, from where it is and at the
  /// [speed] it has, in logical pixels a second upwards. A finger can take
  /// it again on the way.
  void settle({required bool open, double speed = 0}) {
    final carried = this.carried;
    final stage = this.stage;
    if (carried == null || stage == null) return;
    _unwatch();
    _held = false;
    _opens = open;
    final to = open ? 1.0 : 0.0;
    if (carried.value == to) return arrived(open: open);
    void there() {
      if (carried.value != to) return;
      _unwatch();
      // At rest there, which also says it is all the way up, or gone.
      carried.value = to;
      // Not from within its own tick: arriving may be the end of it.
      scheduleMicrotask(() {
        if (!_held &&
            identical(this.carried, carried) &&
            !carried.isAnimating &&
            carried.value == to) {
          arrived(open: open);
        }
      });
    }

    _watch = there;
    carried.addListener(there);
    // Always as one going up, even on its way down: one going down is
    // taken to be leaving, and no longer hears of fingers.
    carried.animateWith(
      playerSpring(
        from: carried.value,
        to: to,
        velocity: speed / morphTravel(stage),
      ),
    );
  }

  /// Stops waiting for it to arrive, as when something else takes it over.
  void letBe() {
    _unwatch();
    _held = false;
  }

  void _unwatch() {
    final watch = _watch;
    _watch = null;
    if (watch != null) carried?.removeListener(watch);
  }
}

/// What travels between the mini player and the full one, and has a place
/// in each.
enum MorphPiece {
  /// In the mini player's likeness: the cover, and beside it the title
  /// over who made it.
  smallCover,
  smallNames,

  /// In the full player: the cover, and under it the title over who made
  /// it and what it is on.
  cover,
  names,
}

/// Where the pieces of the morph are, for each other to find as a frame is
/// painted, when all of them have been laid out.
class MorphPlaces {
  RenderBox? _frame;
  final _pieces = <MorphPiece, RenderBox>{};

  /// Where [box] lies in the full player's frame, as laid out, with
  /// nothing of its own moving it; `null` if that cannot be told.
  Rect? of(RenderBox? box) {
    final frame = _frame;
    if (frame == null || box == null) return null;
    if (!frame.attached || !box.attached || !box.hasSize) return null;
    return MatrixUtils.transformRect(
      box.getTransformTo(frame),
      Offset.zero & box.size,
    );
  }

  Rect? at(MorphPiece piece) => of(_pieces[piece]);

  /// The mini player's card in the frame, or the foot of the frame with
  /// no mini player to come out of.
  Rect? card() {
    final frame = _frame;
    if (frame == null || !frame.attached || !frame.hasSize) return null;
    return miniPlayerCardIn(frame) ??
        Rect.fromLTWH(0, frame.size.height, frame.size.width, 0);
  }

  Size? get size => _frame?.size;

  /// The shape of the player [t] of the way up: [rect], all it covers,
  /// down to the foot of the screen, and [foot], how far down it is solid
  /// at first, which is the foot of the mini player's card. Its top goes
  /// up with the finger; its sides go [out] to the edges of the screen,
  /// quickly at first and slowing to a stop there. What is under [foot]
  /// does not move at all: it fades in, and is all there by
  /// [MorphFrame.filled] (see [MorphFrame.belowAt]).
  ({Rect rect, double foot, double out})? shape(double t) {
    final card = this.card();
    final size = this.size;
    if (card == null || size == null) return null;
    final whole = Offset.zero & size;
    final short = 1 - (t / MorphFrame.filled).clamp(0.0, 1.0);
    final out = 1 - short * short;
    return (
      rect: Rect.fromLTRB(
        lerpDouble(card.left, whole.left, out)!,
        lerpDouble(card.top, whole.top, t)!,
        lerpDouble(card.right, whole.right, out)!,
        whole.bottom,
      ),
      foot: card.bottom,
      out: out,
    );
  }
}

/// The full player's frame as it grows out of the mini player's card: the
/// card's colour and shape at first, the whole screen in the end, with
/// what is behind dimmed as it grows. [child] is drawn within that shape.
///
/// Its top goes up with the finger, and its sides go out to the edges of
/// the screen over the first part of the way. Under the mini player's
/// card, down to the foot of the screen, it does not grow: it fades in
/// over that first part of the way, and on the way back fades out to
/// leave the card's own foot.
class MorphFrame extends SingleChildRenderObjectWidget {
  const MorphFrame({
    super.key,
    required this.progress,
    required this.places,
    required this.tint,
    required this.ground,
    this.onCard,
    super.child,
  });

  /// How far up the player is when its sides have reached the edges of
  /// the screen, and what is under the mini player's card is all there.
  static const filled = 0.35;

  /// How much of the player shows under the foot of the mini player's
  /// card when it is [t] of the way up: none in the mini player, all of it
  /// from [filled].
  static double belowAt(double t) =>
      Curves.easeInOut.transform((t / filled).clamp(0.0, 1.0));

  /// How far up the player is when its colour has come to fade all the way
  /// down into the ground, as the full player's does. Below that it draws
  /// towards the one colour of the mini player's card: only near the mini
  /// player, so that for most of the way the player keeps its own look.
  static const shaded = 0.2;

  /// How much of the fade down into the ground the player has when it is
  /// [t] of the way up: none in the mini player, all of it from [shaded].
  static double shadeAt(double t) =>
      Curves.easeInOut.transform((t / shaded).clamp(0.0, 1.0));

  final Animation<double> progress;
  final MorphPlaces places;

  /// The cover's colour, which the card is and the player fades down from.
  final Color tint;

  /// What the foot of the player fades into.
  final Color ground;

  /// Told where the mini player's card is, or that there is none, when a
  /// frame finds that changed.
  final ValueChanged<Rect?>? onCard;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMorphFrame(
    progress: progress,
    places: places,
    tint: tint,
    ground: ground,
    onCard: onCard,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    // ignore: library_private_types_in_public_api
    covariant _RenderMorphFrame renderObject,
  ) {
    renderObject
      ..progress = progress
      ..places = places
      ..tint = tint
      ..ground = ground
      ..onCard = onCard;
  }
}

/// Repaints as [progress] changes.
abstract class _RenderMoving extends RenderProxyBox {
  _RenderMoving({required this._progress, required this.places});

  MorphPlaces places;

  Animation<double> get progress => _progress;
  Animation<double> _progress;
  set progress(Animation<double> value) {
    if (identical(value, _progress)) return;
    if (attached) _progress.removeListener(moved);
    _progress = value;
    if (attached) value.addListener(moved);
    moved();
  }

  /// The player has moved, and this with it.
  @protected
  void moved() {
    markNeedsPaint();
    // Where it is drawn is where assistive technology is told it is.
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _progress.addListener(moved);
  }

  @override
  void detach() {
    _progress.removeListener(moved);
    super.detach();
  }
}

class _RenderMorphFrame extends _RenderMoving {
  _RenderMorphFrame({
    required super.progress,
    required super.places,
    required this._tint,
    required this._ground,
    this.onCard,
  });

  ValueChanged<Rect?>? onCard;

  Color get tint => _tint;
  Color _tint;
  set tint(Color value) {
    if (value == _tint) return;
    _tint = value;
    markNeedsPaint();
  }

  Color get ground => _ground;
  Color _ground;
  set ground(Color value) {
    if (value == _ground) return;
    _ground = value;
    markNeedsPaint();
  }

  Rect? _mini;
  bool _told = false;

  // Nothing in it is moved by this, only drawn within its shape.
  @override
  void moved() => markNeedsPaint();

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    places._frame = this;
  }

  @override
  void detach() {
    if (identical(places._frame, this)) places._frame = null;
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final t = progress.value;
    final whole = Offset.zero & size;
    final mini = miniPlayerCardIn(this);
    if (!_told || mini != _mini) {
      _told = true;
      _mini = mini;
      // Once the frame is done: it is being painted now.
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (attached) onCard?.call(mini);
      });
    }
    final (rect: shape, :foot, :out) =
        places.shape(t) ?? (rect: whole, foot: whole.bottom, out: 1.0);
    final fill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [tint, Color.lerp(tint, ground, MorphFrame.shadeAt(t))!],
      ).createShader(shape.shift(offset));
    if (t >= 1) {
      layer = null;
      context.canvas.drawRect(whole.shift(offset), fill);
      super.paint(context, offset);
      return;
    }
    if (t > 0) {
      context.canvas.drawRect(
        whole.shift(offset),
        Paint()..color = Color.fromRGBO(0, 0, 0, 0.5 * t),
      );
    }
    // The card's corners, rounder on the way.
    final corner = Radius.circular(
      Radii.card * (1 - t) + 4 * Radii.sheet * t * (1 - t),
    );
    // All it covers, square at the foot of the screen.
    final rounded = RRect.fromRectAndCorners(
      shape,
      topLeft: corner,
      topRight: corner,
    );
    final below = MorphFrame.belowAt(t);
    if (below < 1) {
      // Under the card's foot it is only as much there as it has faded
      // in. Over that, the card itself, with its own foot and corners.
      if (below > 0) {
        context.canvas.drawRRect(
          rounded.shift(offset),
          Paint()
            ..shader = fill.shader
            ..color = Color.fromRGBO(0, 0, 0, below),
        );
      }
      final card = RRect.fromRectAndRadius(
        Rect.fromLTRB(shape.left, shape.top, shape.right, foot),
        corner,
      );
      context.canvas.drawRRect(card.shift(offset), fill);
    } else {
      context.canvas.drawRRect(rounded.shift(offset), fill);
    }
    layer = context.pushClipRRect(
      needsCompositing,
      offset,
      shape,
      rounded,
      super.paint,
      oldLayer: layer is ClipRRectLayer ? layer! as ClipRRectLayer : null,
    );
  }
}

/// A piece of the morph with a place of its own: [piece], which travels to
/// or from where [other] is. With [lands] it is the one in the full
/// player, in its own place once the player is up and drawn on its way
/// there until then; without, the one in the mini player's likeness, drawn
/// leaving for the other's place. With no [other], it only marks a place.
class MorphFlight extends SingleChildRenderObjectWidget {
  const MorphFlight({
    super.key,
    required this.progress,
    required this.places,
    required this.piece,
    this.other,
    this.lands = true,
    this.grows,
    this.corners,
    this.beside,
    super.child,
  });

  /// How far up the player is while what goes [beside] a picture is still
  /// beside it, and from where on it is under it: between the two it goes
  /// from one place to the other.
  static const stillBeside = 0.3;
  static const under = 0.5;

  final Animation<double> progress;
  final MorphPlaces places;
  final MorphPiece piece;
  final MorphPiece? other;
  final bool lands;

  /// How many times larger it is drawn in the full player than in the mini
  /// player, as text of one size becoming text of another. Left out, the
  /// two places' widths say.
  final double? grows;

  /// How round its corners look in the mini player and in the full one,
  /// if it is cut to them on the way: its own are scaled with it.
  final (double, double)? corners;

  /// The picture it is beside in the mini player and under in the full
  /// one, as each of those has it, if it keeps to that picture on the way
  /// rather than going straight. From the mini player it stays beside the
  /// picture, level with its middle, as the picture grows, going at the
  /// picture's pace; it goes under the picture once there is room there,
  /// and stays under it from then on.
  final (MorphPiece, MorphPiece)? beside;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFlight(
    progress: progress,
    places: places,
    piece: piece,
    other: other,
    lands: lands,
    grows: grows,
    corners: corners,
    beside: beside,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    // ignore: library_private_types_in_public_api
    covariant _RenderFlight renderObject,
  ) {
    renderObject
      ..progress = progress
      ..places = places
      ..piece = piece
      ..other = other
      ..lands = lands
      ..grows = grows
      ..corners = corners
      ..beside = beside;
  }
}

class _RenderFlight extends _RenderMoving {
  _RenderFlight({
    required super.progress,
    required super.places,
    required this._piece,
    required this.other,
    required this.lands,
    required this.grows,
    required this.corners,
    required this.beside,
  });

  MorphPiece? other;
  bool lands;
  double? grows;
  (double, double)? corners;
  (MorphPiece, MorphPiece)? beside;

  MorphPiece get piece => _piece;
  MorphPiece _piece;
  set piece(MorphPiece value) {
    if (value == _piece) return;
    if (attached) _leave();
    _piece = value;
    if (attached) places._pieces[value] = this;
  }

  void _leave() {
    if (identical(places._pieces[_piece], this)) places._pieces.remove(_piece);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    places._pieces[_piece] = this;
  }

  @override
  void detach() {
    _leave();
    super.detach();
  }

  /// How round its corners are cut, where it is drawn now.
  double? _corner;
  final _cut = LayerHandle<ClipRRectLayer>();

  /// As last worked out: what it goes by when its place cannot be read.
  Matrix4? _last;

  /// How it is drawn away from its place now; `null` in it. Worked out
  /// each time it is asked for, from where things lie: it may be asked
  /// where it is, by a finger or by assistive technology, while it is
  /// faded out and so not painted at all.
  Matrix4? _moved() {
    // While things are being laid out there are no places to read.
    if (owner?.debugDoingLayout ?? false) return _last;
    _corner = null;
    final other = this.other;
    final t = progress.value;
    if (other == null || (lands ? t >= 1 : t <= 0)) return _last = null;
    final here = places.of(this);
    final there = places.at(other);
    if (here == null || there == null) return _last = null;
    if (here.width <= 0 || there.width <= 0) return _last = null;
    final from = lands ? there : here;
    final to = lands ? here : there;
    final grows = this.grows ?? to.width / from.width;
    // How large the one from the mini player is drawn. The full player's,
    // which is `grows` times that by nature, is drawn as large as it.
    final straight = lerpDouble(1, grows, t)!;
    final kept = _byPicture(from, to, t, straight);
    final at = kept?.at ?? Offset.lerp(from.topLeft, to.topLeft, t)!;
    final small = kept?.small ?? straight;
    final scale = lands ? small / grows : small;
    final corners = this.corners;
    if (corners != null) {
      _corner = lerpDouble(corners.$1, corners.$2, t)! / scale;
    }
    return _last = Matrix4.translationValues(
      at.dx - here.left,
      at.dy - here.top,
      0,
    )..scaleByDouble(scale, scale, 1, 1);
  }

  /// How it is drawn now: moved [by] this much from its place, as seen in
  /// the frame, and [scale] times its size, from its top left corner.
  ({Offset by, double scale})? get drawn {
    final moved = _moved();
    if (moved == null) return null;
    final by = moved.getTranslation();
    return (by: Offset(by.x, by.y), scale: moved.storage[0]);
  }

  /// Where it is on its way [from] beside a picture [to] under it, and how
  /// large the mini player's one is drawn there, [straight] being how
  /// large it would be on a straight path. `null` if it keeps to no
  /// picture, or the picture is not travelling.
  ({Offset at, double small})? _byPicture(
    Rect from,
    Rect to,
    double t,
    double straight,
  ) {
    final beside = this.beside;
    if (beside == null) return null;
    final small = places.at(beside.$1);
    final large = places.at(beside.$2);
    if (small == null || large == null) return null;
    if (small.width <= 0 || large.width <= 0 || from.width <= 0) return null;
    final picture = Rect.lerp(small, large, t)!;

    // Under the picture: as far from it as the picture is large.
    final size = picture.width / large.width;
    final under = Offset(
      picture.left + (to.left - large.left) * size,
      picture.bottom + (to.top - large.bottom) * size,
    );

    // Beside the picture: level with its middle as it is in the mini
    // player, and no larger than leaves it within the player's edge.
    final gap = from.left - small.right;
    final edge = places.shape(t)?.rect.right ?? double.infinity;
    final room = edge - _fromTheEdge - picture.right - gap;
    final fits = (room / from.width).clamp(_smallest, straight);
    final besides = Offset(
      picture.right + gap * fits,
      picture.center.dy +
          (from.center.dy - small.center.dy) * fits -
          from.height * fits / 2,
    );

    final along = Curves.easeInOut.transform(
      ((t - MorphFlight.stillBeside) /
              (MorphFlight.under - MorphFlight.stillBeside))
          .clamp(0.0, 1.0),
    );
    return (
      at: Offset.lerp(besides, under, along)!,
      small: lerpDouble(fits, straight, along)!,
    );
  }

  /// What is kept clear between it and the player's edge while it is
  /// beside a picture, and the least it is shrunk to for that.
  static const _fromTheEdge = Space.lg;
  static const _smallest = 0.8;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    final moved = _moved();
    if (moved == null) {
      layer = null;
      _cut.layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      moved,
      _paintCut,
      oldLayer: layer is TransformLayer ? layer! as TransformLayer : null,
    );
  }

  void _paintCut(PaintingContext context, Offset offset) {
    final corner = _corner;
    if (corner == null) {
      _cut.layer = null;
      super.paint(context, offset);
      return;
    }
    final bounds = Offset.zero & size;
    _cut.layer = context.pushClipRRect(
      needsCompositing,
      offset,
      bounds,
      RRect.fromRectAndRadius(bounds, Radius.circular(corner)),
      super.paint,
      oldLayer: _cut.layer,
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final moved = _moved();
    if (moved != null) transform.multiply(moved);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: _moved(),
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );

  @override
  void dispose() {
    _cut.layer = null;
    super.dispose();
  }
}

/// A part of the full player with no place in the mini player. It spreads
/// out from the card to where it belongs, keeping its share of the way
/// down the player as the player grows; or, if it [follows] a piece that
/// travels, it keeps its place by that piece, as far from it as the piece
/// is large, so that the two never run into each other.
///
/// Or a part of the mini player's likeness with no place in the full
/// player, which [follows] one that has, only [level] with it: up and
/// down as that goes, and not to the side.
class MorphSpread extends SingleChildRenderObjectWidget {
  const MorphSpread({
    super.key,
    required this.progress,
    required this.places,
    this.follows,
    this.level = false,
    super.child,
  });

  final Animation<double> progress;
  final MorphPlaces places;
  final MorphPiece? follows;
  final bool level;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSpread(
    progress: progress,
    places: places,
    follows: follows,
    level: level,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    // ignore: library_private_types_in_public_api
    covariant _RenderSpread renderObject,
  ) {
    renderObject
      ..progress = progress
      ..places = places
      ..follows = follows
      ..level = level;
  }
}

class _RenderSpread extends _RenderMoving {
  _RenderSpread({
    required super.progress,
    required super.places,
    required this.follows,
    required this.level,
  });

  MorphPiece? follows;
  bool level;

  Offset _last = Offset.zero;

  /// How far from its place it is drawn now.
  Offset _shift() {
    if (owner?.debugDoingLayout ?? false) return _last;
    final t = progress.value;
    if (t >= 1) return _last = Offset.zero;
    final here = places.of(this);
    final led = places._pieces[follows];
    if (here != null && led is _RenderFlight) {
      final lead = places.of(led);
      final drawn = led.drawn;
      if (lead == null || drawn == null) return _last = Offset.zero;
      if (level) return _last = Offset(0, drawn.by.dy);
      return _last =
          drawn.by + (here.topLeft - lead.topLeft) * (drawn.scale - 1);
    }
    final card = places.card();
    final whole = places.size;
    if (here == null || card == null || whole == null || whole.isEmpty) {
      return _last = Offset.zero;
    }
    final start = Offset(
      card.left + here.left / whole.width * card.width,
      card.top + here.top / whole.height * card.height,
    );
    return _last = (start - here.topLeft) * (1 - t);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child != null) context.paintChild(child, offset + _shift());
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final shift = _shift();
    transform.translateByDouble(shift.dx, shift.dy, 0, 1);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintOffset(
        offset: _shift(),
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );
}

/// Keeps fingers off [child] until the player is nearly up, and all the
/// while it is not [usable]: what is on its way is to look at.
class MorphGate extends SingleChildRenderObjectWidget {
  const MorphGate({
    super.key,
    required this.progress,
    required this.usable,
    super.child,
  });

  /// How far up the player has to be before it is used.
  static const open = 0.9;

  final Animation<double> progress;
  final bool usable;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderGate(progress: progress, usable: usable);

  @override
  void updateRenderObject(
    BuildContext context,
    // ignore: library_private_types_in_public_api
    covariant _RenderGate renderObject,
  ) {
    renderObject
      ..progress = progress
      ..usable = usable;
  }
}

class _RenderGate extends RenderProxyBox {
  _RenderGate({required this.progress, required this.usable});

  Animation<double> progress;
  bool usable;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      usable &&
      progress.value >= MorphGate.open &&
      super.hitTest(result, position: position);
}
