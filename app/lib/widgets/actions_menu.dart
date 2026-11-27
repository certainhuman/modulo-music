import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';

/// One line of a menu: what a row's, a cover's or a page's "…" offers, and
/// a right click or a long press on it.
///
/// A phone shows them as it always has, words under the thumb. A desktop
/// shows them as its own menus are: short rows with icons, in groups, a
/// chooser of its own beside the menu, and the keyboard to move about.
sealed class MenuEntry {
  const MenuEntry();
}

/// Something to do.
class MenuAction extends MenuEntry {
  const MenuAction(this.label, this.run, {this.icon, this.enabled = true});

  final String label;
  final VoidCallback run;
  final IconData? icon;

  /// Offered but grayed out, as what needs the server is while it is away.
  final bool enabled;
}

/// Where one group ends and the next begins, on a desktop.
class MenuDivider extends MenuEntry {
  const MenuDivider();
}

/// An entry that, on a desktop, opens a [chooser] beside the menu, as
/// "Add to playlist" does; on a phone it does [run] instead, which asks in
/// a sheet.
class MenuChooser extends MenuEntry {
  const MenuChooser(
    this.label, {
    required this.icon,
    required this.run,
    required this.chooser,
    this.enabled = true,
  });

  final String label;
  final IconData icon;
  final VoidCallback run;

  /// What opens beside the menu. [close] closes that and the menu both.
  final Widget Function(BuildContext context, VoidCallback close) chooser;
  final bool enabled;
}

/// A menu's entries, built as it opens, so each says what is so then.
typedef MenuEntries = List<MenuEntry> Function(BuildContext context);

/// [entries] as a phone shows them: words, no icons or lines.
List<PopupMenuEntry<VoidCallback>> phoneMenuEntries(List<MenuEntry> entries) =>
    [
      for (final entry in entries)
        ?switch (entry) {
          MenuAction(:final label, :final run, :final enabled) => PopupMenuItem(
            enabled: enabled,
            value: run,
            child: Text(label),
          ),
          MenuChooser(:final label, :final run, :final enabled) =>
            PopupMenuItem(enabled: enabled, value: run, child: Text(label)),
          MenuDivider() => null,
        },
    ];

/// How a desktop menu looks: as dense as the system's own, on the color
/// of the app's menus.
abstract final class DesktopMenu {
  static const rowHeight = 32.0;
  static const iconSize = 18.0;
  static const width = 220.0;

  static const style = MenuStyle(
    backgroundColor: WidgetStatePropertyAll(Palette.menu),
    surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
    elevation: WidgetStatePropertyAll(8),
    padding: WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: Space.xs)),
    minimumSize: WidgetStatePropertyAll(Size(width, 0)),
    visualDensity: VisualDensity.standard,
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(Radii.cover)),
      ),
    ),
  );

  /// A row of a menu, or of a chooser beside one.
  static ButtonStyle item(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return MenuItemButton.styleFrom(
      minimumSize: const Size(0, rowHeight),
      maximumSize: const Size(double.infinity, rowHeight),
      padding: const EdgeInsets.symmetric(horizontal: Space.md),
      visualDensity: VisualDensity.standard,
      // As short as a desktop's own menus, on a touch screen too.
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      iconSize: iconSize,
      iconColor: colors.textSecondary,
      disabledIconColor: colors.textMuted,
      foregroundColor: Palette.text,
      disabledForegroundColor: colors.textMuted,
      textStyle: theme.textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w500,
      ),
    );
  }

  /// [entries] as a desktop's menu rows. [close] closes the whole menu.
  static List<Widget> rows(
    BuildContext context,
    List<MenuEntry> entries,
    VoidCallback close,
  ) {
    final style = item(context);
    final rows = <Widget>[];
    var divide = false;
    for (final entry in entries) {
      switch (entry) {
        case MenuDivider():
          // Only between groups: never first, last, or twice.
          divide = rows.isNotEmpty;
        case MenuAction(:final label, :final run, :final icon, :final enabled):
          if (divide) rows.add(const _Divider());
          divide = false;
          rows.add(
            MenuItemButton(
              style: style,
              leadingIcon: _icon(icon),
              onPressed: enabled ? run : null,
              child: Text(label),
            ),
          );
        case MenuChooser(
          :final label,
          :final icon,
          :final chooser,
          :final enabled,
        ):
          if (divide) rows.add(const _Divider());
          divide = false;
          rows.add(
            SubmenuButton(
              style: style,
              menuStyle: DesktopMenu.style,
              leadingIcon: _icon(icon),
              // Grayed out as a row that cannot be used is.
              menuChildren: enabled
                  ? [Builder(builder: (context) => chooser(context, close))]
                  : const [],
              child: Text(label),
            ),
          );
      }
    }
    return rows;
  }

  // Every row keeps room for one, so the words line up.
  static Widget _icon(IconData? icon) => SizedBox.square(
    dimension: iconSize,
    child: icon == null ? null : Icon(icon),
  );
}

