import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/tokens.dart';

/// Has a mouse wheel's turns glide a list to where they send it, everywhere
/// in the app, where Flutter would jump it there in one step. A turn while
/// it glides adds to where it is heading.
///
/// Only a wheel glides. A touchpad, a finger, the scroll bar and the keys
/// move a list as they always have, and so does a wheel for someone who asks
/// for less motion.
///
/// It wraps the app's own behavior, and keeps wrapping what [copyWith] makes
/// of it, as for a list that does without its scroll bar, so that no list is
/// left out.
class GlidingScrollBehavior implements ScrollBehavior {
  const GlidingScrollBehavior([this.inner = const MaterialScrollBehavior()]);

  /// Everything but the wheel's glide.
  final ScrollBehavior inner;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final built = inner.buildScrollbar(context, child, details);
    // Called by the scrollable itself, with its own context.
    final scrollable = context is StatefulElement ? context.state : null;
    if (scrollable is! ScrollableState) return built;
    return _WheelGlide(
      scrollable: scrollable,
      axisModifiers: pointerAxisModifiers,
      enabled: !Motion.reduced(context),
      child: built,
    );
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => inner.buildOverscrollIndicator(context, child, details);

  @override
  ScrollBehavior copyWith({
    bool? scrollbars,
    bool? overscroll,
    Set<PointerDeviceKind>? dragDevices,
    MultitouchDragStrategy? multitouchDragStrategy,
    Set<LogicalKeyboardKey>? pointerAxisModifiers,
    ScrollPhysics? physics,
    TargetPlatform? platform,
    ScrollViewKeyboardDismissBehavior? keyboardDismissBehavior,
  }) => GlidingScrollBehavior(
    inner.copyWith(
      scrollbars: scrollbars,
      overscroll: overscroll,
      dragDevices: dragDevices,
      multitouchDragStrategy: multitouchDragStrategy,
      pointerAxisModifiers: pointerAxisModifiers,
      physics: physics,
      platform: platform,
      keyboardDismissBehavior: keyboardDismissBehavior,
    ),
  );

  @override
  Set<PointerDeviceKind> get dragDevices => inner.dragDevices;

  @override
  Set<LogicalKeyboardKey> get pointerAxisModifiers =>
      inner.pointerAxisModifiers;

  @override
  MultitouchDragStrategy getMultitouchDragStrategy(BuildContext context) =>
      inner.getMultitouchDragStrategy(context);

  @override
  TargetPlatform getPlatform(BuildContext context) =>
      inner.getPlatform(context);

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      inner.getScrollPhysics(context);

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) => inner.getKeyboardDismissBehavior(context);

  @override
  GestureVelocityTrackerBuilder velocityTrackerBuilder(BuildContext context) =>
      inner.velocityTrackerBuilder(context);

  @override
  bool shouldNotify(covariant ScrollBehavior oldDelegate) =>
      oldDelegate is! GlidingScrollBehavior ||
      oldDelegate.inner.runtimeType != inner.runtimeType ||
      inner.shouldNotify(oldDelegate.inner);
}

/// A list of its own kind that a wheel still glides, and that says where a
/// turn sends it: [delta] on from [from], as any list goes, or wherever it
/// is to come to rest instead.
abstract interface class WheelGlided {
  double wheelTo(double from, double delta);
}

/// Glides [position] to [pixels] as a wheel's turn does, for a list that
/// something pressed sends somewhere: what is under the pointer keeps
/// answering it on the way, where a list sent there any other way would
/// stop answering until it arrived.
void glideTo(ScrollPosition position, double pixels) {
  if (position is! ScrollPositionWithSingleContext || !position.hasPixels) {
    return;
  }
  if (_Glide.of(position) case final gliding?) {
    gliding.head(pixels);
  } else {
    position.beginActivity(_Glide.to(position, pixels));
  }
}

/// Lets a wheel's turns over [scrollable] glide it.
class _WheelGlide extends SingleChildRenderObjectWidget {
  const _WheelGlide({
    required this.scrollable,
    required this.axisModifiers,
    required this.enabled,
    required super.child,
  });

  final ScrollableState scrollable;

  /// The keys that turn a wheel's turn sideways, as for the scrollable.
  final Set<LogicalKeyboardKey> axisModifiers;

  /// Off for someone who asks for less motion: the scrollable then takes
  /// every turn itself, at once.
  final bool enabled;

  @override
  _RenderWheelGlide createRenderObject(BuildContext context) =>
      _RenderWheelGlide(scrollable, axisModifiers, enabled);

  @override
  void updateRenderObject(BuildContext context, _RenderWheelGlide glide) {
    glide
      ..scrollable = scrollable
      ..axisModifiers = axisModifiers
      ..enabled = enabled;
  }
}

