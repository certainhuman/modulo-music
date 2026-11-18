import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/account_button.dart';
import 'package:modulo/theme/tokens.dart';

/// The title at the top of a section's own page: Home, Search, the
/// library. On a phone the account button is beside it; on a desktop it is
/// at the corner of the page.
class PageTitle extends StatelessWidget {
  const PageTitle(this.title, {super.key});

  final String title;

  /// Below this width there is no corner to keep it in.
  static const _accountBeside = 840.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < _accountBeside;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        narrow ? Space.md : Space.xl,
        narrow ? Space.md : Space.lg,
        // Room for the account button in the corner.
        narrow ? Space.lg : 64,
        Space.sm,
      ),
      child: Row(
        children: [
          if (narrow) ...[
            const AccountButton(),
            const SizedBox(width: Space.sm),
          ],
          Expanded(
            child: Semantics(
              header: true,
              child: Padding(
                padding: EdgeInsets.zero,
                child: Text(
                  title,
                  style: narrow
                      ? theme.textTheme.headlineSmall
                      : theme.textTheme.headlineMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What Home greets with, by the time of day.
String greetingAt(DateTime now) => switch (now.hour) {
  >= 5 && < 12 => 'Good morning',
  >= 12 && < 18 => 'Good afternoon',
  _ => 'Good evening',
};
