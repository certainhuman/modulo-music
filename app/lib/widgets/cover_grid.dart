import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/widgets/art_image.dart';

/// What a cover's menu offers: each entry's value is what choosing it does.
typedef CoverMenu = List<PopupMenuEntry<VoidCallback>> Function(BuildContext);

/// A mark in the corner of a cover, and what it means.
typedef CoverBadge = ({IconData icon, String label});

/// Marks an album in the signed-in person's library.
const inLibraryBadge = (icon: Icons.check, label: 'In your library');

/// Covers in rows, as many across as fit at about 160 wide, for a
/// [CustomScrollView].
class CoverGrid extends StatelessWidget {
  const CoverGrid({
    super.key,
    required this.count,
    required this.tile,
    this.titleLines = 2,
  });

  final int count;
  final Widget Function(int index) tile;

  /// How many lines each tile's title may take, as [CoverTile] is given.
  final int titleLines;

  static const _padding = 16.0;
  static const _gap = 16.0;
  static const _tileWidth = 160.0;

  @override
  Widget build(BuildContext context) {
    final text = MediaQuery.textScalerOf(context);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: _padding),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.crossAxisExtent;
          final across = math.max(2, (width + _gap) ~/ (_tileWidth + _gap));
          final tileWidth = (width - _gap * (across - 1)) / across;
          return SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: across,
              crossAxisSpacing: _gap,
              mainAxisSpacing: _gap,
              // The cover, then the title and one line of detail.
              mainAxisExtent:
                  tileWidth +
                  8 +
                  text.scale(20) * titleLines +
                  text.scale(16) +
                  4,
            ),
            itemCount: count,
            itemBuilder: (context, index) => tile(index),
          );
        },
      ),
    );
  }
}

/// A cover with its title under it. Tapping it opens what it is of; its
/// [menu], if it has one, opens from the button beside the title, a long
/// press, or a right click.
class CoverTile extends StatelessWidget {
  const CoverTile({
    super.key,
    required this.art,
    required this.title,
    required this.onTap,
    this.detail = '',
    this.badge,
    this.circle = false,
    this.icon = Icons.album,
    this.titleLines = 2,
    this.menu,
    this.menuTooltip = 'More',
  });

  final ArtSource? art;
  final String title;
  final String detail;
  final VoidCallback onTap;

  /// Marked in the cover's corner.
  final CoverBadge? badge;

  /// Round, as for an artist.
  final bool circle;

  /// Shown where there is no picture.
  final IconData icon;
  final int titleLines;
  final CoverMenu? menu;
  final String menuTooltip;

  Future<void> _showMenu(BuildContext context, Offset at) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final run = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        at & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: menu!(context),
    );
    run?.call();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final menu = this.menu;
    return InkWell(
      onTap: onTap,
      onLongPress: menu == null
          ? null
          : () {
              final box = context.findRenderObject()! as RenderBox;
              _showMenu(
                context,
                box.localToGlobal(box.size.center(Offset.zero)),
              );
            },
      onSecondaryTapUp: menu == null
          ? null
          : (details) => _showMenu(context, details.globalPosition),
      borderRadius: BorderRadius.circular(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) => Stack(
              children: [
                ArtImage(
                  source: art,
                  size: constraints.maxWidth,
                  icon: icon,
                  circle: circle,
                ),
                if (badge case final badge?)
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer,
                        shape: BoxShape.circle,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          badge.icon,
                          size: 16,
                          color: theme.colorScheme.onPrimaryContainer,
                          semanticLabel: badge.label,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: circle && menu == null
                      ? CrossAxisAlignment.center
                      : CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.bodyMedium,
                      maxLines: titleLines,
                      overflow: TextOverflow.ellipsis,
                      textAlign: circle && menu == null
                          ? TextAlign.center
                          : TextAlign.start,
                    ),
                    if (detail.isNotEmpty)
                      Text(
                        detail,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              if (menu != null)
                SizedBox.square(
                  dimension: 32,
                  child: PopupMenuButton<VoidCallback>(
                    tooltip: menuTooltip,
                    padding: EdgeInsets.zero,
                    iconSize: 20,
                    onSelected: (run) => run(),
                    itemBuilder: menu,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
