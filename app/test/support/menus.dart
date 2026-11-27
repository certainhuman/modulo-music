import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Whether [label] can be chosen in the menu that is open: a desktop's,
/// with a chooser beside it for some entries, or a phone's.
bool menuEntryEnabled(WidgetTester tester, String label) {
  final entry = find
      .ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is MenuItemButton ||
              widget is SubmenuButton ||
              widget is PopupMenuItem,
        ),
      )
      .evaluate()
      .first
      .widget;
  return switch (entry) {
    MenuItemButton(:final onPressed) => onPressed != null,
    // Without its chooser, it is grayed out.
    SubmenuButton(:final menuChildren) => menuChildren.isNotEmpty,
    PopupMenuItem(:final enabled) => enabled,
    _ => throw StateError('$label is not in a menu'),
  };
}
