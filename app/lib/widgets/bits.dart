import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/adaptive_shell.dart' show desktopBreakpoint;
import 'package:modulo/theme/tokens.dart';

/// A small spinner, for something under way beside a label or in a row.
class SmallSpinner extends StatelessWidget {
  const SmallSpinner({super.key, this.size = 20, this.value, this.label});

  final double size;

  /// How far along, when that is known.
  final double? value;

  /// What is under way, for screen readers.
  final String? label;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CircularProgressIndicator(
      value: value,
      strokeWidth: 2,
      semanticsLabel: label,
    ),
  );
}

/// That something is waited for: turning, or still where as little as can
/// be is to move.
class WaitingMark extends StatelessWidget {
  const WaitingMark({
    super.key,
    required this.color,
    this.label,
    this.size = 16,
  });

  final Color color;
  final double size;

  /// What is waited for, where nothing beside it says.
  final String? label;

  @override
  Widget build(BuildContext context) {
    if (Motion.reduced(context)) {
      return Icon(
        Icons.hourglass_top,
        size: size,
        color: color,
        semanticLabel: label,
      );
    }
    return Semantics(
      label: label,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          child: CircularProgressIndicator(strokeWidth: 2, color: color),
        ),
      ),
    );
  }
}

/// What a row is dragged by, where rows can be put in another order.
class DragHandle extends StatelessWidget {
  const DragHandle({super.key, required this.index});

  final int index;

  @override
  Widget build(BuildContext context) => ReorderableDragStartListener(
    index: index,
    child: const Tooltip(
      message: 'Drag to move',
      child: Padding(
        padding: EdgeInsets.all(8),
        child: Icon(Icons.drag_handle),
      ),
    ),
  );
}

/// What marks whatever is playing, wherever it shows: three bars that
/// bounce while it plays, and the pause sign while it is paused. With
/// motion reduced, the bars stand still while it plays.
class PlayingBars extends StatefulWidget {
  const PlayingBars({
    super.key,
    required this.playing,
    this.size = 16,
    this.color,
  });

  /// Playing, rather than paused.
  final bool playing;
  final double size;

  /// The theme's accent unless given.
  final Color? color;

  @override
  State<PlayingBars> createState() => _PlayingBarsState();
}

class _PlayingBarsState extends State<PlayingBars>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  void _update() {
    final moving = widget.playing && !Motion.reduced(context);
    if (moving && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!moving && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(PlayingBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? Theme.of(context).colorScheme.primary;
    return Semantics(
      label: widget.playing ? 'Playing' : 'Paused',
      child: SizedBox.square(
        dimension: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => CustomPaint(
            painter: _BarsPainter(
              phase: _controller.value,
              moving: _controller.isAnimating,
              paused: !widget.playing,
              color: color,
            ),
          ),
        ),
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.phase,
    required this.moving,
    required this.paused,
    required this.color,
  });

  final double phase;
  final bool moving;

  /// Drawn as the pause sign: two bars, full height.
  final bool paused;
  final Color color;

  // At rest, the bars stand at these heights, as on a paused meter.
  static const _resting = [0.45, 0.8, 0.6];

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    if (paused) {
      // As wide apart as the outer two of the three, a little thicker.
      final width = size.width * 0.28;
      final top = size.height * 0.08;
      for (final left in [size.width * 0.1, size.width * 0.62]) {
        canvas.drawRRect(
          RRect.fromLTRBR(
            left,
            top,
            left + width,
            size.height - top,
            Radius.circular(width / 3),
          ),
          paint,
        );
      }
      return;
    }
    final width = size.width / 5;
    for (var i = 0; i < 3; i++) {
      final height = moving
          ? 0.3 + 0.7 * (0.5 + 0.5 * math.sin(2 * math.pi * (phase + i / 3)))
          : _resting[i];
      final left = i * 2 * width;
      final top = size.height * (1 - height);
      canvas.drawRRect(
        RRect.fromLTRBR(
          left,
          top,
          left + width,
          size.height,
          Radius.circular(width / 3),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.phase != phase ||
      old.moving != moving ||
      old.paused != paused ||
      old.color != color;
}

/// Whether the app is laid out for a phone: narrow, on a touch platform.
/// Rows and covers carry less there. Holding a finger on one opens its menu,
/// as it does everywhere on a phone, so it has no button for that; a
/// narrow window on a desktop keeps them, for a mouse and a keyboard.
bool isPhone(BuildContext context) =>
    MediaQuery.sizeOf(context).width < desktopBreakpoint &&
    switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };

/// Shows a menu where the pointer is, or at the middle of what was long
/// pressed: the same entries a row's or a cover's menu button offers.
Future<void> showMenuAt(
  BuildContext context,
  Offset at,
  List<PopupMenuEntry<VoidCallback>> Function(BuildContext) entries,
) async {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final run = await showMenu<VoidCallback>(
    context: context,
    position: RelativeRect.fromRect(
      at & const Size(1, 1),
      Offset.zero & overlay.size,
    ),
    items: entries(context),
  );
  run?.call();
}

/// The middle of [context]'s widget, on screen: where a menu opened by a
/// long press goes.
Offset centerOf(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(box.size.center(Offset.zero));
}