class _RenderWheelGlide extends RenderProxyBox {
  _RenderWheelGlide(this.scrollable, this.axisModifiers, this.enabled);

  ScrollableState scrollable;
  Set<LogicalKeyboardKey> axisModifiers;
  bool enabled;

  /// How far a turn has to go to be a wheel's: a touchpad that the system
  /// passes off as a wheel goes a few pixels at a time, and stays as direct
  /// as it is. A notch goes about 33 to 100 on Windows, depending on its
  /// settings and the display's scale, 53 on Linux and 40 on a Mac.
  static const _notch = 16.0;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!enabled) return super.hitTest(result, position: position);
    if (!size.contains(position)) return false;
    // Ahead of everything in it, the scrollable's own handling of the wheel
    // among them, so that this hears a turn first: a scrollable takes a
    // turn the moment it hears of it, and would jump.
    final entry = _GlideEntry(this, position);
    result.add(entry);
    return entry.reached = hitTestChildren(result, position: position);
  }

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    if (event is PointerScrollEvent && entry is _GlideEntry && entry.reached) {
      _Turn.offer(event, this);
    }
  }

  /// How far [event] moves the scrollable, worked out as the scrollable
  /// does; or null when it would not move it, which leaves the turn to a
  /// scrollable around this one. While it glides to its end, a turn on
  /// toward the end is still its own, and moves it no further: left to
  /// itself, the scrollable would take it, and jump.
  double? deltaFor(PointerScrollEvent event) {
    final position = scrollable.position;
    if (!position.hasPixels || !position.hasContentDimensions) return null;
    if (!position.physics.shouldAcceptUserOffset(position)) return null;
    // Only a wheel turns sideways for a key: a touchpad moves both ways.
    final sideways =
        event.kind == PointerDeviceKind.mouse &&
        HardwareKeyboard.instance.logicalKeysPressed.any(
          axisModifiers.contains,
        );
    final axis = sideways ? flipAxis(position.axis) : position.axis;
    var delta = switch (axis) {
      Axis.horizontal => event.scrollDelta.dx,
      Axis.vertical => event.scrollDelta.dy,
    };
    if (axisDirectionIsReversed(position.axisDirection)) delta = -delta;
    if (delta == 0) return null;
    final gliding = _Glide.of(position);
    final from = gliding?.target ?? position.pixels;
    if (_Glide.clamp(position, from + delta) == from) {
      return gliding == null ? null : 0;
    }
    return delta;
  }

  /// Moves the scrollable for [event], gliding where it can.
  void take(PointerScrollEvent event) {
    final delta = deltaFor(event);
    if (delta == null) return;
    final position = scrollable.position;
    final gliding = _Glide.of(position);
    if (gliding != null) {
      // Whatever comes while it glides joins in, so nothing is lost.
      if (delta != 0) gliding.add(delta);
    } else if (event.kind == PointerDeviceKind.mouse &&
        delta.abs() >= _notch &&
        // A plain list, or one that says it glides. Pages that snap, and a
        // list that also moves what holds it, take a wheel as they always
        // have.
        (position.runtimeType == ScrollPositionWithSingleContext ||
            position is WheelGlided)) {
      position.beginActivity(
        _Glide(position as ScrollPositionWithSingleContext, delta),
      );
    } else {
      position.pointerScroll(delta);
    }
    // So that the browser does not scroll the page as well.
    event.respond(allowPlatformDefault: false);
  }
}

class _GlideEntry extends BoxHitTestEntry {
  _GlideEntry(super.target, super.localPosition);

  /// Whether the scrollable itself is under the pointer.
  bool reached = false;
}

/// Which scrollable a wheel's turn goes to: as the scrollables themselves
/// would have it, the innermost one under the pointer that it moves.
abstract final class _Turn {
  static PointerEvent? _event;
  static _RenderWheelGlide? _to;
  static PointerScrollEvent? _as;

  static void offer(PointerScrollEvent event, _RenderWheelGlide glide) {
    if (glide.deltaFor(event) == null) return;
    // Each glide hears its own copy of the turn, placed for it.
    final original = event.original ?? event;
    if (!identical(original, _event)) {
      _event = original;
      GestureBinding.instance.pointerSignalResolver.register(event, _resolve);
    }
    // Those further in hear of it later, and take it from those around them.
    _to = glide;
    _as = event;
  }

  static void _resolve(PointerSignalEvent _) {
    final to = _to!;
    final event = _as!;
    _event = _to = _as = null;
    to.take(event);
  }
}

