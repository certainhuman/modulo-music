import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/widgets/format.dart';

/// A slider over the current track with the elapsed and total time.
///
/// While it is being dragged it shows the dragged position, and only seeks
/// when released, so the audio does not stutter through every step.
class SeekBar extends ConsumerStatefulWidget {
  const SeekBar({super.key});

  @override
  ConsumerState<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends ConsumerState<SeekBar> {
  double? _dragged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final playback = ref.watch(playbackProvider);
    final position = ref.watch(playbackPositionProvider).value ?? Duration.zero;
    // The engine learns the length a moment after a track starts; until
    // then, fall back to what the catalog says.
    final duration = playback.duration > Duration.zero
        ? playback.duration
        : playback.current?.track.duration ?? Duration.zero;

    final max = duration.inMilliseconds.toDouble();
    final value = (_dragged ?? position.inMilliseconds.toDouble()).clamp(
      0.0,
      max,
    );
    final enabled = playback.current != null && max > 0;
    final timeStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return Row(
      children: [
        Text(
          formatDuration(Duration(milliseconds: value.round())),
          style: timeStyle,
        ),
        Expanded(
          child: Slider(
            value: value,
            max: max > 0 ? max : 1,
            semanticFormatterCallback: (value) =>
                formatDuration(Duration(milliseconds: value.round())),
            onChanged: enabled
                ? (value) => setState(() => _dragged = value)
                : null,
            onChangeEnd: (value) {
              setState(() => _dragged = null);
              ref
                  .read(playbackProvider.notifier)
                  .seek(Duration(milliseconds: value.round()));
            },
          ),
        ),
        Text(formatDuration(duration), style: timeStyle),
      ],
    );
  }
}
