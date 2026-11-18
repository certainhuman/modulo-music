import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// A strip across the top of the page while the server cannot be reached,
/// saying so and offering to try again. Takes no space otherwise.
class OfflineBanner extends ConsumerWidget {
  const OfflineBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(onlineProvider)) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return Material(
      color: colors.raised,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          start: Space.lg,
          end: Space.xs,
          top: Space.xs,
          bottom: Space.xs,
        ),
        child: Row(
          children: [
            Icon(Icons.cloud_off, size: 18, color: colors.accent),
            const SizedBox(width: Space.md),
            Expanded(
              child: Text(
                'Offline. Showing what is saved on this device, and looking '
                'for the server.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
            TextButton(
              onPressed: () => ref.read(connectionMonitorProvider).checkNow(),
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}
