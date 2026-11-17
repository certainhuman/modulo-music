import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// Asks for the current password and a new one, and changes it.
///
/// The server signs the account out everywhere else, so the dialog says so
/// before and after.
Future<void> showChangePasswordDialog(BuildContext context) async {
  final changed = await showDialog<bool>(
    context: context,
    builder: (_) => const _ChangePasswordDialog(),
  );
  if ((changed ?? false) && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Password changed. Other devices have to sign in again.'),
      ),
    );
  }
}

class _ChangePasswordDialog extends ConsumerStatefulWidget {
  const _ChangePasswordDialog();

  @override
  ConsumerState<_ChangePasswordDialog> createState() =>
      _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends ConsumerState<_ChangePasswordDialog> {
  /// The server's own minimum.
  static const _shortest = 8;

  final _current = TextEditingController();
  final _new = TextEditingController();
  final _repeated = TextEditingController();
  bool _busy = false;
  String? _problem;

  @override
  void dispose() {
    _current.dispose();
    _new.dispose();
    _repeated.dispose();
    super.dispose();
  }

  Future<void> _change() async {
    if (_busy) return;
    final problem = switch (null) {
      _ when _current.text.isEmpty => 'Enter your current password.',
      _ when _new.text.length < _shortest =>
        'The new password needs at least $_shortest characters.',
      _ when _new.text != _repeated.text =>
        'The two new passwords are not the same.',
      _ => null,
    };
    setState(() {
      _problem = problem;
      _busy = problem == null;
    });
    if (problem != null) return;

    try {
      await ref
          .read(serverApiProvider)
          .changePassword(current: _current.text, replacement: _new.text);
      if (mounted) Navigator.pop(context, true);
    } on ServerException catch (error) {
      if (mounted) {
        setState(() {
          _problem = error.code == 'invalid_credentials'
              ? 'Your current password is not right.'
              : error.message;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final problem = _problem;
    InputDecoration labelled(String label, {String? helper}) => InputDecoration(
      labelText: label,
      helperText: helper,
      border: const OutlineInputBorder(),
    );
    return AlertDialog(
      title: const Text('Change password'),
      content: SizedBox(
        width: 360,
        child: AutofillGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _current,
                autofocus: true,
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                textInputAction: TextInputAction.next,
                decoration: labelled('Current password'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _new,
                obscureText: true,
                autofillHints: const [AutofillHints.newPassword],
                textInputAction: TextInputAction.next,
                decoration: labelled(
                  'New password',
                  helper: 'At least $_shortest characters.',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _repeated,
                obscureText: true,
                autofillHints: const [AutofillHints.newPassword],
                decoration: labelled('New password again'),
                onSubmitted: (_) => _change(),
              ),
              const SizedBox(height: 12),
              Text(
                'Every other device signed in to this account will have to '
                'sign in again.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (problem != null) ...[
                const SizedBox(height: 8),
                Text(problem, style: TextStyle(color: theme.colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _change,
          child: const Text('Change'),
        ),
      ],
    );
  }
}
