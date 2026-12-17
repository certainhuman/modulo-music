import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/sign_out.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/features/listening/listening_page.dart';
import 'package:modulo/features/share/share_links.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades_page.dart';
import 'package:modulo/features/upgrades/upgrades_status.dart';
import 'package:modulo/server/models.dart' show User;
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/theme/breakpoints.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/account_picture.dart';
import 'package:modulo/widgets/actions_menu.dart';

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

/// Opens the signed-in user's account menu. The picture shows progress
/// while audio upgrades are pending.
class AccountButton extends ConsumerWidget {
  const AccountButton({
    super.key,
    this.size = 32,
    this.padding = 4,
    this.atEnd = false,
  });

  /// The button in the page's top right corner opens its menu to the left.
  final bool atEnd;

  final double size;

  /// Around the picture, inside what can be pressed.
  final double padding;

  /// On a desktop the button sits at the top right of the page, over it:
  /// whatever runs along the page's top leaves this much room at its end.
  static const cornerRoom = 64.0;

  static final _menuStyle = DesktopMenu.flush.copyWith(
    alignment: AlignmentDirectional.topStart,
    backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
    elevation: const WidgetStatePropertyAll(0),
  );

  Widget _panel(Animation<double> animation, Widget rows) => AnimatedBuilder(
    animation: animation,
    builder: (context, child) {
      final closing = animation.status == AnimationStatus.reverse;
      final t = Motion.enter.transform(animation.value);
      return ExcludeSemantics(
        excluding: closing,
        child: IgnorePointer(
          ignoring: closing,
          child: PhysicalShape(
            clipper: _AccountReveal(t, size + 2 * padding, atEnd),
            clipBehavior: Clip.antiAlias,
            elevation: 8 * t,
            color: Palette.raised,
            child: child,
          ),
        ),
      );
    },
    child: Material(
      type: MaterialType.transparency,
      shape: const RoundedRectangleBorder(
        side: BorderSide(color: Colors.white12),
        borderRadius: BorderRadius.all(Radius.circular(Radii.panel)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          Space.xs,
          Space.sm,
          Space.xs,
          Space.xs,
        ),
        child: rows,
      ),
    ),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(sessionProvider).value?.user;
    final shell = context;
    final isAdmin = user?.isAdmin ?? false;
    // A desktop has the devices and the party by its player at all times.
    final desktop = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    final listening = ref.watch(listeningAvailableProvider);
    final picture = UpgradesMark(
      child: Padding(
        padding: EdgeInsets.all(padding),
        child: AccountPicture(user?.id ?? '', size: size),
      ),
    );
    return MoreButton(
      tooltip: 'Account',
      desktopStyle: _menuStyle,
      desktopPanel: _panel,
      // Line up the header picture with the button underneath it.
      desktopOffset: const Offset(-Space.lg, -Space.md),
      openChild: user == null
          ? null
          : SizedBox.square(dimension: size + 2 * padding),
      // So that someone made an administrator, or no longer one, is soon
      // offered what they now may do.
      onOpen: () => ref.read(sessionProvider.notifier).refreshUser(),
      entries: (context) => [
        if (user != null) ...[
          MenuHeading(_AccountHeading(user, picture, atEnd: atEnd)),
          const MenuDivider(),
        ],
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
            'Listening stats',
            () => openListening(ref),
            icon: Icons.headphones_outlined,
          ),
        MenuAction(
          'Shared links',
          () => openSharedLinks(ref),
          icon: Icons.link,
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
      child: picture,
    );
  }
}

/// Reveal the rows around the picture without moving or scaling their text.
class _AccountReveal extends CustomClipper<Path> {
  const _AccountReveal(this.progress, this.diameter, this.atEnd);

  final double progress;
  final double diameter;
  final bool atEnd;

  @override
  Path getClip(Size size) {
    final left = atEnd ? size.width - Space.lg - Space.xs - diameter : Space.lg;
    final button = Rect.fromLTWH(left, Space.md, diameter, diameter);
    // Uncover the name before the last rows come into view.
    final width = Curves.easeOut.transform(progress);
    final rect = Rect.fromLTRB(
      button.left * (1 - width),
      button.top * (1 - progress),
      button.right + (size.width - button.right) * width,
      button.bottom + (size.height - button.bottom) * progress,
    );
    final radius = Radius.lerp(
      Radius.circular(diameter / 2),
      const Radius.circular(Radii.panel),
      progress,
    )!;
    return Path()..addRRect(RRect.fromRectAndRadius(rect, radius));
  }

  @override
  bool shouldReclip(_AccountReveal old) =>
      progress != old.progress ||
      atEnd != old.atEnd ||
      diameter != old.diameter;
}

class _AccountHeading extends StatelessWidget {
  const _AccountHeading(this.user, this.picture, {required this.atEnd});

  final User user;
  final Widget picture;
  final bool atEnd;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = ModuloColors.of(context);
    // Keep all actions above the gesture bar on a phone in landscape.
    final compact = MediaQuery.sizeOf(context).height < 480;
    final menu = MenuController.maybeOf(context);
    final avatar = menu == null
        ? AccountPicture(user.id, size: compact ? 24 : 36)
        : ScaleTransition(
            scale: MoreButton.panelAnimationOf(menu)
                .drive(CurveTween(curve: Motion.enter))
                .drive(Tween(begin: 1.0, end: 1.2)),
            child: Tooltip(
              message: 'Close account menu',
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: menu.close,
                child: picture,
              ),
            ),
          );
    final heading = SizedBox(
      // Allow longer action rows to widen the menu, but cap the name.
      width: DesktopMenu.width - 2 * Space.lg,
      child: Row(
        children: [
          if (!atEnd) ...[avatar, const SizedBox(width: Space.md)],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(user.username, style: text.titleMedium),
                if (user.isAdmin && !compact)
                  Text('Administrator', style: text.bodySmall),
              ],
            ),
          ),
          if (user.isAdmin && compact)
            Tooltip(
              message: 'Administrator',
              child: Icon(
                Icons.verified_user_outlined,
                size: 16,
                color: colors.textSecondary,
              ),
            ),
          if (atEnd) ...[
            const SizedBox(width: Space.sm),
            avatar,
            const SizedBox(width: Space.xs),
          ],
        ],
      ),
    );
    return atEnd
        ? Align(alignment: Alignment.centerRight, child: heading)
        : heading;
  }
}
