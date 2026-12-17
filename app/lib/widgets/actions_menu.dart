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
  const MenuAction(
    this.label,
    this.run, {
    this.icon,
    this.enabled = true,
    this.brief,
  });

  final String label;
  final VoidCallback run;
  final IconData? icon;

  /// Offered but grayed out, as what needs the server is while it is away.
  final bool enabled;

  /// How things are going where it leads, in a few words, at its end.
  final String? brief;
}

/// A non-interactive heading above a group of actions.
class MenuHeading extends MenuEntry {
  const MenuHeading(this.child);

  final Widget child;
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
    this.flush = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback run;

  /// What opens beside the menu. [close] closes that and the menu both.
  final Widget Function(BuildContext context, VoidCallback close) chooser;
  final bool enabled;

  /// Whether [chooser]'s first and last rows reach its edges themselves,
  /// as [DesktopMenu.flush] says, so it keeps no room at its top or foot.
  final bool flush;
}

/// What a menu is of, shown over it on a phone: a song's, an album's or a
/// playlist's name, what more there is to say, and its picture.
class MenuSubject {
  const MenuSubject({required this.title, this.detail, this.art});

  final String title;
  final Widget? detail;
  final Widget? art;
}

/// A menu's entries, built as it opens, so each says what is so then.
typedef MenuEntries = List<MenuEntry> Function(BuildContext context);

/// How things are going, in the accent, as the account menu says it.
class _Brief extends StatelessWidget {
  const _Brief(this.brief);

  final String brief;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      brief,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelMedium?.copyWith(
        color: theme.colorScheme.primary,
      ),
    );
  }
}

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

  /// How far a menu's first row reaches above its words, and its last row
  /// below them: to the menu's edges, so that either is lit to them when
  /// pointed at. Where the menu keeps no room of its own, as with [flush].
  static const edge = Space.xs;

  /// [style] for a menu whose rows reach its edges, as [rows] do: clipped
  /// to its corners with `Clip.antiAlias`.
  static final flush = style.copyWith(
    padding: const WidgetStatePropertyAll(EdgeInsets.zero),
  );

  /// [style], a row's, made taller by [reach] above and below its words.
  static ButtonStyle reaching(ButtonStyle style, EdgeInsets reach) {
    if (reach == EdgeInsets.zero) return style;
    final height = rowHeight + reach.vertical;
    return style.copyWith(
      minimumSize: WidgetStatePropertyAll(Size(0, height)),
      maximumSize: WidgetStatePropertyAll(Size(double.infinity, height)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.fromLTRB(Space.md, reach.top, Space.md, reach.bottom),
      ),
    );
  }

  /// What reaches above or below [index] of [count] rows.
  static EdgeInsets reachOf(int index, int count) => EdgeInsets.only(
    top: index == 0 ? edge : 0,
    bottom: index == count - 1 ? edge : 0,
  );

  /// A row of a menu, or of a chooser beside one.
  static ButtonStyle item(BuildContext context, {bool inset = false}) {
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
      shape: inset
          ? const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(
                Radius.circular(Radii.panel - Space.xs),
              ),
            )
          : null,
      overlayColor: inset ? Palette.textMuted : null,
      textStyle: theme.textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w500,
      ),
      // No ring, as the app's text buttons have where the keyboard is: a
      // row is lit where it is, and one pointed at has the focus too.
    ).copyWith(side: const WidgetStatePropertyAll(BorderSide.none));
  }

  /// [entries] as a desktop's menu rows. [close] closes the whole menu.
  static List<Widget> rows(
    BuildContext context,
    List<MenuEntry> entries,
    VoidCallback close, {
    bool inset = false,
  }) {
    final style = item(context, inset: inset);
    // Each with how far it reaches past its words, to the menu's edges.
    final rows = <Widget Function(EdgeInsets reach)>[];
    var divide = false;
    // Every row keeps room for an icon where any has one, so the words line
    // up; where none has, there is no room kept.
    final icons = entries.any(_hasIcon);
    Widget? leading(IconData? icon) => icons ? _icon(icon) : null;
    for (final entry in entries) {
      switch (entry) {
        case MenuDivider():
          // Only between groups: never first, last, or twice.
          divide = rows.isNotEmpty;
        case MenuHeading(:final child):
          if (divide) rows.add((_) => const _Divider());
          divide = false;
          rows.add((reach) => _Heading(child, reach: reach));
        case MenuAction(
          :final label,
          :final run,
          :final icon,
          :final enabled,
          :final brief,
        ):
          if (divide) rows.add((_) => const _Divider());
          divide = false;
          rows.add(
            (reach) => DesktopMenuItem(
              style: style,
              reach: reach,
              leadingIcon: leading(icon),
              trailing: brief == null
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(left: Space.lg),
                      child: _Brief(brief),
                    ),
              onPressed: enabled ? run : null,
              child: Text(label),
            ),
          );
        case MenuChooser(
          :final label,
          :final icon,
          :final chooser,
          :final enabled,
          :final flush,
        ):
          if (divide) rows.add((_) => const _Divider());
          divide = false;
          rows.add(
            (reach) => SubmenuButton(
              style: reaching(style, reach),
              menuStyle: flush ? DesktopMenu.flush : DesktopMenu.style,
              clipBehavior: Clip.antiAlias,
              leadingIcon: leading(icon),
              // Grayed out as a row that cannot be used is.
              menuChildren: enabled
                  ? [Builder(builder: (context) => chooser(context, close))]
                  : const [],
              child: Text(label),
            ),
          );
      }
    }
    return [
      for (final (index, row) in rows.indexed)
        row(inset ? EdgeInsets.zero : reachOf(index, rows.length)),
    ];
  }

  static bool _hasIcon(MenuEntry entry) => switch (entry) {
    MenuAction(:final icon) => icon != null,
    MenuChooser() => true,
    _ => false,
  };

  static Widget _icon(IconData? icon) => SizedBox.square(
    dimension: iconSize,
    child: icon == null ? null : Icon(icon),
  );
}

