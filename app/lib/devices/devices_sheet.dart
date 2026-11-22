import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/device_choice.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/device_parts.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// Shows the account's devices: as a sheet from the foot of a phone, in a
/// dialog in a wide window.
///
/// What is chosen there is done once it has closed: the player changing
/// behind a closing sheet would change the accessibility tree in a way the
/// desktop engines refuse.
Future<void> showDevices(BuildContext context) async {
  final chosen = await _showDevices(context);
  if (chosen == null) return;
  await WidgetsBinding.instance.endOfFrame;
  chosen();
}

Future<VoidCallback?> _showDevices(BuildContext context) {
  if (MediaQuery.sizeOf(context).width >= desktopBreakpoint) {
    return showDialog<VoidCallback>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460, maxHeight: 640),
          child: const DevicesSheet(),
        ),
      ),
    );
  }
  return showModalBottomSheet<VoidCallback>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: const SafeArea(child: DevicesSheet()),
    ),
  );
}

/// Where the music is while the app controls [remote], in a few words.
String whereItPlays(RemoteDevice remote) => switch (remote) {
  _ when !remote.online => 'Reconnecting to ${remote.name}',
  _ when !remote.hasQueue => 'Controlling ${remote.name}',
  _ when remote.playing => 'Playing on ${remote.name}',
  _ => 'Paused on ${remote.name}',
};

/// Opens the devices: highlighted while the app controls another device.
class DevicesButton extends ConsumerWidget {
  const DevicesButton({super.key, this.size = 20, this.forThumb = false});

  final double size;

  /// On a phone: as large as a thumb needs.
  final bool forThumb;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remote = ref.watch(playbackProvider.select((state) => state.remote));
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: remote == null ? 'Devices' : whereItPlays(remote),
      iconSize: size,
      visualDensity: forThumb ? VisualDensity.standard : VisualDensity.compact,
      constraints: forThumb
          ? const BoxConstraints(minWidth: 48, minHeight: 48)
          : null,
      color: remote != null
          ? scheme.primary
          : forThumb
          ? scheme.onSurface
          : ModuloColors.of(context).textSecondary,
      icon: Icon(remote == null ? Icons.devices_other : Icons.devices),
      onPressed: () => showDevices(context),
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

/// What a device plays, in a line.
String _playingLine(QueueItem? current, {required bool playing}) {
  if (current == null) return 'Nothing playing';
  final what = current.track.artist.isEmpty
      ? current.track.title
      : '${current.track.title} · ${current.track.artist}';
  return '${playing ? 'Playing' : 'Paused'}: $what';
}

/// This device and the account's others: what each plays, and, by each,
/// what tapping it does (see [tapDoes]): the music goes to it, or it is
/// controlled. Anything else a row offers is named for what it does.
class DevicesSheet extends ConsumerWidget {
  const DevicesSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final devices = ref.watch(devicesProvider);
    final online = ref.watch(onlineProvider);
    final playback = ref.watch(playbackProvider);
    final sync = ref.read(playbackSyncProvider);
    final now = ref.watch(clockProvider)();
    final thisName = devices.self?.name ?? ref.watch(deviceNameProvider);
    // Closes the list, then does [then].
    void done(VoidCallback then) => Navigator.of(context).pop(then);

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
          tap = () => done(() => sync.moveHere(remote));
          offer = _Offer(
            Icons.link_off,
            'Stop controlling',
            () => done(sync.controlThisDevice),
          );
        } else {
          does = 'Switch back';
          tap = () => done(sync.controlThisDevice);
          if (remote.state?.current case final theirs?) {
            offer = _Offer(
              Icons.swap_horiz,
              'Replace with "${theirs.track.title}"',
              () => done(() => sync.moveHere(remote)),
            );
          }
        }
      }
      thisRow = _DeviceTile(
        icon: platformIcon(thisPlatform),
        name: 'This device',
        detail: [
          thisName,
          _playingLine(local.current, playing: local.playing),
        ].join('\n'),
        chosen: remote == null,
        does: does,
        waiting: waiting,
        onTap: tap,
        offer: offer,
        controls: remote == null
            ? const DeviceVolume(
                padding: EdgeInsets.only(left: 56, right: Space.md),
              )
            : null,
      );
    }

    Widget otherRow(RemoteDevice listed) {
      final chosen = remote?.id == listed.id;
      // The one controlled, as the player shows it.
      final device = chosen ? remote! : listed;
      final waiting = moving != null && moving.to == device.id;
      final theirs = device.state?.current;
      _Offer playItHere(QueueItem item) => _Offer(
        Icons.play_circle_outline,
        'Play "${item.track.title}" here',
        () => done(() => sync.moveHere(device, play: true)),
      );
      String? does;
      VoidCallback? tap;
      _Offer? offer;
      if (waiting) {
        offer = _Offer(
          Icons.close,
          'Cancel moving',
          () => done(sync.cancelMove),
        );
      } else if (chosen) {
        // It has nothing, and what waits here can go to it.
        final mine = local.current;
        if (device.online && !device.hasQueue && mine != null) {
          offer = _Offer(
            Icons.cast,
            'Move "${mine.track.title}" to it',
            () => done(() => sync.moveTo(device)),
          );
        }
      } else if (!device.online) {
        if (theirs != null) offer = playItHere(theirs);
      } else {
        final target = holdingOf(device);
        if (tapDoes(source: source, target: target) == TapDoes.move) {
          does = 'Move to it';
          tap = () => done(() => sync.moveTo(device));
        } else {
          does = 'Control';
          tap = () => done(() => sync.control(device));
        }
        offer = switch (rowOffers(source: source, target: target)) {
          RowOffers.nothing => null,
          RowOffers.controlOnly => _Offer(
            Icons.settings_remote,
            'Control without moving',
            () => done(() => sync.control(device)),
          ),
          RowOffers.playHere => playItHere(theirs!),
          RowOffers.replace => _Offer(
            Icons.swap_horiz,
            'Replace with "${music!.track.title}"',
            () => done(() => sync.moveTo(device)),
          ),
        };
      }
      final detail = switch (device) {
        _ when device.online => _playingLine(theirs, playing: device.playing),
        _ when chosen =>
          devices.cantReach ? "Can't be reached" : 'Reconnecting',
        _ => [
          'Last played ${agoInWords(now.difference(device.seenAt))}',
          if (theirs != null) theirs.track.title,
        ].join(': '),
      };
      return _DeviceTile(
        key: ValueKey(device.id),
        icon: platformIcon(device.platform),
        name: device.name,
        detail: detail,
        offline: !device.online,
        chosen: chosen,
        does: does,
        waiting: waiting,
        onTap: tap,
        offer: offer,
        controls: chosen ? const _RemoteControls() : null,
      );
    }

    final others = devices.listed(remote);
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(0, Space.sm, 0, Space.lg),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.sm),
          child: Semantics(
            header: true,
            child: Text('Devices', style: theme.textTheme.titleLarge),
          ),
        ),
        thisRow,
        for (final device in others) otherRow(device),
        if (!online)
          _Note(
            'Your other devices show up here when the server can be '
            'reached.',
            color: colors.textSecondary,
          )
        else if (!devices.connected)
          _Note('Looking for your other devices.', color: colors.textSecondary)
        else if (others.isEmpty)
          _Note(
            'Open Modulo on another device signed in as you, and it shows '
            'up here.',
            color: colors.textSecondary,
          ),
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, 0),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: color),
    ),
  );
}

