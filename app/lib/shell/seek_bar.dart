import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/lyrics_timing.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/format.dart';

/// Where a finger, or a pen, dragging a seek bar holds it, while one does:
/// the phone's player shows the lyrics there in the cover's place.
final seekingProvider = NotifierProvider<Seeking, Duration?>(Seeking.new);

class Seeking extends Notifier<Duration?> {
  @override
  Duration? build() => null;

  void at(Duration? position) => state = position;
}

/// Whether, on a phone, the lyrics come into the cover's place while a
/// finger drags the seek bar, following it. On unless turned off,
/// remembered between runs.
class SeekLyricsSetting extends Notifier<bool> {
  static const _key = 'seek_lyrics';

  @override
  bool build() => ref.watch(sharedPreferencesProvider).getBool(_key) ?? true;

  Future<void> set(bool on) async {
    state = on;
    await ref.read(sharedPreferencesProvider).setBool(_key, on);
  }
}

final seekLyricsProvider = NotifierProvider<SeekLyricsSetting, bool>(
  SeekLyricsSetting.new,
);

/// A slider over the current track with the elapsed and total time.
///
/// While it is being dragged it shows the dragged position, and only seeks
/// when released, so the audio does not stutter through every step.
/// Listening to a party whose host holds the music, it looks it and stays
/// where the music is, and letting go says so.
///
/// A mouse resting on it shows, over the pointer, the time there and the
/// line of lyrics being sung then, and goes on showing them as it moves
/// until it leaves; while a mouse drags it, the same for where it is
/// dragged. A finger dragging it says where in [seekingProvider] instead,
/// for the phone's player to show the lyrics there.
class SeekBar extends ConsumerStatefulWidget {
  const SeekBar({super.key, this.forThumb = false, this.large = false});

  /// On a phone: as high as a thumb needs to take hold of, rather than as
  /// high as it looks.
  final bool forThumb;

  /// Set large, as in the theater: what it shows over the pointer too.
  final bool large;

  @override
  ConsumerState<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends ConsumerState<SeekBar> {
  double? _dragged;

  final _slider = GlobalKey();

  /// What is shown over the pointer, in the window's own overlay, while it
  /// is shown.
  OverlayEntry? _preview;

  /// Where a mouse over the bar is, in the window, while it is.
  Offset? _pointer;

  /// Whether the mouse has rested on the bar since it came onto it: the
  /// preview shows only once it has, for as long as it waits to show a
  /// tooltip, so that it does not flash up as the pointer passes over.
  /// After that it follows the pointer until it leaves.
  bool _settled = false;
  Timer? _settling;

  /// As long as a tooltip waits, where the theme does not say.
  static const _settle = Duration(milliseconds: 400);
  Duration _settleFor = _settle;

  /// Whether a finger or a pen, rather than a mouse, last pressed the bar.
  bool _byTouch = false;

  /// As the bar was last built: what the preview is drawn from.
  Duration _duration = Duration.zero;
  bool _enabled = false;
  List<LyricLine>? _lines;
  SliderThemeData _sliderTheme = const SliderThemeData();

  late final Seeking _seeking = ref.read(seekingProvider.notifier);

  @override
  void dispose() {
    _settling?.cancel();
    _preview
      ?..remove()
      ..dispose();
    // Put away mid-drag: the title comes back.
    if (_dragged != null && _byTouch) {
      final seeking = _seeking;
      scheduleMicrotask(() => seeking.at(null));
    }
    super.dispose();
  }

  /// Whether a mouse over the bar, or dragging it, has a moment to show.
  bool get _previewing =>
      _enabled &&
      ((_pointer != null && _settled) || (_dragged != null && !_byTouch));

  /// Where the slider's track runs in the window: its left end and width.
  ({double left, double width})? _track() {
    final box = _slider.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final rect =
        (_sliderTheme.trackShape ?? const RoundedRectSliderTrackShape())
            .getPreferredRect(parentBox: box, sliderTheme: _sliderTheme);
    return (left: box.localToGlobal(rect.centerLeft).dx, width: rect.width);
  }

  void _point(PointerEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    setState(() => _pointer = event.position);
    if (!_settled) {
      _settling?.cancel();
      _settling = Timer(_settleFor, () {
        if (!mounted || _pointer == null) return;
        setState(() => _settled = true);
        _showPreview();
      });
    }
    _showPreview();
  }

  void _leave() {
    _settling?.cancel();
    setState(() {
      _pointer = null;
      _settled = false;
    });
    _showPreview();
  }

  /// Puts the preview in the window's overlay, redraws it or takes it away,
  /// as things are now: at once when the pointer moves, and after the bar
  /// is built when what it is drawn from has changed.
  ///
  /// It is an entry of the window's own overlay, with nothing in it for
  /// assistive technology, rather than an [OverlayPortal], whose child a
  /// desktop engine refuses to have ordered under the slider (see
  /// test/semantics_updates_test.dart). Being higher in the tree than the
  /// bar, it is built before the bar is, so it reads the bar's state as it
  /// is when drawn.
  void _showPreview() {
    if (!mounted) return;
    final entry = _preview;
    if (!_previewing) {
      if (entry == null) return;
      _preview = null;
      entry
        ..remove()
        ..dispose();
    } else if (entry == null) {
      Overlay.of(
        context,
        rootOverlay: true,
      ).insert(_preview = OverlayEntry(builder: _drawPreview));
    } else {
      entry.markNeedsBuild();
    }
  }

  Widget _drawPreview(BuildContext overlay) {
    final track = _track();
    final box = _slider.currentContext?.findRenderObject();
    final room = overlay.findAncestorRenderObjectOfType<RenderBox>();
    final max = _duration.inMilliseconds;
    final pointer = _pointer;
    final dragged = _byTouch ? null : _dragged;
    if (!_previewing ||
        track == null ||
        box is! RenderBox ||
        room == null ||
        max <= 0 ||
        (dragged == null && pointer == null)) {
      return const SizedBox();
    }
    final fraction = dragged != null
        ? dragged / max
        : ((pointer!.dx - track.left) / track.width).clamp(0.0, 1.0);
    final x = dragged != null
        ? track.left + fraction * track.width
        : pointer!.dx;
    final anchor = room.globalToLocal(
      Offset(x, box.localToGlobal(Offset.zero).dy),
    );
    return Positioned.fill(
      child: IgnorePointer(
        // The slider already says the time; this is only to look at.
        child: ExcludeSemantics(
          child: CustomSingleChildLayout(
            delegate: _Over(anchor),
            child: _Preview(
              at: _duration * fraction,
              lines: _lines,
              large: widget.large,
            ),
          ),
        ),
      ),
    );
  }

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

    // What the preview is drawn from. The lyrics are looked up only once
    // something is pointed at, and kept after.
    _duration = duration;
    _enabled = enabled;
    _sliderTheme = SliderTheme.of(context);
    _settleFor = TooltipTheme.of(context).waitDuration ?? _settle;
    final current = playback.current;
    _lines = _previewing && current != null && !current.isUpcoming
        ? ref.watch(lyricsProvider(current.track.id)).value?.lines
        : null;
    if (_previewing || _preview != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showPreview());
    }

