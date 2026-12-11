import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/error_state.dart';

/// What a page shows in place of what it has nothing saved of, while the
/// server cannot be reached: that it is not saved, and where what is can
/// be found. As Search says it needs the server.
class NotSavedState extends ConsumerWidget {
  const NotSavedState({super.key, this.title = 'Not saved for offline'});

  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) => EmptyState(
    icon: Icons.cloud_off,
    title: title,
    // A web browser keeps no downloads.
    message: ref.watch(downloadsAvailableProvider)
        ? 'Your downloads are in the library.'
        : 'It shows here once your server is back.',
    actionLabel: 'Open your library',
    onAction: () => goToLibrary(ref),
  );
}

/// What shows where something failed to load: [NotSavedState] where that
/// is for want of the server, and otherwise why, with a way to try again.
class LoadFailure extends ConsumerWidget {
  const LoadFailure({super.key, required this.error, required this.onRetry});

  final Object? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final error = this.error;
    if (error is ServerUnreachableException || !ref.watch(onlineProvider)) {
      return const NotSavedState();
    }
    return ErrorState(
      message: switch (error) {
        ServerException(:final message) => message,
        _ => '$error',
      },
      onRetry: onRetry,
    );
  }
}
