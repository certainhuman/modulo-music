import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/shell/account_button.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// A strip across the top of the page while the server cannot be reached,
/// saying so and offering to try again. Takes no space otherwise.
class OfflineBanner extends ConsumerWidget {
  const OfflineBanner({super.key, this.endRoom = 0});

  /// Room left free at the strip's end, for what the shell puts over the
  /// page there: the account button, on a desktop.
  final double endRoom;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(onlineProvider)) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return Material(
      color: colors.raised,
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: Space.lg,
          end: endRoom > Space.xs ? CornerRoom.of(context) : Space.xs,
          top: Space.xs,
          bottom: Space.xs,
        ),
        child: Row(
          children: [
            Icon(Icons.cloud_off, size: 18, color: colors.accent),
            const SizedBox(width: Space.md),
            Expanded(
              child: Text(
                'Offline. Showing what is downloaded to this device, and '
                'looking for the server.',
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
