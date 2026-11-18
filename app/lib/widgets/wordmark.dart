import 'package:material_ui/material_ui.dart';

/// Modulo's name, set as its mark: lower case, heavy and tight.
class Wordmark extends StatelessWidget {
  const Wordmark({super.key, this.size = 24});

  /// The height of its letters, roughly.
  final double size;

  @override
  Widget build(BuildContext context) => Text(
    'modulo',
    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
      fontSize: size,
      fontWeight: FontWeight.w800,
      letterSpacing: -size * 0.02,
      height: 1.1,
    ),
  );
}
