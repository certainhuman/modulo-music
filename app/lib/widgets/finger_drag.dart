import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/tokens.dart';

/// Tells of drags along [axis] made by a finger or a pen on [child]: a page
/// dragged back, the player dragged up or down. A mouse drags nothing here,
/// so on a desktop a drag stays what it was.
///
/// Assistive technology is told nothing of it: whatever a drag does, a
/// button does too.
class FingerDrag extends StatelessWidget {
  const FingerDrag({
    super.key,
    required this.axis,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
    required this.child,
    this.onDown,
    this.enabled = true,
    this.behavior,
  });

  final Axis axis;

  /// Where a finger that may go on to drag first touched.
  final GestureDragDownCallback? onDown;
  final GestureDragStartCallback onStart;
  final GestureDragUpdateCallback onUpdate;
  final GestureDragEndCallback onEnd;
  final GestureDragCancelCallback onCancel;

  /// Off, it leaves every drag to what is under it.
  final bool enabled;
  final HitTestBehavior? behavior;
  final Widget child;

  T _listening<T extends DragGestureRecognizer>(T recognizer) => recognizer
    ..onDown = onDown
    ..onStart = onStart
    ..onUpdate = onUpdate
    ..onEnd = onEnd
    ..onCancel = onCancel;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    excludeFromSemantics: true,
    behavior: behavior,
    gestures: {
      if (enabled && axis == Axis.horizontal)
        HorizontalDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<
              HorizontalDragGestureRecognizer
            >(
              () => HorizontalDragGestureRecognizer(
                debugOwner: this,
                supportedDevices: touchOnly,
              ),
              _listening,
            ),
      if (enabled && axis == Axis.vertical)
        VerticalDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<VerticalDragGestureRecognizer>(
              () => VerticalDragGestureRecognizer(
                debugOwner: this,
                supportedDevices: touchOnly,
              ),
              _listening,
            ),
    },
    child: child,
  );
}
