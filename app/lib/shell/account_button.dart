import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/devices_sheet.dart';
import 'package:modulo/features/upgrades/upgrades_sheet.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';

/// The signed-in person's initial, in a circle: opens Settings, and for
/// administrators Administration, or signs them out.
class AccountButton extends ConsumerWidget {
  const AccountButton({super.key, this.size = 32});

  final double size;

  /// On a desktop the button sits at the top right of the page, over it:
  /// whatever runs along the page's top leaves this much room at its end.
  static const cornerRoom = 64.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final user = ref.watch(sessionProvider).value?.user;
    final name = user?.username ?? '';
    final shell = context;
    return PopupMenuButton<VoidCallback>(
      tooltip: 'Account',
      position: PopupMenuPosition.under,
      onSelected: (run) => run(),
      // So that someone made an administrator, or no longer one, is soon
      // offered what they now may do.
      onOpened: () => ref.read(sessionProvider.notifier).refreshUser(),
      itemBuilder: (context) => [
        if (user != null)
          PopupMenuItem(
            enabled: false,
            child: Text(
              user.isAdmin ? '$name, administrator' : name,
              style: theme.textTheme.bodySmall,
            ),
          ),
        // Here as well as by the player, which a phone shows only while
        // something plays here.
        PopupMenuItem(
          value: () => showDevices(shell),
          child: const Text('Devices'),
        ),
        // Here as well as by the player, which says nothing once they end.
        PopupMenuItem(
          value: () => showUpgradesSheet(shell),
          child: const Text('Upgrades'),
        ),
        if (user?.isAdmin ?? false)
          PopupMenuItem(
            value: () => openPlace(ref, const AdminPlace()),
            child: const Text('Administration'),
          ),
        PopupMenuItem(
          value: () => openPlace(ref, const SettingsPlace()),
          child: const Text('Settings'),
        ),
        PopupMenuItem(
          value: () async {
            // Stop the music first: it belongs to the account being left.
            await ref.read(playbackProvider.notifier).stop();
            await ref.read(sessionProvider.notifier).signOut();
          },
          child: const Text('Sign out'),
        ),
      ],
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: CircleAvatar(
          radius: size / 2,
          backgroundColor: colors.accent,
          foregroundColor: colors.onAccent,
          child: Text(
            name.isEmpty ? '?' : name.characters.first.toUpperCase(),
            style: theme.textTheme.labelLarge?.copyWith(color: colors.onAccent),
          ),
        ),
      ),
    );
  }
}
