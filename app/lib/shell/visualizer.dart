import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/spectrum.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/visualizer_looks.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/play_button.dart';

/// How the visualizer looks.
enum VisualizerLook {
  /// Each band its own bar, with a marker at its peak.
  bars('Bars'),

  /// The song's next two seconds as ridges coming nearer; the one in front
  /// is what sounds now.
  ridges('Ridges');

  const VisualizerLook(this.label);

  final String label;
}

/// Which look the visualizer has. Bars unless another is chosen, remembered
/// between runs.
class VisualizerLookSetting extends Notifier<VisualizerLook> {
  static const _key = 'visualizer_look';

  @override
  VisualizerLook build() {
    final kept = ref.watch(sharedPreferencesProvider).getString(_key);
    return VisualizerLook.values.asNameMap()[kept] ?? VisualizerLook.bars;
  }

  Future<void> set(VisualizerLook look) async {
    state = look;
    await ref.read(sharedPreferencesProvider).setString(_key, look.name);
  }
}

final visualizerLookProvider =
    NotifierProvider<VisualizerLookSetting, VisualizerLook>(
      VisualizerLookSetting.new,
    );

/// Whether light flashes along the foot on the music's hits, behind the
/// mini player and the bar and along the foot of the full player. On unless
/// turned off, remembered between runs.
class VisualizerFlashSetting extends Notifier<bool> {
  static const _key = 'visualizer_flash';

  @override
  bool build() => ref.watch(sharedPreferencesProvider).getBool(_key) ?? true;

  Future<void> set(bool on) async {
    state = on;
    await ref.read(sharedPreferencesProvider).setBool(_key, on);
  }
}

final visualizerFlashProvider = NotifierProvider<VisualizerFlashSetting, bool>(
  VisualizerFlashSetting.new,
);

/// Where a visualizer is drawn.
enum VisualizerPlace {
  /// Behind the phone's mini player card, whose text is over it.
  card,

  /// Behind the bar along the foot of a wide window, the same.
  bar,

  /// In the phone's full player, under the cover.
  phone,

  /// In the band along the foot of the full player in a wide window, which
  /// the cover, the names, the lyrics and the panel all keep above.
  wide,
}

/// The colors a look is drawn in, taken from the cover.
@immutable
class LookColors {
  const LookColors._({
    required this.hue,
    required this.chroma,
    required this.accent,
    required this.ground,
  });

  /// From the cover's light [accent], on [ground]: the card, the bar, or
  /// the player's backdrop at its darkest.
  factory LookColors.of(Color accent, Color ground) {
    final hct = Hct.fromInt(accent.toARGB32());
    return LookColors._(
      hue: hct.hue,
      chroma: hct.chroma,
      accent: accent,
      ground: ground,
    );
  }

  final double hue;
  final double chroma;
  final Color accent;
  final Color ground;

  /// The cover's color at [tone], from 0 for black to 100 for white, as
  /// vivid as [chroma] or as the cover's own.
  Color tone(double tone, {double? chroma}) =>
      Color(Hct.from(hue, chroma ?? this.chroma, tone.clamp(0, 100)).toInt());

  /// A shade of the [ground], [deeper] tones darker and up to [vivid] more
  /// vivid. Darker, never lighter: the text over a card is light, and the
  /// card's own tone leaves the artist's name only just as readable as it
  /// must be.
  Color ink(double deeper, {double vivid = 6}) {
    final hct = Hct.fromInt(ground.toARGB32());
    return Color(
      Hct.from(
        hct.hue,
        // A gray card stays gray.
        hct.chroma < 4 ? hct.chroma : math.min(48, hct.chroma + vivid),
        math.max(0, hct.tone - deeper),
      ).toInt(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LookColors && other.accent == accent && other.ground == ground;

  @override
  int get hashCode => Object.hash(accent, ground);
}

/// What moves with the music, in the look chosen in settings: behind the
/// mini player and the bar, under the cover in the phone's full player, and
/// along the foot of the full player in a wide window.
///
/// It moves only while music plays and its levels are known, and not at
/// all where the system asks for less motion, or when turned off in
/// settings. Paused, it settles and stops.
///
/// It fills the room it is given. In the phone's full player it is told
/// where the [cover] is in that room.
class Visualizer extends ConsumerWidget {
  const Visualizer({super.key, required this.place, this.cover});

  final VisualizerPlace place;

  /// Where the cover is, in this widget's own room.
  final Rect? cover;

  /// How long it takes to settle once the music pauses.
  static const settle = Duration(milliseconds: 400);

  /// Whether anything is drawn at all: turned on, and motion not reduced.
  static bool shows(BuildContext context, WidgetRef ref) =>
      ref.watch(visualizerProvider) && !Motion.reduced(context);

  /// How much room under the cover the look chosen wants in the phone's
  /// full player; none when nothing is drawn.
  static double roomUnderCover(BuildContext context, WidgetRef ref) =>
      !shows(context, ref)
      ? 0
      : switch (ref.watch(visualizerLookProvider)) {
          VisualizerLook.bars => BarsLook.roomUnderCover,
          VisualizerLook.ridges => RidgesLook.roomUnderCover,
        };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!shows(context, ref)) return const SizedBox.shrink();
    final palette = ModuloColors.of(context);
    // Where no cover's colors are handed down, as in the bar, those of
    // what plays.
    final playing = ref.watch(
      playbackProvider.select((state) => state.current?.art),
    );
    final art =
        ArtColorsScope.of(context) ??
        (playing == null ? null : ref.watch(artColorsProvider(playing)).value);
    final key = ref.watch(currentLevelsKeyProvider);
    return RepaintBoundary(
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: _Live(
            track: key?.track,
            spectrum: key == null ? null : ref.watch(spectrumProvider(key)),
            playing: ref.watch(
              playbackProvider.select((state) => state.playing),
            ),
            clock: ref.watch(playbackClockProvider),
            now: ref.watch(steadyClockProvider),
            look: ref.watch(visualizerLookProvider),
            flash: ref.watch(visualizerFlashProvider),
            place: place,
            colors: LookColors.of(
              art?.accent ?? palette.accent,
              switch (place) {
                VisualizerPlace.card => art?.tint ?? palette.selected,
                _ => palette.canvas,
              },
            ),
            cover: cover,
          ),
        ),
      ),
    );
  }
}

