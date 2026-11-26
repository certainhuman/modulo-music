import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/account_button.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/tokens.dart';

/// The title at the top of a section's own page: Home, Search, the
/// library. On a phone the account button is beside it; on a desktop it is
/// at the corner of the page. A window on its side has no room for it: the
/// navigation says where it is, and on a phone the account button is among
/// the tabs.
class PageTitle extends StatelessWidget {
  const PageTitle(this.title, {super.key});

  final String title;

  /// Below this width there is no corner to keep it in.
  static const _accountBeside = 840.0;

  /// The room a line at the top of a section's page leaves at its end: in
  /// a wide window, for the account button over it there; else [otherwise].
  /// For the line that is all the page has at its top, on its side.
  static double endRoom(BuildContext context, double otherwise) =>
      MediaQuery.sizeOf(context).width < _accountBeside
      ? otherwise
      : CornerRoom.of(context);

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (onItsSide(size)) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final narrow = size.width < _accountBeside;
    // Where the app has the window's title bar, the row moves the window
    // wherever nothing on it is pressed: the title too.
    return WindowDragArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          narrow ? Space.md : Space.xl,
          narrow ? Space.md : Space.lg,
          narrow ? Space.lg : CornerRoom.of(context),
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
                child: IgnorePointer(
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
