import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/devices_sheet.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/theme/tokens.dart';

/// "Playing on studio-pc": a line saying which device the app controls,
/// while it is not this one. With nothing playing here, it says what
/// another device plays instead, to carry on with it here or control it:
/// "Galaxy S24 is playing Lucky". Tapping it opens the devices. Takes no
/// room otherwise.
class PlayingElsewhere extends ConsumerWidget {
  const PlayingElsewhere({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remote = ref.watch(playbackProvider.select((state) => state.remote));
    final idleHere = ref.watch(
      playbackProvider.select((state) => state.current == null),
    );
    final elsewhere = remote != null || !idleHere
        ? null
        : ref
              .watch(devicesProvider)
              .online
              .where((device) => device.playing)
              .firstOrNull;
    final String text;
    if (remote != null) {
      text = 'Playing on ${remote.name}';
    } else if (elsewhere?.state?.current case final current?) {
      text = '${elsewhere!.name} is playing ${current.track.title}';
    } else {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.xs),
      child: Material(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          button: true,
          label: '$text. Choose a device',
          excludeSemantics: true,
          child: InkWell(
            onTap: () => showDevices(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: Space.md,
                vertical: Space.xs,
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.devices,
                    size: 16,
                    color: scheme.onPrimaryContainer,
                  ),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge
                          ?.copyWith(color: scheme.onPrimaryContainer),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
