import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/seek_bar.dart';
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

/// Opens the devices: highlighted while the app controls another device.
class DevicesButton extends ConsumerWidget {
  const DevicesButton({super.key, this.size = 20});

  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remote = ref.watch(playbackProvider.select((state) => state.remote));
    return IconButton(
      tooltip: remote == null ? 'Devices' : 'Playing on ${remote.name}',
      iconSize: size,
      visualDensity: VisualDensity.compact,
      color: remote == null
          ? ModuloColors.of(context).textSecondary
          : Theme.of(context).colorScheme.primary,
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

/// This device and the account's others: what each plays, which one the
/// app controls, and moving playback between them.
class DevicesSheet extends ConsumerWidget {
  const DevicesSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final devices = ref.watch(devicesProvider);
    final online = ref.watch(onlineProvider);
    final remote = ref.watch(playbackProvider.select((state) => state.remote));
    final sync = ref.read(playbackSyncProvider);
    final controller = ref.read(playbackProvider.notifier);
    // What this device itself plays, whichever device the app controls.
    ref.watch(playbackProvider);
    final local = controller.localState;
    final thisName = devices.self?.name ?? ref.watch(deviceNameProvider);
    // Where playback would move from: the device the app controls.
    final sourceHasQueue = remote?.hasQueue ?? (local.current != null);
    // Closes the list, then does [then].
    void done(VoidCallback then) => Navigator.of(context).pop(then);

    final others = devices.others;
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
        _DeviceTile(
          icon: platformIcon(thisPlatform),
          name: 'This device',
          detail: [
            thisName,
            _playingLine(local.current, playing: local.playing),
          ].join('\n'),
          chosen: remote == null,
          onTap: remote == null
              ? null
              : () {
                  done(sync.controlThisDevice);
                },
        ),
        for (final device in others)
          _DeviceTile(
            icon: platformIcon(device.platform),
            name: device.name,
            detail: device.online
                ? _playingLine(device.state?.current, playing: device.playing)
                : [
                    'Last played ${agoInWords(device.seenAgo)}',
                    if (device.state?.current case final current?)
                      current.track.title,
                  ].join(': '),
            offline: !device.online,
            chosen: remote?.id == device.id,
            onTap: device.online && remote?.id != device.id
                ? () {
                    done(() => sync.control(device));
                  }
                : null,
            actions: [
              if (device.hasQueue)
                TextButton.icon(
                  icon: const Icon(Icons.play_circle_outline),
                  label: const Text('Play on this device'),
                  onPressed: () {
                    done(() => sync.playHere(device));
                  },
                ),
              if (device.online && sourceHasQueue && remote?.id != device.id)
                TextButton.icon(
                  icon: const Icon(Icons.cast),
                  label: Text('Play on ${device.name}'),
                  onPressed: () {
                    done(() => sync.playOn(device));
                  },
                ),
            ],
            remote: remote?.id == device.id ? const _RemoteControls() : null,
          ),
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

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    required this.icon,
    required this.name,
    required this.detail,
    required this.chosen,
    this.offline = false,
    this.onTap,
    this.actions = const [],
    this.remote,
  });

  final IconData icon;
  final String name;
  final String detail;

  /// The device the app controls.
  final bool chosen;
  final bool offline;

  /// Controls the device; `null` where that makes no sense.
  final VoidCallback? onTap;
  final List<Widget> actions;

  /// The device's own controls, for the one the app controls.
  final Widget? remote;

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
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
          subtitle: Text(detail, maxLines: 3, overflow: TextOverflow.ellipsis),
          isThreeLine: detail.contains('\n'),
          trailing: chosen
              ? Icon(Icons.check, color: primary, semanticLabel: 'Controlled')
              : null,
          selected: chosen,
          onTap: onTap,
        ),
        ?remote,
        if (actions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 56, right: Space.md),
            child: Wrap(spacing: Space.xs, children: actions),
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
    final volume = ref.watch(volumeProvider);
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
          Icon(
            volume == 0 ? Icons.volume_off : Icons.volume_up,
            size: 20,
            color: ModuloColors.of(context).textSecondary,
          ),
          // Named the way the player bar's is: a slider's own label shows
          // in an overlay as it is dragged.
          Expanded(
            child: Semantics(
              label: 'Volume',
              // In a sheet that slides in, as the seek bar can be.
              child: SliderOverlay(
                child: Slider(
                  value: volume,
                  semanticFormatterCallback: (value) =>
                      '${(value * 100).round()}%',
                  onChanged: ref.read(volumeProvider.notifier).set,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