/// A row of a desktop menu, or of a chooser beside one.
///
/// Pointed at, it takes the keyboard's focus, as a menu's rows do, so the
/// arrow keys go on from it. When the pointer leaves it gives the focus
/// back to its menu, as a desktop's own menus do, rather than staying lit
/// after the pointer has gone elsewhere.
class DesktopMenuItem extends StatefulWidget {
  const DesktopMenuItem({
    super.key,
    required this.child,
    this.style,
    this.leadingIcon,
    this.trailing,
    this.onPressed,
    this.closeOnActivate = true,
    this.reach = EdgeInsets.zero,
  });

  final Widget child;
  final ButtonStyle? style;
  final Widget? leadingIcon;

  /// How far it reaches above and below its words: to the menu's edge,
  /// for its first and last rows. See [DesktopMenu.edge].
  final EdgeInsets reach;

  /// At its end, as how things are going where it leads.
  final Widget? trailing;

  /// `null` while it cannot be chosen.
  final VoidCallback? onPressed;
  final bool closeOnActivate;

  @override
  State<DesktopMenuItem> createState() => _DesktopMenuItemState();
}

class _DesktopMenuItemState extends State<DesktopMenuItem> {
  final _focus = FocusNode();

  /// What it shows: pointed at, focused, and so on. Watched by tests.
  final _states = WidgetStatesController();

  @override
  void dispose() {
    _focus.dispose();
    _states.dispose();
    super.dispose();
  }

  void _pointedAt(bool pointedAt) {
    if (!pointedAt && _focus.hasPrimaryFocus) {
      _focus.unfocus(disposition: UnfocusDisposition.scope);
    }
  }

  @override
  Widget build(BuildContext context) => MenuItemButton(
    style: DesktopMenu.reaching(
      widget.style ?? DesktopMenu.item(context),
      widget.reach,
    ),
    focusNode: _focus,
    statesController: _states,
    leadingIcon: widget.leadingIcon,
    trailingIcon: widget.trailing,
    closeOnActivate: widget.closeOnActivate,
    onHover: _pointedAt,
    onPressed: widget.onPressed,
    child: widget.child,
  );
}

/// A line of a desktop menu that only says something.
class _Heading extends StatelessWidget {
  const _Heading(this.child, {this.reach = EdgeInsets.zero});

