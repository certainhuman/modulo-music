import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// What a page with nothing to show says instead: what would be here, how
/// to get it there, and, where there is one, a button that starts on it.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  }) : assert((actionLabel == null) == (onAction == null));

  final IconData icon;
  final String title;
  final String message;

  /// The button under the message, if there is something to do.
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => StateMessage(
    icon: icon,
    title: title,
    message: message,
    action: switch ((actionLabel, onAction)) {
      (final label?, final onPressed?) => FilledButton(
        onPressed: onPressed,
        child: Text(label),
      ),
      _ => null,
    },
  );
}

/// An icon in a circle, a title, a message and a button, in the middle of
/// the space there is, and scrolling where there is too little: what
/// [EmptyState] and `ErrorState` show.
class StateMessage extends StatelessWidget {
  const StateMessage({
    super.key,
    required this.icon,
    required this.message,
    this.title,
    this.action,
  });

  final IconData icon;
  final String? title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final title = this.title;
    final action = this.action;
    final content = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.xl,
        vertical: Space.xxl,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.selected,
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Icon(icon, size: 32, color: colors.textSecondary),
              ),
            ),
            const SizedBox(height: Space.lg),
            if (title != null) ...[
              Text(
                title,
                style: theme.textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: Space.sm),
            ],
            Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
            if (action != null) ...[const SizedBox(height: Space.xl), action],
          ],
        ),
      ),
    );
    // Sized to what it shows where there is room, so it can sit in a list,
    // and scrolling where there is not.
    return Center(child: SingleChildScrollView(child: content));
  }
}
