import 'dart:ui' show lerpDouble;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/format.dart';

/// A slider over the current track with the elapsed and total time.
///
/// While it is being dragged it shows the dragged position, and only seeks
/// when released, so the audio does not stutter through every step.
/// Listening to a party whose host holds the music, it looks it and stays
/// where the music is, and letting go says so.
class SeekBar extends ConsumerStatefulWidget {
  const SeekBar({super.key, this.forThumb = false, this.wide = false});

  /// On a phone: as high as a thumb needs to take hold of, rather than as
  /// high as it looks.
  final bool forThumb;

  /// In a wide window's full player: a thin line from end to end of the
  /// room it has, as wide as the cover over it, with the times under its
  /// ends; its knob comes out where a pointer is on it (see [SlimSlider]).
  final bool wide;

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

    Widget slider({EdgeInsets? padding}) => Slider(
      value: value,
      max: max > 0 ? max : 1,
      activeColor: muted,
      thumbColor: muted,
      padding: padding,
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
    );
    final elapsed = Text(
      formatDuration(Duration(milliseconds: value.round())),
      style: timeStyle,
    );
    final total = Text(formatDuration(duration), style: timeStyle);

    if (widget.wide) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SliderOverlay(
            child: SizedBox(
              height: SlimSlider.height,
              child: SlimSlider(
                held: _dragged != null,
                child: slider(padding: EdgeInsets.zero),
              ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [elapsed, total],
          ),
        ],
      );
    }
    return Row(
      children: [
        elapsed,
        Expanded(
          child: SliderOverlay(
            // A slider is as high as what it is given, and otherwise as
            // high as it looks.
            child: SizedBox(
              height: widget.forThumb ? kMinInteractiveDimension : null,
              child: slider(),
            ),
          ),
        ),
        total,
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

/// The look of a slider in the wide full player: a thin line, whose knob
/// comes out and which thickens a little while a pointer is over it, it is
/// [held], or it has the keyboard's focus, and goes again after. [quiet]
/// for one that matters less than the seek bar, as the volume: its line
/// is grey rather than white.
///
/// Give it [height] of room: its knob coming out does not make it higher.
class SlimSlider extends StatefulWidget {
  const SlimSlider({
    super.key,
    required this.child,
    this.held = false,
    this.quiet = false,
  });

  /// How high a slider of this look is given room for: as much as a
  /// pointer can easily take hold of.
  static const height = 24.0;

  final Widget child;
  final bool held;
  final bool quiet;

  @override
  State<SlimSlider> createState() => _SlimSliderState();
}

class _SlimSliderState extends State<SlimSlider> {
  bool _over = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final out = _over || _focused || widget.held;
    final colors = ModuloColors.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _over = true),
      onExit: (_) => setState(() => _over = false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (focused) => setState(() => _focused = focused),
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: out ? 1 : 0),
          duration: Motion.reduced(context) ? Duration.zero : Motion.hover,
          curve: Curves.easeOut,
          builder: (context, t, child) => SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: lerpDouble(3, 5, t),
              // Over a cover's colors rather than a grey of their own.
              inactiveTrackColor: const Color(0x38FFFFFF),
              activeTrackColor: widget.quiet
                  ? Color.lerp(colors.textMuted, colors.textSecondary, t)
                  : Theme.of(context).colorScheme.onSurface,
              thumbShape: RoundSliderThumbShape(
                enabledThumbRadius: 6 * t,
                disabledThumbRadius: 0,
                elevation: 0,
                pressedElevation: 0,
              ),
              overlayShape: RoundSliderOverlayShape(overlayRadius: 14 * t),
            ),
            child: child!,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