  final Widget child;
  final EdgeInsets reach;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      Space.md,
      Space.xs + reach.top,
      Space.md,
      Space.xs + reach.bottom,
    ),
    child: DefaultTextStyle.merge(
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: ModuloColors.of(context).textSecondary),
      child: child,
    ),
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
/// on a phone it comes up from the foot of the screen.
class MoreButton extends StatefulWidget {
  const MoreButton({
    super.key,
    required this.entries,
    this.tooltip = 'More',
    this.iconSize,
    this.compact = false,
    this.enabled = true,
    this.onOpenChanged,
    this.onOpen,
    this.child,
    this.openChild,
    this.desktopStyle,
    this.desktopOffset = Offset.zero,
    this.desktopPanel,
    this.subject,
    this.icon = Icons.more_horiz,
  });

  /// What it shows: the "…" unless another icon says better what its menu
  /// has, as a "+" for what can be added.
  final IconData icon;

  /// What the menu is of, over it on a phone.
  final MenuSubject? subject;

  /// Optional styling for the anchored menu, independent of the phone sheet.
  final MenuStyle? desktopStyle;

  final Offset desktopOffset;

  /// A custom surface for the rows, from closed (0) to fully open (1).
  final Widget Function(Animation<double>, Widget)? desktopPanel;

  /// Lets content inside the panel move in sync with its surface.
  static Animation<double> panelAnimationOf(MenuController menu) =>
      switch (menu) {
        _MoreMenuController(:final reveal?) => reveal.view,
        _ => const AlwaysStoppedAnimation(1.0),
      };

  /// Shown in place of the "…", as the account button's picture is.
  final Widget? child;

  /// Keeps the button's space when its content moves into the menu.
  final Widget? openChild;

  /// Done as it opens, before its entries are made.
  final VoidCallback? onOpen;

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

/// Keep the anchored menu in the overlay until its panel has folded away.
class _MoreMenuController extends MenuController {
  AnimationController? reveal;

  @override
  void close() {
    final animation = reveal;
    if (animation == null || animation.isDismissed) {
      super.close();
    } else if (animation.status != AnimationStatus.reverse) {
      animation.reverse().then((_) => super.close());
    }
  }
}

class _MoreButtonState extends State<MoreButton>
    with SingleTickerProviderStateMixin {
  final _menu = _MoreMenuController();
  AnimationController? _animation;
  List<MenuEntry> _entries = const [];
  bool _sheetOpen = false;

  @override
  void dispose() {
    _animation?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.compact
        ? IconButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
          )
        : null;
    final icon = Icon(widget.icon);
    final child = widget.child;
    // A phone's menu is a sheet from the foot of the screen.
    if (isPhone(context)) {
      Future<void> open() async {
        widget.onOpen?.call();
        if (widget.openChild != null) setState(() => _sheetOpen = true);
        try {
          await showPhoneMenu(context, widget.entries, subject: widget.subject);
        } finally {
          if (mounted && _sheetOpen) setState(() => _sheetOpen = false);
        }
      }

      if (child != null) {
        return Semantics(
          container: true,
          child: Tooltip(
            message: widget.tooltip,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: widget.enabled ? open : null,
              child: _sheetOpen ? widget.openChild ?? child : child,
            ),
          ),
        );
      }
      return IconButton(
        tooltip: widget.tooltip,
        iconSize: widget.iconSize,
        style: style,
        icon: icon,
        onPressed: widget.enabled ? open : null,
      );
    }
    final panel = widget.desktopPanel;
    final rows = DesktopMenu.rows(
      context,
      _entries,
      _menu.close,
      inset: panel != null,
    );
    final animate = panel != null && !Motion.reduced(context);
    return Semantics(
      container: true,
      child: MenuAnchor(
        controller: _menu,
        style: widget.desktopStyle ?? DesktopMenu.flush,
        alignmentOffset: widget.desktopOffset,
        clipBehavior: panel == null ? Clip.antiAlias : Clip.none,
        onOpen: () => widget.onOpenChanged?.call(true),
        onClose: () => widget.onOpenChanged?.call(false),
        menuChildren: panel == null
            ? rows
            : [
                panel(
                  MoreButton.panelAnimationOf(_menu),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: rows,
                  ),
                ),
              ],
        builder: (context, menu, _) {
          void toggle() {
            if (menu.isOpen) {
              menu.close();
              return;
            }
            widget.onOpen?.call();
            setState(() => _entries = widget.entries(context));
            _menu.reveal = animate
                ? _animation ??= AnimationController(
                    vsync: this,
                    duration: Motion.page,
                    reverseDuration: Motion.hover,
                  )
                : null;
            _menu.reveal?.forward(from: 0);
            menu.open();
          }

          if (child != null) {
            // A node of its own for the tooltip, which is read after it as
            // the menu is after the button: two such in one node leave one
            // out of what the desktop engines are told.
            return Semantics(
              container: true,
              child: Tooltip(
                message: widget.tooltip,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: widget.enabled ? toggle : null,
                  child: menu.isOpen ? widget.openChild ?? child : child,
                ),
              ),
            );
          }
          return IconButton(
            tooltip: widget.tooltip,
            iconSize: widget.iconSize,
            style: style,
            isSelected: menu.isOpen,
            icon: icon,
            onPressed: widget.enabled ? toggle : null,
          );
        },
      ),
    );
  }
}

