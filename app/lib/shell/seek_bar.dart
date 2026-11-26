import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/widgets/format.dart';

/// A slider over the current track with the elapsed and total time.
///
/// While it is being dragged it shows the dragged position, and only seeks
/// when released, so the audio does not stutter through every step.
/// Listening to a party whose host holds the music, it looks it and stays
/// where the music is, and letting go says so.
class SeekBar extends ConsumerStatefulWidget {
  const SeekBar({super.key, this.forThumb = false});

  /// On a phone: as high as a thumb needs to take hold of, rather than as
  /// high as it looks.
  final bool forThumb;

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
    final held = ref.watch(heldByHostProvider);
    final muted = held ? ModuloColors.of(context).textMuted : null;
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
          child: SliderOverlay(
            // A slider is as high as what it is given, and otherwise as
            // high as it looks.
            child: SizedBox(
              height: widget.forThumb ? kMinInteractiveDimension : null,
              child: Slider(
                value: value,
                max: max > 0 ? max : 1,
                activeColor: muted,
                thumbColor: muted,
                semanticFormatterCallback: (value) =>
                    formatDuration(Duration(milliseconds: value.round())),
                onChanged: enabled
                    ? (value) {
                        if (!held) setState(() => _dragged = value);
                      }
                    : null,
                onChangeEnd: (value) {
                  setState(() => _dragged = null);
                  ref
                      .read(playbackProvider.notifier)
                      .seek(Duration(milliseconds: value.round()));
                },
              ),
            ),
          ),
        ),
        Text(formatDuration(duration), style: timeStyle),
      ],
    );
  }
}

/// Keeps a slider's value bubble, and what assistive technology is told
/// about it, next to the slider.
///
/// A [Slider] always has an overlay for its value bubble, shown or not.
/// Normally that goes in the app's overlay, as a full-screen semantics node
/// which the framework then attaches to whichever node the slider is part
/// of. The two can get out of step: when that node is replaced as the first
/// track starts, or when a sheet holding the slider is still sliding in. The
/// framework then sends a semantics update that the Windows, macOS and Linux
/// engines refuse, and they refuse every update after it too, with a line in
/// the terminal each time ("Failed to update ui::AXTree"). See
/// flutter/flutter#182444 and #193588.
///
/// Here the slider gets an overlay of its own, exactly its size, and a
/// semantics node of its own. Both come and go together, so there is nothing
/// to get out of step. This can go once Flutter fixes the above; the tests
/// in test/semantics_updates_test.dart say when.
class SliderOverlay extends StatelessWidget {
  const SliderOverlay({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Overlay.wrap(
    // The slider's hover and focus rings reach its edges.
    clipBehavior: Clip.none,
    alwaysSizeToContent: true,
    child: Semantics(container: true, child: child),
  );
}
