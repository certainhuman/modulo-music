import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/offline_owner.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/theme/tokens.dart';

/// Signs out, from the account menu or Settings.
///
/// When music is downloaded to this device it asks first, saying that the
/// downloads stay for [keptAfterSigningOut] and offering to remove them
/// instead. With nothing downloaded there is nothing to say, so it signs
/// out at once.
Future<void> signOutHere(BuildContext context, WidgetRef ref) async {
  final playback = ref.read(playbackProvider.notifier);
  final session = ref.read(sessionProvider.notifier);
  final outbox = ref.read(outboxProvider.notifier);
  final online = ref.read(onlineProvider);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final tracks = ref.read(downloadsAvailableProvider)
      ? ref.read(downloadsProvider).saved.length
      : 0;
  var removeDownloads = false;
  if (tracks > 0) {
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => _SignOutDialog(tracks: tracks),
    );
    if (answer == null) return;
    removeDownloads = answer;
  }
  // Stop the music first: it belongs to the account being left.
  await playback.stop();
  // What the server has not been told yet gets a last try, briefly: what is
  // still not sent waits for the account to sign in here again.
  if (online) await outbox.sendBeforeLeaving();
  await _signOut(session, messenger, removeDownloads: removeDownloads);
}

/// Signs out, or says why it could not, with a way to try again: a web
/// browser stays signed in until the server has been told.
Future<void> _signOut(
  SessionController session,
  ScaffoldMessengerState? messenger, {
  required bool removeDownloads,
}) async {
  try {
    await session.signOut(removeDownloads: removeDownloads);
  } on ServerException catch (error) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text('Still signed in. ${error.message}'),
        action: SnackBarAction(
          label: 'Try again',
          onPressed: () => unawaited(
            _signOut(session, messenger, removeDownloads: removeDownloads),
          ),
        ),
      ),
    );
  }
}

/// Says what signing out keeps, with a way to remove it as well. Pops with
/// whether to remove the downloads, or `null` to stay signed in.
class _SignOutDialog extends StatefulWidget {
  const _SignOutDialog({required this.tracks});

  final int tracks;

  @override
  State<_SignOutDialog> createState() => _SignOutDialogState();
}

class _SignOutDialogState extends State<_SignOutDialog> {
  bool _remove = false;

  @override
  Widget build(BuildContext context) {
    final days = keptAfterSigningOut.inDays;
    final kept = widget.tracks == 1
        ? 'The track downloaded to this device stays here for $days days, '
              'ready for when you sign in again. If anyone else signs in '
              'here first, it is removed.'
        : 'The ${widget.tracks} tracks downloaded to this device stay here '
              'for $days days, ready for when you sign in again. If anyone '
              'else signs in here first, they are removed.';
    return AlertDialog(
      title: const Text('Sign out?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(kept),
          const SizedBox(height: Space.sm),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Remove downloads now'),
            value: _remove,
            onChanged: (remove) => setState(() => _remove = remove ?? false),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_remove),
          child: const Text('Sign out'),
        ),
      ],
    );
  }
}
