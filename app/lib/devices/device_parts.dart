import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/theme/modulo_theme.dart';

/// The volume of the device the app controls, or of this one while it is
/// not full: a phone's own buttons are for the phone, and cannot undo
/// Modulo having been turned down from another device.
class DeviceVolume extends ConsumerStatefulWidget {
  const DeviceVolume({super.key, this.padding = EdgeInsets.zero});

  final EdgeInsetsGeometry padding;

  @override
  ConsumerState<DeviceVolume> createState() => _DeviceVolumeState();
}

class _DeviceVolumeState extends ConsumerState<DeviceVolume> {
  /// Once this device's own is shown it stays, rather than going from
  /// under the finger at full.
  bool _shown = false;

  @override
  Widget build(BuildContext context) {
    final volume = ref.watch(volumeProvider);
    final controlling = ref.watch(
      playbackProvider.select((state) => state.remote != null),
    );
    if (controlling) {
      // Another's, which says nothing of this one's.
      _shown = false;
    } else if (volume < 1) {
      _shown = true;
    }
    if (!controlling && !_shown) return const SizedBox.shrink();
    return Padding(
      padding: widget.padding,
      child: Row(
        children: [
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
              // In something that moves into place, as the seek bar can
              // be: the player coming up, or the devices fading in.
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
