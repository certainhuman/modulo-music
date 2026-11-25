import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_flight.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/play_button.dart';

/// Something to go straight back to, at the top of Home.
class Shortcut {
  const Shortcut({
    required this.title,
    required this.art,
    required this.place,
    this.play,
  });

  final String title;
  final CollectionArt art;
  final Place place;

  /// Plays it without opening it, where that can be done from here.
  final VoidCallback? play;
}

/// The places most likely wanted next, two to four across as the width
/// allows: favourites, what was played lately, playlists, what was added.
class ShortcutGrid extends StatelessWidget {
  const ShortcutGrid({super.key, required this.shortcuts});

  final List<Shortcut> shortcuts;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, 0),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final across = width >= 1000 ? 4 : (width >= 600 ? 3 : 2);
        const gap = Space.sm;
        final tile = (width - gap * (across - 1)) / across;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final shortcut in shortcuts)
              SizedBox(
                width: tile,
                child: _ShortcutTile(shortcut: shortcut),
              ),
          ],
        );
      },
    ),
  );
}

class _ShortcutTile extends ConsumerStatefulWidget {
  const _ShortcutTile({required this.shortcut});

  final Shortcut shortcut;

  @override
  ConsumerState<_ShortcutTile> createState() => _ShortcutTileState();
}

class _ShortcutTileState extends ConsumerState<_ShortcutTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final shortcut = widget.shortcut;
    final play = shortcut.play;
    final narrow = MediaQuery.sizeOf(context).width < 840;
    final height = narrow ? 56.0 : 64.0;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered ? colors.selected : colors.raised,
        borderRadius: BorderRadius.circular(Radii.cover),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            ArtTakeoff.from(context);
            openPlace(ref, shortcut.place);
          },
          child: SizedBox(
            height: height,
            child: Row(
              children: [
                if (shortcut.art is MosaicArt)
                  CollectionArtView(art: shortcut.art, size: height)
                else
                  ArtTakeoff(
                    size: height,
                    circle: shortcut.art is PhotoArt,
                    tag: shortcut.place,
                    picture: (size, standIn) => CollectionArtView(
                      art: shortcut.art,
                      size: size,
                      standIn: standIn,
                    ),
                  ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Text(
                    shortcut.title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                // On a phone, with no pointer to bring it up and little
                // room, a shortcut opens; the page has the play button.
                if (play != null && !narrow)
                  AnimatedOpacity(
                    opacity: _hovered ? 1 : 0,
                    duration: Motion.reduced(context)
                        ? Duration.zero
                        : Motion.hover,
                    child: Padding(
                      padding: const EdgeInsets.only(right: Space.sm),
                      child: PlayButton(
                        size: 36,
                        tooltip: 'Play ${shortcut.title}',
                        onPressed: play,
                      ),
                    ),
                  )
                else
                  const SizedBox(width: Space.sm),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
