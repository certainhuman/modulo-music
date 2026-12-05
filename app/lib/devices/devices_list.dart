import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/device_choice.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/device_parts.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/player_showing.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/set_large.dart';

bool _inPlayer(BuildContext context) =>
    context.findAncestorWidgetOfExactType<FullPlayer>() != null;

/// Shows the account's devices where the player is, with nothing opened
/// over it: in the panel at the right of a window wide enough for one, and
/// otherwise in the full player, beside what is up next and the lyrics.
/// From inside the full player, that is where they show.
///
/// With [toggle], as from their button, they go again if they are showing.
void showDevices(BuildContext context, {bool toggle = false}) {
  final container = ProviderScope.containerOf(context, listen: false);
  if (_inPlayer(context)) {
    final showing = container.read(playerShowingProvider.notifier);
    toggle
        ? showing.toggle(PlayerShowing.devices)
        : showing.show(PlayerShowing.devices);
  } else if (MediaQuery.sizeOf(context).width >= DesktopPanels.from) {
    final panel = container.read(rightPanelProvider.notifier);
    toggle ? panel.toggle(RightPanel.devices) : panel.show(RightPanel.devices);
  } else {
    showFullPlayer(context, showing: PlayerShowing.devices);
  }
}

/// Where the music is while the app controls [remote], in a few words.
String whereItPlays(RemoteDevice remote) => switch (remote) {
  _ when !remote.online => 'Reconnecting to ${remote.name}',
  _ when !remote.hasQueue => 'Controlling ${remote.name}',
  _ when remote.playing => 'Playing on ${remote.name}',
  _ => 'Paused on ${remote.name}',
};

/// Shows the devices, and hides them again where they show beside it:
/// highlighted while they show, and while the app controls another device.
///
/// It is where the player says where its music is, when that is not here:
/// lit while another device plays it, and marked at its corner, so that it
/// is plain what the mark is about, with waiting while the music moves or
/// the device is reconnecting or slow to answer, and with a broken link, in
/// the color of something wrong, once it can't be reached. In words, it
/// says so when pointed at, and to assistive technology.
class DevicesButton extends ConsumerWidget {
  const DevicesButton({super.key, this.size = 20, this.forThumb = false});

  final double size;

  /// On a phone: as large as a thumb needs.
  final bool forThumb;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playback = ref.watch(playbackProvider);
    final devices = ref.watch(devicesProvider);
    final remote = playback.remote;
    // Where the music is, while that is not simply here.
    final where = remote != null || devices.moving != null
        ? whereLine(playback, devices, inPlayer: true, onPhone: false)
        : null;
    final scheme = Theme.of(context).colorScheme;
    final colors = ModuloColors.of(context);
    // Where pressing it shows the devices beside it, it says whether they
    // show; where it opens the player on them, there is nothing to say.
    final inPlayer = _inPlayer(context);
    final beside =
        inPlayer || MediaQuery.sizeOf(context).width >= DesktopPanels.from;
    final open =
        beside &&
        (inPlayer
            ? ref.watch(playerShowingProvider) == PlayerShowing.devices
            : ref.watch(rightPanelProvider) == RightPanel.devices);
    // At the foot of a phone's player it is one of the pills there, and
    // filled as they are while what it shows is shown.
    final filled = open && inPlayer && forThumb;
    final color = filled
        ? colors.panel
        : where != null || open
        ? scheme.primary
        : forThumb
        ? scheme.onSurface
        : colors.textSecondary;
    final device = Icon(where == null ? Icons.devices_other : Icons.devices);
    // What is out of the ordinary, over the corner of the devices it is
    // about, in a color of its own: never the devices icon's.
    final mark = switch (where) {
      null => null,
      _ when where.waits => WaitingMark(
        color: filled ? scheme.primary : scheme.onSurface,
        size: size * 0.6,
        waitsFor: where.moves ? WaitsFor.move : WaitsFor.answer,
        toHere: where.toHere,
      ),
      _ when where.outOfTouch => Icon(
        Icons.link_off,
        size: size * 0.7,
        color: whereColor(context, where),
      ),
      _ => null,
    };
    return IconButton(
      tooltip: where?.text ?? 'Devices',
      isSelected: beside ? open : null,
      iconSize: size,
      visualDensity: forThumb ? VisualDensity.standard : VisualDensity.compact,
      constraints: forThumb
          ? const BoxConstraints(minWidth: 48, minHeight: 48)
          : null,
      style: filled
          ? IconButton.styleFrom(
              backgroundColor: scheme.onSurface,
              foregroundColor: colors.panel,
            )
          : null,
      color: color,
      // Where the platform does not speak announcements, a change of where
      // the music is, which the shell announces elsewhere, is spoken here
      // as it happens: the button's own node, which this is part of, says
      // it.
      icon: Semantics(
        liveRegion: where != null && !MediaQuery.supportsAnnounceOf(context),
        child: mark == null
            ? device
            : Badge(
                label: mark,
                // Nothing behind it: its color sets it apart.
                backgroundColor: Colors.transparent,
                padding: EdgeInsets.zero,
                largeSize: size * 0.7,
                alignment: AlignmentDirectional.bottomEnd,
                offset: Offset(size * 0.1, -size * 0.55),
                child: device,
              ),
      ),
      onPressed: () => showDevices(context, toggle: true),
    );
  }
}

