import 'package:material_ui/material_ui.dart';

/// The square that stands where cover art will go, in a list row.
class ArtPlaceholder extends StatelessWidget {
  const ArtPlaceholder({super.key, required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Icon(icon, color: colors.onSurfaceVariant),
    );
  }
}
