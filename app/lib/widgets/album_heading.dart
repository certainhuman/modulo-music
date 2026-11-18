import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/linked_text.dart';

/// The top of an album's page: the way back and what can be done with the
/// album, then its cover, its title and who made it.
class AlbumHeading extends ConsumerWidget {
  const AlbumHeading({
    super.key,
    required this.art,
    this.title,
    this.subtitle,
    this.actions = const [],
    this.buttons = const [],
  });

  final ArtSource? art;

  /// `null` while the album is loading or failed to load.
  final String? title;

  /// Who made it, linking to their pages, and the like.
  final List<LinkPart>? subtitle;

  /// Beside the way back: what can be done with the album.
  final List<Widget> actions;

  /// Under its title: the things done most, such as playing it.
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final title = this.title;
    return LayoutBuilder(
      builder: (context, constraints) {
        final cover = constraints.maxWidth >= 600 ? 160.0 : 112.0;
        return Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () => goBack(ref),
                  ),
                  const Spacer(),
                  ...actions,
                ],
              ),
              if (title != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  child: Row(
                    children: [
                      ArtImage(source: art, size: cover),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              style: theme.textTheme.titleLarge,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (subtitle case final subtitle?) ...[
                              const SizedBox(height: 4),
                              LinkedText(
                                subtitle,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                maxLines: 2,
                              ),
                            ],
                            if (buttons.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: buttons,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