    final slider = Slider(
      value: value,
      max: max > 0 ? max : 1,
      activeColor: muted,
      thumbColor: muted,
      semanticFormatterCallback: (value) =>
          formatDuration(Duration(milliseconds: value.round())),
      onChanged: enabled
          ? (value) {
              if (held) return;
              setState(() => _dragged = value);
              if (_byTouch) {
                _seeking.at(Duration(milliseconds: value.round()));
              } else {
                _showPreview();
              }
            }
          : null,
      onChangeEnd: (value) {
        setState(() => _dragged = null);
        if (_byTouch) _seeking.at(null);
        _showPreview();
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

    return Row(
      children: [
        elapsed,
        Expanded(
          child: Listener(
            onPointerDown: (event) =>
                _byTouch = event.kind != PointerDeviceKind.mouse,
            onPointerHover: _point,
            onPointerMove: _point,
            child: MouseRegion(
              onExit: (_) => _leave(),
              child: SliderOverlay(
                // A slider is as high as what it is given, and otherwise as
                // high as it looks.
                child: SizedBox(
                  key: _slider,
                  height: widget.forThumb ? kMinInteractiveDimension : null,
                  child: slider,
                ),
              ),
            ),
          ),
        ),
        total,
      ],
    );
  }
}

/// Puts what it holds over [anchor], a little above it, inside the window.
class _Over extends SingleChildLayoutDelegate {
  _Over(this.anchor);

  final Offset anchor;

  static const gap = Space.xs;
  static const margin = Space.sm;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(const EdgeInsets.all(margin));

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (anchor.dx - childSize.width / 2).clamp(
      margin,
      math.max(margin, size.width - childSize.width - margin),
    ),
    math.max(margin, anchor.dy - gap - childSize.height),
  );

  @override
  bool shouldRelayout(_Over old) => old.anchor != anchor;
}

/// The time at a moment of the song, and the line being sung then; where
/// no line is being sung, or without timed lyrics, the time alone.
class _Preview extends StatelessWidget {
  const _Preview({required this.at, required this.lines, required this.large});

  final Duration at;
  final List<LyricLine>? lines;
  final bool large;

  /// How much larger it is in the theater.
  static const largeBy = 1.3;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final sung = LyricsTiming.previewAt(lines, at);
    final media = MediaQuery.of(context);
    final by = large ? largeBy : 1.0;
    final pill = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.canvas.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(Radii.card),
        border: Border.all(color: const Color(0x1AFFFFFF)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 7, 14, 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              formatDuration(at),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.textSecondary,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (sung != null) ...[
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  sung.text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    return MediaQuery(
      data: media.copyWith(
        textScaler: TextScaler.linear(media.textScaler.scale(by)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 380 * by),
          child: pill,
        ),
      ),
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