/// Shows a menu where the pointer is, or at the middle of what was long
/// pressed: the same entries a row's or a cover's "…" offers. On a phone it
/// comes up from the foot of the screen, saying what it is of: [subject].
///
/// On a phone, [top] goes over its rows: see [showPhoneMenu].
Future<void> showMenuAt(
  BuildContext context,
  Offset at,
  MenuEntries entries, {
  MenuSubject? subject,
  Widget? top,
}) async {
  // On a phone, a sheet from the foot of the screen, under the thumb.
  if (isPhone(context)) {
    return showPhoneMenu(context, entries, subject: subject, top: top);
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
          style: DesktopMenu.flush,
          clipBehavior: Clip.antiAlias,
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

/// Opens [entries] where [child] is right-clicked or held, and from the
/// keyboard, as on Windows, while something in it has the focus: the same
/// menu its "…" opens, for what has none.
class ContextMenuArea extends StatelessWidget {
  const ContextMenuArea({
    super.key,
    required this.entries,
    required this.child,
    this.subject,
    this.longPress = true,
  });

  /// `null` for no menu.
  final MenuEntries? entries;
  final Widget child;

  /// Whether holding it opens the menu. Off where [child] does that itself,
  /// as a [ListTile] should, so assistive technology hears of it with the
  /// rest of the row.
  final bool longPress;

  /// What the menu is of, over it on a phone.
  final MenuSubject? subject;

  @override
  Widget build(BuildContext context) {
    final entries = this.entries;
    if (entries == null) return child;
    return CallbackShortcuts(
      bindings: {
        for (final key in contextMenuKeys)
          key: () =>
              showMenuAt(context, centerOf(context), entries, subject: subject),
      },
      child: GestureDetector(
        onSecondaryTapUp: (details) => showMenuAt(
          context,
          details.globalPosition,
          entries,
          subject: subject,
        ),
        onLongPress: longPress
            ? () => showMenuAt(
                context,
                centerOf(context),
                entries,
                subject: subject,
              )
            : null,
        child: child,
      ),
    );
  }
}

/// Shows [entries] as a phone does: a sheet from the foot of the screen,
/// under the thumb, saying what it is of, with a row for each.
///
/// [top] goes over the rows, under what it is of: the devices a song can
/// play on, say.
Future<void> showPhoneMenu(
  BuildContext context,
  MenuEntries entries, {
  MenuSubject? subject,
  Widget? top,
}) async {
  final items = entries(context);
  final media = MediaQuery.of(context);
  // On a screen as short as a phone on its side, the rows are a little
  // shorter and the sheet may reach the top, so that every row of the
  // longest menus is on screen at once. Upright, it leaves a strip of the
  // page above it, and no more.
  final short = media.size.height < 480;
  final run = await showModalBottomSheet<VoidCallback>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: !short,
    // No wider than a sheet usually is, on a phone on its side.
    constraints: BoxConstraints(
      maxWidth: 640,
      maxHeight: short
          ? media.size.height - media.padding.top
          : media.size.height - media.padding.top - kToolbarHeight,
    ),
    builder: (context) =>
        _PhoneMenu(items: items, subject: subject, short: short, top: top),
  );
  run?.call();
}

class _PhoneMenu extends StatelessWidget {
  const _PhoneMenu({
    required this.items,
    this.subject,
    this.short = false,
    this.top,
  });

  final List<MenuEntry> items;
  final MenuSubject? subject;
  final Widget? top;

  /// On a short screen: shorter rows, thinner lines, and no handle.
  final bool short;

  /// How short a row may be made on a short screen, so that every row is
  /// on screen at once: as short as a desktop menu's.
  static const _shortestRow = DesktopMenu.rowHeight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final subject = this.subject;
    // Each made once it is known how tall a row is.
    final rows = <Widget Function(double height)>[];
    // The menu's own heading, where it is not of something: over its rows,
    // and staying there as they scroll.
    Widget? heading;
    // How many rows there are to press, and how much the lines between
    // them take.
    var count = 0;
    var lines = 0.0;
    var divide = false;
    final icons = items.any(DesktopMenu._hasIcon);
    final line = short ? 1.0 : Space.sm + 1;
    void divider() {
      lines += line;
      rows.add((_) => Divider(height: line));
    }

    Widget row(
      double height, {
      required String label,
      required IconData? icon,
      required VoidCallback? onTap,
      Widget? trailing,
    }) => InkWell(
      onTap: onTap,
      child: SizedBox(
        height: height,
        child: Row(
          children: [
            const SizedBox(width: Space.xl),
            if (icons) ...[
              Icon(
                icon,
                size: 22,
                color: onTap == null ? colors.textMuted : colors.textSecondary,
              ),
              const SizedBox(width: Space.lg),
            ],
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: onTap == null ? colors.textMuted : null,
                ),
              ),
            ),
            ?trailing,
            const SizedBox(width: Space.lg),
          ],
        ),
      ),
    );
    for (final entry in items) {
      switch (entry) {
        case MenuDivider():
          divide = rows.isNotEmpty || heading != null;
        case MenuHeading(:final child):
          if (subject == null && rows.isEmpty && heading == null) {
            heading = Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.xl,
                0,
                Space.xl,
                Space.sm,
              ),
              child: DefaultTextStyle.merge(
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
                child: child,
              ),
            );
            divide = true;
          }
        case MenuAction(
          :final label,
          :final run,
          :final icon,
          :final enabled,
          :final brief,
        ):
          if (divide) divider();
          divide = false;
          count++;
          rows.add(
            (height) => row(
              height,
              label: label,
              icon: icon,
              onTap: enabled ? () => Navigator.of(context).pop(run) : null,
              trailing: brief == null ? null : Flexible(child: _Brief(brief)),
            ),
          );
        case MenuChooser(:final label, :final icon, :final run, :final enabled):
          if (divide) divider();
          divide = false;
          count++;
          rows.add(
            (height) => row(
              height,
              label: label,
              icon: icon,
              onTap: enabled ? () => Navigator.of(context).pop(run) : null,
              trailing: Icon(Icons.chevron_right, color: colors.textSecondary),
            ),
          );
      }
    }
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Where the handle would be.
          if (short) const SizedBox(height: Space.md),
          if (subject != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.xl,
                0,
                Space.xl,
                Space.md,
              ),
              child: Row(
                children: [
                  if (subject.art case final art?) ...[
                    art,
                    const SizedBox(width: Space.md),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          subject.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (subject.detail case final detail?)
                          DefaultTextStyle.merge(
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.textSecondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            child: detail,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
          ],
          ?heading,
          if (top case final top?) ...[top, const Divider(height: 1)],
          Flexible(
            child: LayoutBuilder(
              builder: (context, constraints) {
                var height = short ? 40.0 : 48.0;
                var foot = Space.sm;
                // On a short screen, where the rows as they are would not
                // all be on screen and a little shorter they would, they
                // are that much shorter: an account menu with everything
                // in it, on a phone on its side. A longer menu still keeps
                // its rows and scrolls.
                if (short && count > 0 && constraints.maxHeight.isFinite) {
                  final fitted = (constraints.maxHeight - lines) / count;
                  if (fitted < height && fitted >= _shortestRow) {
                    height = fitted;
                    foot = 0;
                  }
                }
                return ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.only(bottom: foot),
                  children: [for (final row in rows) row(height)],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// The keys that open the menu of what has the keyboard's focus, as on
/// Windows: the menu key, and Shift+F10.
const contextMenuKeys = <ShortcutActivator>[
  SingleActivator(LogicalKeyboardKey.contextMenu),
  SingleActivator(LogicalKeyboardKey.f10, shift: true),
];