/// Something a row offers besides being tapped.
class _Offer {
  const _Offer(this.icon, this.label, this.run);

  final IconData icon;
  final String label;
  final VoidCallback run;
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    super.key,
    required this.icon,
    required this.name,
    required this.detail,
    required this.chosen,
    this.offline = false,
    this.does,
    this.waiting = false,
    this.onTap,
    this.offer,
    this.controls,
  });

  final IconData icon;
  final String name;
  final String detail;

  /// The device the app controls.
  final bool chosen;
  final bool offline;

  /// What tapping it does, in a word or two.
  final String? does;

  /// Whether music is on its way to it.
  final bool waiting;

  /// `null` where tapping makes no sense.
  final VoidCallback? onTap;
  final _Offer? offer;

  /// The device's own controls, for the one the app controls.
  final Widget? controls;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final primary = theme.colorScheme.primary;
    final Widget? trailing;
    if (waiting) {
      trailing = WaitingMark(color: primary, label: 'Moving music to it');
    } else if (chosen) {
      trailing = Icon(Icons.check, color: primary, semanticLabel: 'Controlled');
    } else if (does case final does?) {
      trailing = Text(
        does,
        style: theme.textTheme.labelLarge?.copyWith(color: primary),
      );
    } else {
      trailing = null;
    }
    final offer = this.offer;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The row is said as one thing, apart from what is under it.
        Semantics(
          container: true,
          child: MergeSemantics(
            child: ListTile(
              leading: Icon(
                icon,
                color: chosen
                    ? primary
                    : offline
                    ? colors.textSecondary
                    : null,
              ),
              title: Text(
                name,
                style: TextStyle(color: chosen ? primary : null),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                detail,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              isThreeLine: detail.contains('\n'),
              trailing: trailing,
              selected: chosen,
              onTap: onTap,
            ),
          ),
        ),
        ?controls,
        if (offer != null)
          Padding(
            padding: const EdgeInsets.only(left: 56, right: Space.md),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                icon: Icon(offer.icon),
                label: Text(
                  offer.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onPressed: offer.run,
              ),
            ),
          ),
      ],
    );
  }
}

/// Playing, pausing, skipping and the volume of the device the app
/// controls, right in the list: a phone's own volume buttons are for the
/// phone.
class _RemoteControls extends ConsumerWidget {
  const _RemoteControls();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playback = ref.watch(playbackProvider);
    final controller = ref.read(playbackProvider.notifier);
    return Padding(
      padding: const EdgeInsets.only(left: 56, right: Space.md),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Previous',
            icon: const Icon(Icons.skip_previous),
            onPressed: playback.current == null ? null : controller.previous,
          ),
          IconButton(
            tooltip: playback.playing ? 'Pause' : 'Play',
            icon: Icon(playback.playing ? Icons.pause : Icons.play_arrow),
            onPressed: playback.current == null
                ? null
                : controller.togglePlaying,
          ),
          IconButton(
            tooltip: 'Next',
            icon: const Icon(Icons.skip_next),
            onPressed: playback.hasNext ? controller.next : null,
          ),
          const SizedBox(width: Space.sm),
          const Expanded(child: DeviceVolume()),
        ],
      ),
    );
  }
}
