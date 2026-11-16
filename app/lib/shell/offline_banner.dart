import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';

/// A strip across the top of the page while the server cannot be reached,
/// saying so and offering to try again. Takes no space otherwise.
class OfflineBanner extends ConsumerWidget {
  const OfflineBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(onlineProvider)) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.only(left: 16, right: 4),
        child: Row(
          children: [
            Icon(Icons.cloud_off, size: 18, color: colors.onTertiaryContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Offline. Showing what is saved on this device.',
                style: TextStyle(color: colors.onTertiaryContainer),
              ),
            ),
            TextButton(
              // Asks the server again for everything on screen. Whichever
              // answer arrives first puts the app back online.
              onPressed: () {
                ref.invalidate(sessionProvider);
                ref.invalidate(albumsProvider);
                ref.invalidate(albumProvider);
              },
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}