/// The icon for a kind of device.
IconData platformIcon(String? platform) => switch (platform) {
  'android' || 'ios' => Icons.smartphone,
  'windows' || 'linux' || 'macos' => Icons.computer,
  'web' => Icons.language,
  _ => Icons.devices_other,
};

/// How long ago, in a few words.
String agoInWords(Duration ago) => switch (ago) {
  _ when ago.inMinutes < 1 => 'just now',
  _ when ago.inHours < 1 =>
    '${ago.inMinutes} ${ago.inMinutes == 1 ? 'minute' : 'minutes'} ago',
  _ when ago.inDays < 1 =>
    '${ago.inHours} ${ago.inHours == 1 ? 'hour' : 'hours'} ago',
  _ => '${ago.inDays} ${ago.inDays == 1 ? 'day' : 'days'} ago',
};

/// What a device plays, in a few words: its track and who made it.
String? _what(QueueItem? current) => switch (current) {
  null => null,
  _ when current.track.artist.isEmpty => current.track.title,
  _ => '${current.track.title} · ${current.track.artist}',
};

/// This device and the account's others: what each plays, and, by each,
/// what tapping it does (see [tapDoes]): the music goes to it, or it is
/// controlled. The other thing a device offers is beside that, in a word or
/// two, and says the rest when pointed at or read out.
///
/// It is part of the player, not something opened over it: what is chosen
/// happens with the list still there, which then shows it happening. And it
/// is short: a device is its name, what it plays, and what can be done.
class DevicesList extends ConsumerWidget {
  const DevicesList({super.key, this.volume = true, this.atFoot = false});

  /// Whether the device the player controls has its volume here, and this
  /// one too while it is turned down: where the player around the list has
  /// that itself, once is enough.
  final bool volume;

  /// On a phone: the devices are at the foot of the room they have, by the
  /// player's controls, where a thumb reaches them, rather than at its top.
  final bool atFoot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ModuloColors.of(context);
    final devices = ref.watch(devicesProvider);
    final online = ref.watch(onlineProvider);
    final playback = ref.watch(playbackProvider);
    final sync = ref.read(playbackSyncProvider);
    final now = ref.watch(clockProvider)();

    final remote = playback.remote;
    // What this device itself plays, whichever device the app controls.
    final local = playback.here ?? playback;
    final here = holdingHere(local);
    final from = musicSource(playback);
    final source = from == null ? here : holdingOf(from);
    final music = from == null ? local.current : from.state?.current;
    final moving = devices.moving;