/// A list gliding to where a wheel's turns have sent it.
///
/// It moves as a critically damped spring does, so it never goes past where
/// it is heading and comes to rest gently. A turn sets it off at once, and a
/// further one adds to where it is heading without slowing what is already
/// moving.
class _Glide extends ScrollActivity {
  _Glide(ScrollPositionWithSingleContext position, double delta)
    : _target = position.pixels,
      _firstFrame = _frameOf(position),
      super(position) {
    _gliding[position] = this;
    _ticker = position.context.vsync.createTicker(_tick)..start();
    add(delta);
  }

  /// One heading straight for [pixels].
  _Glide.to(ScrollPositionWithSingleContext position, double pixels)
    : _target = position.pixels,
      _firstFrame = _frameOf(position),
      super(position) {
    _gliding[position] = this;
    _ticker = position.context.vsync.createTicker(_tick)..start();
    head(pixels);
  }

  static final _gliding = Expando<_Glide>();

  /// The glide [position] is on, if any.
  static _Glide? of(ScrollPosition position) => _gliding[position];

  static double clamp(ScrollPosition position, double pixels) =>
      clampDouble(pixels, position.minScrollExtent, position.maxScrollExtent);

  /// How long, in seconds, a frame lasts on the display the list is on.
  static double _frameOf(ScrollPosition position) {
    final rate =
        View.maybeOf(position.context.storageContext)?.display.refreshRate ?? 0;
    return rate >= 30 ? 1 / rate : 1 / 60;
  }

  /// How quickly it settles, per second: a turn on its own comes to rest in
  /// about a third of a second, nine tenths of the way there in a sixth.
  static const _rate = 22.0;

  /// How much of the speed that would take it straight there a turn sets it
  /// off with: enough to answer on the next frame, while turn after turn of
  /// a spinning wheel still runs together into one smooth movement.
  static const _kick = 0.3;

  late final Ticker _ticker;
  Duration? _last;
  final double _firstFrame;

  /// Where it is heading.
  double get target => _target;
  double _target;

  /// In pixels a second, toward greater pixels.
  double _velocity = 0;

  ScrollPosition get _position => delegate as ScrollPosition;

  /// Heads [delta] pixels further, or wherever a list of its own kind says
  /// that much of a turn sends it.
  void add(double delta) {
    final position = _position;
    head(
      position is WheelGlided
          ? (position as WheelGlided).wheelTo(_target, delta)
          : _target + delta,
    );
  }

  /// Heads for [pixels], no further than the list goes.
  void head(double pixels) {
    final position = _position;
    _target = clamp(position, pixels);
    final ahead = _target - position.pixels;
    final kick = _kick * _rate * ahead;
    // Off at once, at once the other way for a turn back, and never slower
    // than it was going.
    if (_velocity * ahead <= 0 || _velocity.abs() < kick.abs()) {
      _velocity = kick;
    }
    // Any faster and it would go past.
    if (_velocity.abs() > _rate * ahead.abs()) _velocity = _rate * ahead;
  }

  void _tick(Duration elapsed) {
    // The first frame moves too, as far as any other, so that a turn shows
    // on the very next one.
    final seconds = _last == null
        ? _firstFrame
        : (elapsed - _last!).inMicroseconds / Duration.microsecondsPerSecond;
    _last = elapsed;
    final position = _position;
    // In case the list has become shorter on the way.
    _target = clamp(position, _target);
    final from = position.pixels;
    final away = from - _target;
    final pull = _velocity + _rate * away;
    final decay = math.exp(-_rate * seconds);
    var to = _target + (away + pull * seconds) * decay;
    _velocity = (_velocity - _rate * pull * seconds) * decay;
    final arrived = (to - _target).abs() < 0.5;
    if (arrived) to = _target;
    if (to != from) {
      // As a person moving it would, which also tells the list which way
      // it was moved, as lyrics that leave a reader be listen for.
      delegate.applyUserOffset(from - to);
    }
    // There, or stopped short by the end of the list.
    if (arrived || (position.pixels - to).abs() > 0.01) {
      delegate.goBallistic(0);
    }
  }

  @override
  void updateDelegate(ScrollActivityDelegate value) {
    if (identical(_gliding[_position], this)) _gliding[_position] = null;
    super.updateDelegate(value);
    _gliding[_position] = this;
  }

  /// What is under the pointer keeps answering it while the list glides.
  @override
  bool get shouldIgnorePointer => false;

  @override
  bool get isScrolling => true;

  @override
  double get velocity => _velocity;

  @override
  void dispose() {
    if (identical(_gliding[_position], this)) _gliding[_position] = null;
    _ticker.dispose();
    super.dispose();
  }
}
