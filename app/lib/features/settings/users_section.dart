import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// The accounts on the server, for administrators to add to and remove from.
class UsersSection extends ConsumerWidget {
  const UsersSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final me = ref.watch(sessionProvider).value?.user;
    final users = ref.watch(usersProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
          child: Row(
            children: [
              Expanded(
                child: Text('Accounts', style: theme.textTheme.titleSmall),
              ),
              TextButton.icon(
                icon: const Icon(Icons.person_add),
                label: const Text('Add account'),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (context) => const _AddAccountDialog(),
                ),
              ),
            ],
          ),
        ),
        ...users.when(
          loading: () => const [
            Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
          ],
          error: (error, _) => [
            ListTile(
              leading: Icon(
                Icons.error_outline,
                color: theme.colorScheme.error,
              ),
              title: Text('$error'),
              trailing: IconButton(
                tooltip: 'Try again',
                icon: const Icon(Icons.refresh),
                onPressed: () => ref.invalidate(usersProvider),
              ),
            ),
          ],
          data: (users) => [
            for (final user in users)
              _UserTile(user: user, isMe: user.id == me?.id),
          ],
        ),
      ],
    );
  }
}

class _UserTile extends ConsumerWidget {
  const _UserTile({required this.user, required this.isMe});

  final User user;
  final bool isMe;

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete ${user.username}?'),
        content: const Text(
          'They are signed out everywhere and can no longer use this '
          'server. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await ref.read(serverApiProvider).deleteUser(user.id);
    } on ServerException catch (error) {
      messenger?.showSnackBar(SnackBar(content: Text(error.message)));
    }
    ref.invalidate(usersProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final roles = [if (user.isAdmin) 'Administrator', if (isMe) 'You'];
    return ListTile(
      leading: const Icon(Icons.person),
      title: Text(user.username),
      subtitle: roles.isEmpty ? null : Text(roles.join(' · ')),
      // The server refuses to delete the account making the request, so the
      // option is not offered for it.
      trailing: isMe
          ? null
          : IconButton(
              tooltip: 'Delete ${user.username}',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _delete(context, ref),
            ),
    );
  }
}

class _AddAccountDialog extends ConsumerStatefulWidget {
  const _AddAccountDialog();

  @override
  ConsumerState<_AddAccountDialog> createState() => _AddAccountDialogState();
}

class _AddAccountDialogState extends ConsumerState<_AddAccountDialog> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _isAdmin = false;
  bool _busy = false;
  String? _problem;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await ref
          .read(serverApiProvider)
          .createUser(
            username: _username.text.trim(),
            password: _password.text,
            isAdmin: _isAdmin,
          );
      ref.invalidate(usersProvider);
      if (mounted) Navigator.pop(context);
    } on ServerException catch (error) {
      if (mounted) {
        setState(() {
          _problem = error.message;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final problem = _problem;
    return AlertDialog(
      title: const Text('Add account'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _username,
              autofocus: true,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Username',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Password',
                helperText: 'At least 8 characters. Tell it to them yourself.',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _create(),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Administrator'),
              subtitle: const Text('Can manage accounts and the library'),
              value: _isAdmin,
              onChanged: (value) => setState(() => _isAdmin = value),
            ),
            if (problem != null)
              Text(problem, style: TextStyle(color: theme.colorScheme.error)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _create,
          child: const Text('Add'),
        ),
      ],
    );
  }
}