    final Widget thisRow;
    {
      final waiting = moving != null && moving.to == null;
      String? does;
      VoidCallback? tap;
      _Offer? offer;
      if (remote != null && !waiting) {
        final there = holdingOf(remote);
        final tapped = tapDoes(
          source: there,
          target: here,
          handedOver: devices.handedTo == remote.id,
        );
        if (tapped == TapDoes.move) {
          does = 'Bring here';
          tap = () => sync.moveHere(remote);
          offer = _Offer(
            'Switch back',
            'Stop controlling',
            sync.controlThisDevice,
          );
        } else {
          does = 'Switch back';
          tap = sync.controlThisDevice;
          if (remote.state?.current case final theirs?) {
            offer = _Offer(
              'Bring here',
              'Replace with "${theirs.track.title}"',
              () => sync.moveHere(remote),
            );
          }
        }
      }
      thisRow = _DeviceTile(
        icon: platformIcon(thisPlatform),
        name: 'This device',
        what: _what(local.current),
        mark: switch (local.current) {
          null => null,
          _ => local.playing ? _Mark.playing : _Mark.paused,
        },
        chosen: remote == null,
        does: does,
        waiting: waiting,
        waitingFor: 'Moving music here',
        toHere: true,
        onTap: tap,
        offer: offer,
        controls: volume && remote == null ? const DeviceVolume() : null,
      );
    }

    Widget otherRow(RemoteDevice listed) {
      final chosen = remote?.id == listed.id;
      // The one controlled, as the player shows it.
      final device = chosen ? remote! : listed;
      final waiting = moving != null && moving.to == device.id;
      final theirs = device.state?.current;
      _Offer playItHere(QueueItem item) => _Offer(
        'Play here',
        'Play "${item.track.title}" here',
        () => sync.moveHere(device, play: true),
      );
      String? does;
      VoidCallback? tap;
      _Offer? offer;
      if (waiting) {
        offer = _Offer('Cancel', 'Cancel moving', sync.cancelMove);
      } else if (chosen) {
        // It has nothing, and what waits here can go to it.
        final mine = local.current;
        if (device.online && !device.hasQueue && mine != null) {
          offer = _Offer(
            'Move to it',
            'Move "${mine.track.title}" to it',
            () => sync.moveTo(device),
          );
        }
      } else if (!device.online || device.asleep) {
        // Nothing sent to it would start; what it has can play here.
        if (theirs != null) offer = playItHere(theirs);
      } else {
        final target = holdingOf(device);
        if (tapDoes(source: source, target: target) == TapDoes.move) {
          does = 'Move to it';
          tap = () => sync.moveTo(device);
        } else {
          does = 'Control';
          tap = () => sync.control(device);
        }
        offer = switch (rowOffers(source: source, target: target)) {
          RowOffers.nothing => null,
          RowOffers.controlOnly => _Offer(
            'Control',
            'Control without moving',
            () => sync.control(device),
          ),
          RowOffers.playHere => playItHere(theirs!),
          RowOffers.replace => _Offer(
            'Move to it',
            'Replace with "${music!.track.title}"',
            () => sync.moveTo(device),
          ),
        };
      }
      final ago = agoInWords(now.difference(device.seenAt));
      final (what, said) = switch (device) {
        _ when device.online && device.asleep => (
          'Asleep · open Modulo on it',
          'Asleep: open Modulo on it to play there',
        ),
        _ when device.online => (_what(theirs), null),
        _ when chosen => (
          devices.cantReach ? "Can't be reached" : 'Reconnecting',
          null,
        ),
        // Gone, with something to carry on from.
        _ => (
          [?theirs?.track.title, ago].join(' · '),
          [
            'Last played $ago',
            if (theirs != null) theirs.track.title,
          ].join(': '),
        ),
      };
      // Gone, it can be taken off the list until it is back: an old one,
      // say, signed in again since under another name.
      final removable =
          !device.online && !chosen && online && devices.connected;
      return _DeviceTile(
        key: ValueKey(device.id),
        icon: platformIcon(device.platform),
        name: device.name,
        what: what,
        said: said,
        mark: switch (theirs) {
          _ when !device.online || device.asleep => null,
          null => null,
          _ => device.playing ? _Mark.playing : _Mark.paused,
        },
        offline: !device.online,
        chosen: chosen,
        does: does,
        waiting: waiting,
        waitingFor: 'Moving music to it',
        onTap: tap,
        offer: offer,
        onRemove: removable ? () => sync.forget(device) : null,
        controls: volume && chosen ? const DeviceVolume() : null,
      );
    }

