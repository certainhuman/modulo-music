import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/shell/account_button.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// A strip across the top of the page while the server cannot be reached,
/// saying so and offering to try again. Takes no space otherwise.
///
/// A try that finds the server no better says so on its button for a
/// moment, "Still offline", before offering to try again.
class OfflineBanner extends ConsumerStatefulWidget {
  const OfflineBanner({super.key, this.endRoom = 0});

  /// Room left free at the strip's end, for what the shell puts over the
  /// page there: the account button, on a desktop.
  final double endRoom;

  /// How long a try that failed says so.
  static const stillOfflineFor = Duration(seconds: 3);

  @override
  ConsumerState<OfflineBanner> createState() => _OfflineBannerState();
}

enum _Try { ready, trying, failed }

class _OfflineBannerState extends ConsumerState<OfflineBanner> {
  var _try = _Try.ready;
  Timer? _reset;

  Future<void> _tryAgain() async {
    _reset?.cancel();
    setState(() => _try = _Try.trying);
    final found = await ref
        .read(connectionMonitorProvider)
        .checkNow(manual: true);
    if (!mounted) return;
    // Found, the strip goes.
    if (found) {
      setState(() => _try = _Try.ready);
      return;
    }
    setState(() => _try = _Try.failed);
    _reset = Timer(OfflineBanner.stillOfflineFor, () {
      if (mounted) setState(() => _try = _Try.ready);
    });
  }

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(onlineProvider)) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return Material(
      color: colors.raised,
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: Space.lg,
          end: widget.endRoom > Space.xs ? CornerRoom.of(context) : Space.xs,
          top: Space.xs,
          bottom: Space.xs,
        ),
        child: Row(
          children: [
            Icon(Icons.cloud_off, size: 18, color: colors.accent),
            const SizedBox(width: Space.md),
            Expanded(
              child: Text(
                // A web browser keeps no downloads to show.
                ref.watch(downloadsAvailableProvider)
                    ? 'Offline. Showing your downloads.'
                    : 'Offline.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
            TextButton(
              onPressed: _try == _Try.ready ? _tryAgain : null,
              child: Text(switch (_try) {
                _Try.ready => 'Try again',
                _Try.trying => 'Trying…',
                _Try.failed => 'Still offline',
              }),
            ),
          ],
        ),
      ),
    );
  }
}
