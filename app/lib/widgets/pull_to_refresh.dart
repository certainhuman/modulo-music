import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/shades.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/motion.dart';

/// Pulling a list down at its top to load it again. The top edge is a
/// string: the pull bows it, and the list goes down with it. Pulled far
/// enough it begins to hum; let go then, and it sounds, three strings in
/// three shades, until the list is in. Let go sooner, and it goes back.
///
/// Where as little as can be is to move, the string bows and is still.
class PullToRefresh extends StatefulWidget {
  const PullToRefresh({
    super.key,
    required this.onRefresh,
    required this.child,
    this.edgeOffset = 0,
  });

  /// Loads the list again. The string sounds until it completes.
  final Future<void> Function() onRefresh;

  /// The list, which runs down.
  final Widget child;

  /// How far down the string is, where something is laid over the top of
  /// the list.
  final double edgeOffset;

  @override
  State<PullToRefresh> createState() => _PullToRefreshState();
}

enum _Pull {
  /// Nothing doing.
  idle,

  /// A finger pulls, not yet far enough.
  pulled,

  /// Far enough: letting go loads.
  armed,

  /// Loading.
  loading,

  /// Going back.
  leaving,
}

class _PullToRefreshState extends State<PullToRefresh>
    with TickerProviderStateMixin {
  /// How deep the string bows when pulled just far enough, and where it
  /// rests while the list loads.
  static const _deep = 64.0;
  static const _rest = 40.0;

  /// How much it hums once pulled far enough, of how it sounds in full.
  static const _hum = 0.16;

  var _mode = _Pull.idle;

  /// How far the list has been dragged past its top, in logical pixels.
  double _dragged = 0;

  /// How deep the string bows, which is how far down the list is.
  late final _bow = AnimationController.unbounded(vsync: this);

  /// How much it sounds, from 0 to 1.
  late final _sound = AnimationController(vsync: this);

  Duration _lasting(int milliseconds) => Motion.reduced(context)
      ? Duration.zero
      : Duration(milliseconds: milliseconds);

  @override
  void dispose() {
    _bow.dispose();
    _sound.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification notification) {
    final metrics = notification.metrics;
    // The list's own, and not those of what scrolls inside it.
    if (notification.depth != 0 || metrics.axis != Axis.vertical) return false;
    if (_mode == _Pull.idle) {
      if (notification is ScrollStartNotification &&
          notification.dragDetails != null &&
          metrics.axisDirection == AxisDirection.down &&
          metrics.extentBefore == 0) {
        _mode = _Pull.pulled;
        _dragged = 0;
      }
      return false;
    }
    if (_mode != _Pull.pulled && _mode != _Pull.armed) return false;
    switch (notification) {
      case ScrollUpdateNotification():
        // Dragged back up the list: no longer a pull.
        if (metrics.extentBefore > 0) {
          _letGo();
          break;
        }
        _dragged -= notification.scrollDelta ?? 0;
        _follow(metrics.viewportDimension);
        // Let go, where a list springs back by itself.
        if (_mode == _Pull.armed && notification.dragDetails == null) _load();
      case OverscrollNotification():
        _dragged -= notification.overscroll;
        _follow(metrics.viewportDimension);
      case ScrollEndNotification():
        if (_mode == _Pull.armed) {
          _load();
        } else {
          _letGo();
        }
      default:
        break;
    }
    return false;
  }

  /// The list's own sign of being pulled past its end would be one too
  /// many.
  bool _onIndicator(OverscrollIndicatorNotification notification) {
    if (notification.depth != 0 || !notification.leading) return false;
    if (_mode != _Pull.pulled && _mode != _Pull.armed) return false;
    notification.disallowIndicator();
    return true;
  }

  /// Bows the string as far as the finger has pulled, and arms it once
  /// that is as far as a sixth of the list's height.
  void _follow(double viewport) {
    final far = math.max(0, _dragged) / math.max(1, viewport / 6);
    // Giving less the further it is pulled.
    _bow.value = _deep * (1 - math.exp(-1.6 * far)) / (1 - math.exp(-1.6));
    if (far >= 1 && _mode == _Pull.pulled) {
      _mode = _Pull.armed;
      _sound.animateTo(_hum, duration: _lasting(160));
    } else if (far < 1 && _mode == _Pull.armed) {
      _mode = _Pull.pulled;
      _sound.animateTo(0, duration: _lasting(160));
    }
  }

  Future<void> _load() async {
    _mode = _Pull.loading;
    // For those who cannot see it sound.
    setState(() {});
    unawaited(
      _bow.animateTo(_rest, duration: _lasting(420), curve: Curves.easeOutBack),
    );
    unawaited(_sound.animateTo(1, duration: _lasting(300)));
    try {
      await widget.onRefresh();
    } finally {
      if (mounted && _mode == _Pull.loading) await _leave(520);
    }
  }

  Future<void> _letGo() => _leave(240);

  Future<void> _leave(int milliseconds) async {
    final loaded = _mode == _Pull.loading;
    _mode = _Pull.leaving;
    if (loaded) setState(() {});
    unawaited(_sound.animateTo(0, duration: _lasting(milliseconds)));
    try {
      await _bow.animateTo(
        0,
        duration: _lasting(milliseconds),
        curve: Motion.leave,
      );
    } on TickerCanceled {
      // Gone before it was back.
    }
    if (mounted) _mode = _Pull.idle;
  }

  @override
  Widget build(BuildContext context) {
    final shades = Shades.of(Theme.of(context).colorScheme.primary);
    final string = AnimatedBuilder(
      animation: _sound,
      builder: (context, _) => Ticking(
        // Only while there is anything to hear.
        running: _sound.value > 0,
        builder: (context, seconds) => CustomPaint(
          painter: _String(
            bow: _bow,
            sound: _sound,
            seconds: seconds,
            shades: shades,
          ),
        ),
      ),
    );
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: NotificationListener<OverscrollIndicatorNotification>(
              onNotification: _onIndicator,
              child: AnimatedBuilder(
                animation: _bow,
                child: widget.child,
                builder: (context, child) => Transform.translate(
                  offset: Offset(0, math.max(0, _bow.value)),
                  child: child,
                ),
              ),
            ),
          ),
          Positioned(
            top: widget.edgeOffset,
            left: 0,
            right: 0,
            height: _deep * 1.4,
            child: IgnorePointer(
              child: Semantics(
                label: _mode == _Pull.loading
                    ? MaterialLocalizations.of(context)
                          .refreshIndicatorSemanticLabel
                    : null,
                child: string,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _String extends CustomPainter {
  _String({
    required this.bow,
    required this.sound,
    required this.seconds,
    required this.shades,
  }) : super(repaint: Listenable.merge([bow, sound, seconds]));

  final Animation<double> bow;
  final Animation<double> sound;
  final ValueListenable<double> seconds;
  final Shades shades;

  @override
  void paint(Canvas canvas, Size size) {
    final deep = math.max(0.0, bow.value);
    if (deep < 0.5) return;
    final t = seconds.value;
    // Sounding, it rises off the list to the middle of the room it made.
    final sag = math.max(0, deep - 3) * mix(1, 0.5, sound.value);
    final loud = 7.5 * sound.value * (0.8 + 0.2 * math.sin(t * 3));
    final shown = unit(deep / 8);
    final strings = [
      (2, 5.2, shades.deep, 3.2),
      (3, -7.1, shades.base, 2.2),
      (4, 9.3, shades.glow, 1.2),
    ];
    for (final (k, (waves, rate, color, width)) in strings.indexed) {
      final path = Path();
      for (var i = 0; i <= 50; i++) {
        final x = i / 50;
        final middle = math.sin(math.pi * x);
        final y =
            1.5 +
            sag * middle +
            loud * middle * math.sin(math.pi * waves * x + t * rate + k);
        if (i == 0) {
          path.moveTo(0, y);
        } else {
          path.lineTo(size.width * x, y);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = color.withValues(alpha: shown),
      );
    }
  }

  @override
  bool shouldRepaint(_String old) =>
      old.bow != bow ||
      old.sound != sound ||
      old.seconds != seconds ||
      old.shades != shades;
}