class _Live extends StatefulWidget {
  const _Live({
    required this.track,
    required this.spectrum,
    required this.playing,
    required this.clock,
    required this.now,
    required this.look,
    required this.flash,
    required this.place,
    required this.colors,
    required this.cover,
  });

  /// The track the levels are of.
  final String? track;

  final Spectrum? spectrum;
  final bool playing;
  final PlaybackClock clock;
  final Duration Function() now;
  final VisualizerLook look;
  final bool flash;
  final VisualizerPlace place;
  final LookColors colors;
  final Rect? cover;

  @override
  State<_Live> createState() => _LiveState();
}

class _LiveState extends State<_Live> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _moment = Moment();

  /// How far up it is, from 0 (at rest) to 1 (as high as the music has
  /// it), moving evenly; drawn eased.
  late double _up = _live ? 1 : 0;

  /// The ticker's time at the frame before.
  Duration? _then;

  /// The levels drawn last, and the track they are of. Its levels are asked
  /// for again when the song comes to play from the device, kept there as it
  /// played: meanwhile they are drawn on, rather than nothing for a moment.
  Spectrum? _drawn;
  String? _drawnTrack;

  Spectrum? get _spectrum =>
      widget.spectrum ??
      (widget.track != null && widget.track == _drawnTrack ? _drawn : null);

  bool get _live => widget.playing && _spectrum != null;

  @override
  void initState() {
    super.initState();
    _show();
    _update();
  }

  @override
  void didUpdateWidget(_Live oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _moment.dispose();
    super.dispose();
  }

  /// Starts the ticker while there is anything to move, and stops it once
  /// all is at rest.
  void _update() {
    if (widget.spectrum case final spectrum?) {
      _drawn = spectrum;
      _drawnTrack = widget.track;
    }
    final resting = !_live && _up == 0;
    if (!resting && !_ticker.isActive) {
      // A new ticker counts from zero.
      _then = null;
      _ticker.start();
    } else if (resting && _ticker.isActive) {
      _ticker.stop();
    }
  }

  /// Draws the moment of the song playing now. Paused, the clock stays on
  /// the moment it stopped at, which is what settles.
  void _show() => _moment.show(
    widget.clock.positionAt(widget.now()).inMicroseconds / 1000,
    Curves.easeInOut.transform(_up),
  );

  void _tick(Duration elapsed) {
    // By the time that has really passed: a screen may refresh 60 times a
    // second or 240.
    final step = elapsed - (_then ?? elapsed);
    _then = elapsed;
    final target = _live ? 1.0 : 0.0;
    if (_up != target) {
      final span = target > _up ? Motion.tint : Visualizer.settle;
      final by = step.inMicroseconds / span.inMicroseconds;
      _up = target > _up
          ? math.min(target, _up + by)
          : math.max(target, _up - by);
    }
    _show();
    // At rest: nothing more to draw until the music moves it.
    if (!_live && _up == 0) _ticker.stop();
  }

  @override
  Widget build(BuildContext context) {
    final spectrum = _spectrum;
    return CustomPaint(
      size: Size.infinite,
      painter: spectrum == null
          ? null
          : Look.of(
              widget.look,
              LookScene(
                moment: _moment,
                spectrum: spectrum,
                place: widget.place,
                colors: widget.colors,
                cover: widget.cover,
                flash: widget.flash,
              ),
            ),
    );
  }
}

/// The moment of the song being drawn, in milliseconds, and how far up the
/// look is, from 0 at rest to 1.
class Moment extends ChangeNotifier {
  double ms = 0;
  double up = 0;

  void show(double ms, double up) {
    if (ms == this.ms && up == this.up) return;
    this.ms = ms;
    this.up = up;
    notifyListeners();
  }
}
