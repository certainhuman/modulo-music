import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/sign_out.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades_page.dart';
import 'package:modulo/features/upgrades/upgrades_status.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/features/share/share_links.dart';

/// What a desktop page leaves free at its top right corner, for what sits
/// over it there: the account button, and in the seamless way of the
/// title bar the window's buttons too.
class CornerRoom extends InheritedWidget {
  const CornerRoom({super.key, required this.room, required super.child});

  final double room;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CornerRoom>()?.room ??
      AccountButton.cornerRoom;

  @override
  bool updateShouldNotify(CornerRoom oldWidget) => room != oldWidget.room;
}

/// The signed-in person's initial, in a circle: opens Settings, and for
/// administrators Administration, or signs them out. While upgrades they
/// asked for wait or are under way, it is marked with how many and how far
/// along, and its menu's way to them says how they are going.
class AccountButton extends ConsumerWidget {
  const AccountButton({super.key, this.size = 32, this.padding = 4});

  final double size;

  /// Around the picture, inside what can be pressed.
  final double padding;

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
    // On a screen as short as a phone on its side, the rows are a little
    // shorter, so that every one of them is on screen at once.
    final rowHeight = MediaQuery.sizeOf(context).height < 480
        ? 40.0
        : kMinInteractiveDimension;
    // A way somewhere, and how things are going there, in a few words.
    Widget withBrief(String label, String? brief) => switch (brief) {
      null => Text(label),
      final brief => Row(
        children: [
          Text(label),
          const SizedBox(width: Space.lg),
          Flexible(
            child: Text(
              brief,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
        ],
      ),
    };
    return PopupMenuButton<VoidCallback>(
      tooltip: 'Account',
      position: PopupMenuPosition.under,
      onSelected: (run) => run(),
      // So that someone made an administrator, or no longer one, is soon
      // offered what they now may do.
      onOpened: () => ref.read(sessionProvider.notifier).refreshUser(),
      itemBuilder: (context) => [
        // Only a name, so no taller than its words: room for the rest on a
        // phone on its side.
        if (user != null)
          PopupMenuItem(
            enabled: false,
            height: 32,
            child: Text(
              user.isAdmin ? '$name, administrator' : name,
              style: theme.textTheme.bodySmall,
            ),
          ),
        // Here as well as by the player, which a phone shows only while
        // something plays here.
        PopupMenuItem(
          height: rowHeight,
          value: () => showDevices(shell),
          child: const Text('Devices'),
        ),
        // With whose it is, or how many listen.
        PopupMenuItem(
          height: rowHeight,
          value: () => showParty(shell),
          child: withBrief(
            'Listen party',
            partyInWords(ref.read(partyProvider)),
          ),
        ),
        // With, while any waits or is under way, how they are going, and
        // once they ended, how, until they are looked at.
        PopupMenuItem(
          height: rowHeight,
          value: () => openUpgrades(ref),
          child: withBrief(
            'Upgrades',
            ref.read(upgradesSummaryProvider)?.brief ??
                switch (ref.read(endedUnseenProvider)) {
                  final ended when ended.isNotEmpty => endedBrief(ended),
                  _ => null,
                },
          ),
        ),
        PopupMenuItem(
          height: rowHeight,
          value: () => openSharedLinks(ref),
          child: const Text('Shared links'),
        ),
        if (user?.isAdmin ?? false)
          PopupMenuItem(
            height: rowHeight,
            value: () => openPlace(ref, const AdminPlace()),
            child: const Text('Administration'),
          ),
        PopupMenuItem(
          height: rowHeight,
          value: () => openPlace(ref, const SettingsPlace()),
          child: const Text('Settings'),
        ),
        PopupMenuItem(
          height: rowHeight,
          value: () => signOutHere(shell, ref),
          child: const Text('Sign out'),
        ),
      ],
      child: UpgradesMark(
        child: Padding(
          padding: EdgeInsets.all(padding),
          child: CircleAvatar(
            radius: size / 2,
            backgroundColor: colors.accent,
            foregroundColor: colors.onAccent,
            child: Text(
              name.isEmpty ? '?' : name.characters.first.toUpperCase(),
              style: theme.textTheme.labelLarge?.copyWith(
                color: colors.onAccent,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