class _Divider extends StatelessWidget {
  const _Divider();

  @override
  Widget build(BuildContext context) =>
      Divider(height: Space.sm + 1, thickness: 1, color: Palette.line);
}

/// The "…" button: the rest of what can be done with what it is beside.
///
/// On a desktop its menu hangs under it, and the keyboard moves about it;
/// on a phone it is the menu a phone shows.
class MoreButton extends StatefulWidget {
  const MoreButton({
    super.key,
    required this.entries,
    this.tooltip = 'More',
    this.iconSize,
    this.compact = false,
    this.enabled = true,
    this.onOpenChanged,
  });

  final MenuEntries entries;
  final String tooltip;
  final double? iconSize;

  /// Small, as at the end of a row or under a cover.
  final bool compact;
  final bool enabled;

  /// Told when the menu opens and closes, so what it is in can stay as it
  /// is while it is open.
  final ValueChanged<bool>? onOpenChanged;

  @override
  State<MoreButton> createState() => _MoreButtonState();
}

class _MoreButtonState extends State<MoreButton> {
  final _menu = MenuController();
  List<MenuEntry> _entries = const [];

  @override
  Widget build(BuildContext context) {
    final style = widget.compact
        ? IconButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
          )
        : null;
    const icon = Icon(Icons.more_horiz);
    if (isPhone(context)) {
      return PopupMenuButton<VoidCallback>(
        tooltip: widget.tooltip,
        enabled: widget.enabled,
        padding: widget.compact ? EdgeInsets.zero : const EdgeInsets.all(8),
        icon: icon,
        iconSize: widget.iconSize,
        style: style,
        onSelected: (run) => run(),
        itemBuilder: (context) => phoneMenuEntries(widget.entries(context)),
      );
    }
    return Semantics(
      container: true,
      child: MenuAnchor(
        controller: _menu,
        style: DesktopMenu.style,
        onOpen: () => widget.onOpenChanged?.call(true),
        onClose: () => widget.onOpenChanged?.call(false),
        menuChildren: DesktopMenu.rows(context, _entries, _menu.close),
        builder: (context, menu, _) => IconButton(
          tooltip: widget.tooltip,
          iconSize: widget.iconSize,
          style: style,
          isSelected: menu.isOpen,
          icon: icon,
          onPressed: widget.enabled
              ? () {
                  if (menu.isOpen) {
                    menu.close();
                    return;
                  }
                  setState(() => _entries = widget.entries(context));
                  menu.open();
                }
              : null,
        ),
      ),
    );
  }
}

/// Shows a menu where the pointer is, or at the middle of what was long
/// pressed: the same entries a row's or a cover's "…" offers.
Future<void> showMenuAt(
  BuildContext context,
  Offset at,
  MenuEntries entries,
) async {
  if (isPhone(context)) {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final run = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        at & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: phoneMenuEntries(entries(context)),
    );
    run?.call();
    return;
  }
  final overlay = Overlay.of(context, rootOverlay: true);
  final box = overlay.context.findRenderObject()! as RenderBox;
  final where = box.globalToLocal(at);
  final menu = MenuController();
  final items = entries(context);
  final closed = Completer<void>();
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (overlayContext) => Positioned(
      left: where.dx,
      top: where.dy,
      child: Semantics(
        container: true,
        child: MenuAnchor(
          controller: menu,
          style: DesktopMenu.style,
          onClose: () {
            // Gone after the frame that closed it.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (entry.mounted) entry.remove();
              entry.dispose();
              if (!closed.isCompleted) closed.complete();
            });
          },
          menuChildren: DesktopMenu.rows(context, items, menu.close),
          child: const SizedBox.square(dimension: 1),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  WidgetsBinding.instance.addPostFrameCallback((_) => menu.open());
  return closed.future;
}

/// The keys that open the menu of what has the keyboard's focus, as on
/// Windows: the menu key, and Shift+F10.
const contextMenuKeys = <ShortcutActivator>[
  SingleActivator(LogicalKeyboardKey.contextMenu),
  SingleActivator(LogicalKeyboardKey.f10, shift: true),
];