    final others = devices.listed(remote);
    final rows = [
      thisRow,
      for (final device in others) otherRow(device),
      if (!online)
        _Note(
          'Your other devices show up when the server is reachable.',
          color: colors.textSecondary,
        )
      else if (!devices.connected)
        _Note('Looking for devices…', color: colors.textSecondary)
      else if (others.isEmpty)
        _Note(
          'Sign in to Modulo on another device to see it here.',
          color: colors.textSecondary,
        ),
    ];
    const padding = EdgeInsets.symmetric(
      horizontal: Space.sm,
      vertical: Space.xs,
    );
    if (!atFoot) return ListView(padding: padding, children: rows);
    // As far down as they go while there is room to spare, and scrolled,
    // from the first of them, once there is not.
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: padding,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: constraints.maxHeight - padding.vertical,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.sm, Space.sm, Space.sm, 0),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
    ),
  );
}

/// The other thing a device offers, beside what tapping it does.
class _Offer {
  const _Offer(this.label, this.says, this.run);

  /// On its button: a word or two.
  final String label;

  /// What it does, in full: said when it is pointed at, and to assistive
  /// technology. What it replaces, or plays, is named here.
  final String says;
  final VoidCallback run;
}

/// How what a device has is marked: rays that move while it plays, and
/// draw in while it is paused.
enum _Mark { playing, paused }

