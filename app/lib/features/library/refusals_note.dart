import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/theme/modulo_theme.dart';

/// Says, where they were made, which of the edits made without the server
/// it then refused, and so were undone: those [which] lets through. Each
/// stays until dismissed. Nothing while there are none.
class RefusalsNote extends ConsumerWidget {
  const RefusalsNote({super.key, required this.which});

  final bool Function(Edit edit) which;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final refusals = [
      for (final refusal in ref.watch(refusalsProvider))
        if (which(refusal.edit)) refusal,
    ];
    if (refusals.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final refusal in refusals)
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 4),
            child: Row(
              children: [
                Icon(
                  Icons.error_outline,
                  size: 16,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    refusal.words,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: ModuloColors.of(context).textSecondary,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Dismiss',
                  iconSize: 18,
                  icon: const Icon(Icons.close),
                  onPressed: () =>
                      ref.read(refusalsProvider.notifier).dismiss(refusal),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
