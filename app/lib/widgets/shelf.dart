import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/breakpoints.dart';
import 'package:modulo/theme/tokens.dart';

/// The title over a part of a page: a shelf of covers, a list of songs.
/// Marked as a heading, so screen readers can move between them.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.title, {super.key, this.trailing});

  final String title;

  /// At the other end: "Show all".
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.lg,
        Space.xl,
        Space.sm,
        Space.sm,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(title, style: theme.textTheme.titleLarge),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A titled row of covers that scrolls sideways. On a wide screen, arrows
/// at the title's end scroll it a page at a time.
class Shelf extends StatefulWidget {
  const Shelf({
    super.key,
    required this.title,
    required this.count,
    required this.tile,
    this.tileWidth = 168,
    this.tileHeight,
    this.action,
    this.header,
  });

  final String title;

  /// Beside the title: "Show all".
  final Widget? action;

  /// Between the title and the covers: chips choosing what they are.
  final Widget? header;
  final int count;
  final Widget Function(int index) tile;
  final double tileWidth;

  /// How tall each tile is; worked out for a cover with two lines under it
  /// unless given.
  final double? tileHeight;

  @override
  State<Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<Shelf> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _page(int direction) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final target =
        (position.pixels + direction * position.viewportDimension * 0.8).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = MediaQuery.textScalerOf(context);
    final wide = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    // The tile's own padding, the cover, a line of title and one of detail.
    final height =
        widget.tileHeight ??
        widget.tileWidth + Space.sm + text.scale(20) + text.scale(18) + 4;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(
          widget.title,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?widget.action,
              if (wide)
                ListenableBuilder(
                  listenable: _scroll,
                  builder: (context, _) {
                    final position = _scroll.hasClients
                        ? _scroll.position
                        : null;
                    final atStart =
                        position == null ||
                        !position.hasContentDimensions ||
                        position.pixels <= position.minScrollExtent;
                    final atEnd =
                        position == null ||
                        !position.hasContentDimensions ||
                        position.pixels >= position.maxScrollExtent;
                    if (atStart && atEnd) return const SizedBox.shrink();
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Scroll back',
                          iconSize: 20,
                          visualDensity: VisualDensity.compact,
                          onPressed: atStart ? null : () => _page(-1),
                          icon: const Icon(Icons.chevron_left),
                        ),
                        IconButton(
                          tooltip: 'Scroll forward',
                          iconSize: 20,
                          visualDensity: VisualDensity.compact,
                          onPressed: atEnd ? null : () => _page(1),
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    );
                  },
                ),
            ],
          ),
        ),
        ?widget.header,
        SizedBox(
          height: height,
          child: ListView.separated(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: Space.sm),
            itemCount: widget.count,
            separatorBuilder: (_, _) => const SizedBox(width: Space.xs),
            itemBuilder: (context, index) =>
                SizedBox(width: widget.tileWidth, child: widget.tile(index)),
          ),
        ),
      ],
    );
  }
}

/// A row of chips, one of which is chosen: which part of a library or of
/// search results is shown. They wrap onto more lines where they do not
/// fit, or, [oneLine], stay on one and scroll along it.
class FilterChips<T> extends StatelessWidget {
  const FilterChips({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onSelected,
    this.padding = const EdgeInsets.symmetric(horizontal: Space.lg),
    this.more = const [],
    this.oneLine = false,
  });

  /// After the chips that choose: one that filters, say.
  final List<Widget> more;

  final List<T> values;
  final T selected;
  final String Function(T value) label;
  final ValueChanged<T> onSelected;
  final EdgeInsetsGeometry padding;

  /// On one line however many there are, for where the height is short.
  final bool oneLine;

  @override
  Widget build(BuildContext context) {
    final chips = [
      for (final value in values)
        _InView(
          chosen: oneLine && value == selected,
          child: ChoiceChip(
            label: Text(label(value)),
            selected: value == selected,
            // Dark words on the light chip that is chosen.
            labelStyle: Theme.of(context).textTheme.labelMedium?.copyWith(
              fontSize: 13,
              color: value == selected ? Palette.panel : Palette.text,
            ),
            selectedColor: Palette.text,
            backgroundColor: Palette.selected,
            onSelected: (_) => onSelected(value),
          ),
        ),
      ...more,
    ];
    if (oneLine) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: padding,
        child: Row(spacing: Space.sm, children: chips),
      );
    }
    return Padding(
      padding: padding,
      child: Wrap(spacing: Space.sm, runSpacing: Space.sm, children: chips),
    );
  }
}

/// A chip on a line of them that scrolls, brought into view once chosen,
/// as by a swipe to its list, if it is out of view at either end.
class _InView extends StatefulWidget {
  const _InView({required this.chosen, required this.child});

  final bool chosen;
  final Widget child;

  @override
  State<_InView> createState() => _InViewState();
}

class _InViewState extends State<_InView> {
  @override
  void initState() {
    super.initState();
    if (widget.chosen) _bring(moving: false);
  }

  @override
  void didUpdateWidget(_InView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.chosen && !oldWidget.chosen) _bring(moving: true);
  }

  void _bring({required bool moving}) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final line = Scrollable.maybeOf(context)?.position;
        final chip = context.findRenderObject();
        if (line == null || chip == null) return;
        final duration = moving && !Motion.reduced(context)
            ? Motion.slide
            : Duration.zero;
        for (final policy in [
          ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ]) {
          line
              .ensureVisible(
                chip,
                alignmentPolicy: policy,
                duration: duration,
                curve: Motion.enter,
              )
              .ignore();
        }
      });

  @override
  Widget build(BuildContext context) => widget.child;
}
