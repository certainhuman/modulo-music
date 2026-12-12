import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/sign_out.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/features/imports/imports.dart';
import 'package:modulo/features/imports/imports_page.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/features/listening/listening_page.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades_page.dart';
import 'package:modulo/features/upgrades/upgrades_status.dart';
import 'package:modulo/shell/adaptive_shell.dart' show desktopBreakpoint;
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/widgets/account_picture.dart';
import 'package:modulo/widgets/actions_menu.dart';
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

/// The signed-in person's picture: opens Settings, and for administrators
/// Administration, or signs them out. While upgrades they asked for wait or
/// are under way, it is marked with how many and how far along, and its
/// menu's way to them says how they are going.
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
    final user = ref.watch(sessionProvider).value?.user;
    final name = user?.username ?? '';
    final shell = context;
    final isAdmin = user?.isAdmin ?? false;
    // A desktop has the devices and the party by its player at all times.
    final desktop = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    final canImport = ref.watch(canImportProvider);
    final listening = ref.watch(listeningAvailableProvider);
    return MoreButton(
      tooltip: 'Account',
      // So that someone made an administrator, or no longer one, is soon
      // offered what they now may do.
      onOpen: () => ref.read(sessionProvider.notifier).refreshUser(),
      entries: (context) => [
        if (user != null)
          MenuHeading(
            name,
            mark: isAdmin
                ? (Icons.admin_panel_settings_outlined, 'Administrator')
                : null,
          ),
        const MenuDivider(),
        // On a phone, here as well as by the player, which it shows only
        // while something plays here.
        if (!desktop) ...[
          MenuAction(
            'Devices',
            () => showDevices(shell),
            icon: Icons.devices_outlined,
          ),
          // With whose it is, or how many listen.
          MenuAction(
            'Listen party',
            () => showParty(shell),
            icon: Icons.groups_outlined,
            brief: partyInWords(ref.read(partyProvider)),
          ),
          const MenuDivider(),
        ],
        // With, while any waits or is under way, how they are going, and
        // once they ended, how, until they are looked at.
        MenuAction(
          'Upgrades',
          () => openUpgrades(ref),
          icon: Icons.auto_awesome_outlined,
          brief:
              ref.read(upgradesSummaryProvider)?.brief ??
              switch (ref.read(endedUnseenProvider)) {
                final ended when ended.isNotEmpty => endedBrief(ended),
                _ => null,
              },
        ),
        // What they listened to lately, where the server says.
        if (listening)
          MenuAction(
            'Listening',
            () => openListening(ref),
            icon: Icons.headphones_outlined,
          ),
        MenuAction(
          'Shared links',
          () => openSharedLinks(ref),
          icon: Icons.link,
        ),
        // Also under the library's "+", which a phone lacks and a desktop
        // hides while its sidebar is folded.
        if (canImport)
          MenuAction(
            'Bring in from elsewhere',
            () => openImports(ref),
            icon: Icons.move_to_inbox_outlined,
          ),
        const MenuDivider(),
        if (isAdmin)
          MenuAction(
            'Administration',
            () => openPlace(ref, const AdminPlace()),
            icon: Icons.admin_panel_settings_outlined,
          ),
        MenuAction(
          'Settings',
          () => openPlace(ref, const SettingsPlace()),
          icon: Icons.settings_outlined,
        ),
        const MenuDivider(),
        MenuAction(
          'Sign out',
          () => signOutHere(shell, ref),
          icon: Icons.logout,
        ),
      ],
      child: UpgradesMark(
        child: Padding(
          padding: EdgeInsets.all(padding),
          child: AccountPicture(user?.id ?? '', size: size),
        ),
      ),
    );
  }
}
