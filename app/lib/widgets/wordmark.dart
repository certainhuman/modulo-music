import 'package:material_ui/material_ui.dart';

/// Modulo's name, set as its mark: lower case, heavy and tight.
class Wordmark extends StatelessWidget {
  const Wordmark({super.key, this.size = 24, this.centeredIn});

  /// The height of its letters, roughly.
  final double size;

  /// With it, it is this tall, and its letters' middle, from the baseline to
  /// the tops of the d and the l, is its middle: to line it up with what is
  /// beside it. Otherwise it is as tall as its line, its letters a little
  /// below the line's middle, as nothing reaches below the baseline.
  final double? centeredIn;

  /// How high its letters reach above the baseline, the tops of the d and
  /// the l, as a share of the size it is drawn at: as Figtree has them.
  static const lettersHeight = 0.70;

  @override
  Widget build(BuildContext context) {
    final name = Text(
      'modulo',
      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
        fontSize: size,
        fontWeight: FontWeight.w800,
        letterSpacing: -size * 0.02,
        height: 1.1,
      ),
    );
    final height = centeredIn;
    if (height == null) return name;
    // The baseline is drawn on the nearest whole pixel to where it is put,
    // so the letters may be half a pixel off at most.
    final drawn = MediaQuery.textScalerOf(context).scale(size);
    return SizedBox(
      height: height,
      child: Baseline(
        baseline: (height + lettersHeight * drawn) / 2,
        baselineType: TextBaseline.alphabetic,
        child: name,
      ),
    );
  }
}
