import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/device_parts.dart';
import 'package:modulo/devices/devices_sheet.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/theme/tokens.dart';

/// A line by the player saying where the music is, when that is not simply
/// here, and a way to the devices: music on its way to another, the device
/// the app controls, and whether it is out of touch or slow to answer. With
/// nothing playing here, it says what plays on another, to carry on with or
/// control: "Galaxy S24 is playing Lucky". And that another device started
/// what plays here. Takes no room otherwise.
class PlayingElsewhere extends ConsumerWidget {
  const PlayingElsewhere({super.key, this.inPlayer = false});

  /// In the full player, which is about what is in it: what other devices
  /// happen to play is left to the line outside.
  final bool inPlayer;

  /// High enough for a thumb.
  static const height = 48.0;

  /// Whether there is anything to say, outside the full player.
  static bool shown(WidgetRef ref) =>
      _line(
        ref.watch(playbackProvider),
        ref.watch(devicesProvider),
        inPlayer: false,
        onPhone: true,
      ) !=
      null;

  static ({String text, bool waits, bool outOfTouch})? _line(
    PlaybackState playback,
    DevicesState devices, {
    required bool inPlayer,
    required bool onPhone,
  }) {
    final remote = playback.remote;
    final moving = devices.moving;

    String? text;
    var waits = false;
    var outOfTouch = false;
    if (moving != null) {
      text = moving.to == null
          ? 'Moving to this device…'
          : 'Moving to ${moving.name}…';
      waits = true;
    } else if (remote != null) {
      if (!remote.online) {
        outOfTouch = true;
        waits = !devices.cantReach;
        text = devices.cantReach
            ? "Can't reach ${remote.name}"
            : '${whereItPlays(remote)}…';
      } else if (devices.waitingFor case final name?) {
        text = 'Waiting for $name…';
        waits = true;
      } else {
        text = whereItPlays(remote);
      }
    } else if (playback.playing && playback.current != null) {
      if (playback.startedBy case final name?) text = 'Started from $name';
    } else if (!inPlayer) {
      final online = devices.online;
      final plays = online
          .where((device) => device.playing && device.hasQueue)
          .firstOrNull;
      if (plays != null) {
        text = '${plays.name} is playing ${plays.state!.current!.track.title}';
      } else if (onPhone && playback.current == null) {
        // Only on a phone with nothing here, which then has no mini player
        // to find the devices by; a window's player bar is always there.
        final waiting = online.where((device) => device.hasQueue).firstOrNull;
        if (waiting != null) {
          text =
              'Paused on ${waiting.name}: '
              '${waiting.state!.current!.track.title}';
        }
      }
    }
    if (text == null) return null;
    return (text: text, waits: waits, outOfTouch: outOfTouch);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playback = ref.watch(playbackProvider);
    final line = _line(
      playback,
      ref.watch(devicesProvider),
      inPlayer: inPlayer,
      onPhone: MediaQuery.sizeOf(context).width < desktopBreakpoint,
    );
    if (line == null) return const SizedBox.shrink();
    final (:text, :waits, :outOfTouch) = line;

    final theme = Theme.of(context);
    final color = theme.colorScheme.onPrimaryContainer;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.xs),
      child: Material(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              Expanded(
                child: Semantics(
                  container: true,
                  button: true,
                  // Where the platform does not speak announcements, a change
                  // here is spoken as it happens.
                  liveRegion: !MediaQuery.supportsAnnounceOf(context),
                  label: '$text. Choose a device',
                  // What it says is said once, so what it does is given again.
                  onTap: () => showDevices(context),
                  excludeSemantics: true,
                  child: InkWell(
                    onTap: () => showDevices(context),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: height),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.md,
                          vertical: Space.xs,
                        ),
                        child: Row(
                          children: [
                            if (waits)
                              WaitingMark(color: color)
                            else
                              Icon(
                                outOfTouch ? Icons.link_off : Icons.devices,
                                size: 16,
                                color: color,
                              ),
                            const SizedBox(width: Space.sm),
                            Expanded(
                              child: Text(
                                text,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: color,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (outOfTouch)
                // With large text it wraps, leaving half for what is said.
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth / 2,
                  ),
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: color,
                      minimumSize: const Size(48, height),
                    ),
                    onPressed: ref.read(playbackSyncProvider).controlThisDevice,
                    child: const Text(
                      'Use this device',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
