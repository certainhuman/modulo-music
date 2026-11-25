import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/theme/modulo_theme.dart';

/// The colour for what is said of an upgrade.
Color upgradeToneColor(BuildContext context, UpgradeTone tone) {
  final theme = Theme.of(context);
  final colors = ModuloColors.of(context);
  return switch (tone) {
    UpgradeTone.moving || UpgradeTone.done => theme.colorScheme.primary,
    UpgradeTone.waiting => colors.textSecondary,
    UpgradeTone.failed => theme.colorScheme.error,
    UpgradeTone.quiet => colors.textMuted,
  };
}