/// A device, in a row: its name, what it has, and at the end what tapping
/// it does, and the other thing it offers.
class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    super.key,
    required this.icon,
    required this.name,
    required this.chosen,
    required this.waitingFor,
    this.what,
    this.said,
    this.mark,
    this.offline = false,
    this.does,
    this.waiting = false,
    this.toHere = false,
    this.onTap,
    this.offer,
    this.onRemove,
    this.controls,
  });

  final IconData icon;
  final String name;

  /// Under its name: what it plays, or how it is out of touch. `null` with
  /// nothing to say, which is not said.
  final String? what;

  /// [what] as assistive technology is told it, where the few words shown
  /// lean on how they look.
  final String? said;
  final _Mark? mark;

  /// The device the app controls.
  final bool chosen;
  final bool offline;

  /// What tapping it does, in a word or two.
  final String? does;

  /// Whether music is on its way to it, and how that is said.
  final bool waiting;
  final String waitingFor;

  /// Whether the music on its way comes to this device, not from it.
  final bool toHere;

  /// `null` where tapping makes no sense.
  final VoidCallback? onTap;
  final _Offer? offer;

  /// Takes it off the list, at the row's end, where it can be.
  final VoidCallback? onRemove;

  /// The device's own controls, for the one the app controls.
  final Widget? controls;

  /// How wide a device's icon is; and, set large, the round mark it is in.
  static const _icon = 24.0;
  static const _mark = 34.0;

  /// How much of a row what tapping it does may take, and the other thing
  /// it offers: with large text they are made to fit, so that the name
  /// keeps the rest.
  static const _doesShare = 0.32;
  static const _offerShare = 0.3;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final primary = theme.colorScheme.primary;
    final quiet = offline ? colors.textMuted : colors.textSecondary;
    // Set large, as in a wide window's player, its icon is in a round mark
    // of its own, as tall as its two lines.
    final large = SetLarge.of(context);
    final leading = large > 1 ? _mark * large : _icon;
    // How far in what is under a row starts: under its name.
    final inset = Space.sm + leading + Space.md;
    final Widget? trailing;
    if (waiting) {
      trailing = WaitingMark(
        color: primary,
        label: waitingFor,
        waitsFor: WaitsFor.move,
        toHere: toHere,
      );
    } else if (chosen) {
      trailing = Icon(
        Icons.check,
        size: 20,
        color: primary,
        semanticLabel: 'Controlled',
      );
    } else if (does case final does?) {
      // Shaped as something to press, as the whole row is.
      trailing = DecoratedBox(
        decoration: ShapeDecoration(
          shape: const StadiumBorder(),
          color: primary.withValues(alpha: 0.16),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: Text(
            does,
            maxLines: 1,
            style: theme.textTheme.labelMedium?.copyWith(color: primary),
          ),
        ),
      );
    } else {
      trailing = null;
    }
    final what = this.what;
    final mark = this.mark;
    final offer = this.offer;
    final onRemove = this.onRemove;
    final controls = this.controls;
    final beside = offer != null || onRemove != null;

    /// No wider than [share] of a row [width] wide: smaller, if need be.
    Widget fitted(Widget child, double width, double share) => ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width * share),
      child: FittedBox(fit: BoxFit.scaleDown, child: child),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // The device is said as one thing, apart from what else it offers.
        final device = Semantics(
          container: true,
          child: MergeSemantics(
            child: Semantics(
              selected: chosen,
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(Radii.card),
                child: ConstrainedBox(
                  // As high as a thumb needs.
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    // The other thing it offers, if any, is right beside.
                    padding: EdgeInsets.fromLTRB(
                      Space.sm,
                      6 * large,
                      beside ? 6 : Space.sm,
                      6 * large,
                    ),
                    child: Row(
                      children: [
                        if (large > 1)
                          Container(
                            width: leading,
                            height: leading,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: chosen
                                  ? primary.withValues(alpha: 0.22)
                                  : const Color(0x14FFFFFF),
                            ),
                            child: Icon(
                              icon,
                              size: leading * 0.5,
                              color: chosen
                                  ? primary
                                  : offline
                                  ? colors.textMuted
                                  : theme.colorScheme.onSurface,
                            ),
                          )
                        else
                          Icon(icon, color: chosen ? primary : quiet),
                        const SizedBox(width: Space.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                name,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: chosen ? primary : null,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (what != null)
                                Row(
                                  children: [
                                    if (mark != null) ...[
                                      PlayingMark(
                                        playing: mark == _Mark.playing,
                                        size: 16 * large,
                                        color: chosen ? primary : quiet,
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    Expanded(
                                      child: Text(
                                        what,
                                        semanticsLabel: said,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(color: quiet),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                        if (trailing != null) ...[
                          const SizedBox(width: 6),
                          fitted(trailing, width, _doesShare),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!beside)
              device
            else
              Row(
                children: [
                  Expanded(child: device),
                  if (offer != null)
                    fitted(
                      Tooltip(
                        message: offer.says,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 28),
                            padding: const EdgeInsets.symmetric(horizontal: 9),
                            // Still as high as a thumb needs to press.
                            tapTargetSize: MaterialTapTargetSize.padded,
                            visualDensity: VisualDensity.standard,
                            textStyle: theme.textTheme.labelMedium,
                          ),
                          onPressed: offer.run,
                          child: Text(offer.label, maxLines: 1),
                        ),
                      ),
                      width,
                      _offerShare,
                    ),
                  if (onRemove != null)
                    IconButton(
                      tooltip: "Remove until it's back",
                      icon: const Icon(Icons.close),
                      iconSize: 18,
                      color: colors.textMuted,
                      // As large as a thumb needs to press.
                      style: IconButton.styleFrom(
                        tapTargetSize: MaterialTapTargetSize.padded,
                      ),
                      visualDensity: VisualDensity.standard,
                      onPressed: onRemove,
                    )
                  else
                    const SizedBox(width: Space.xs),
                ],
              ),
            if (controls != null)
              Padding(
                padding: EdgeInsets.only(left: inset, right: Space.sm),
                child: controls,
              ),
          ],
        );
      },
    );
  }
}
