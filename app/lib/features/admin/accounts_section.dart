import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/admin/admin_format.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/server/admin_models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/widgets/account_picture.dart';

/// The accounts on the server: adding to them, renaming any, and changing,
/// disabling and deleting any but one's own.
class AccountsSection extends ConsumerWidget {
  const AccountsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(sessionProvider).value?.user;
    return SettingsGroup(
      title: 'Accounts',
      trailing: TextButton.icon(
        icon: const Icon(Icons.person_add),
        label: const Text('Add account'),
        onPressed: () => showDialog<void>(
          context: context,
          builder: (context) => const _AddAccountDialog(),
        ),
      ),
      children: cardContent(
        context,
        ref.watch(adminAccountsProvider),
        rows: 2,
        onRetry: () => ref.invalidate(adminAccountsProvider),
        data: (accounts) => [
          for (final account in accounts)
            _AccountTile(
              key: ValueKey(account.user.id),
              account: account,
              isMe: account.user.id == me?.id,
            ),
        ],
      ),
    );
  }
}

enum _Action { rename, role, disabled, password, delete }

class _AccountTile extends ConsumerStatefulWidget {
  const _AccountTile({super.key, required this.account, required this.isMe});

  final ManagedAccount account;
  final bool isMe;

  @override
  ConsumerState<_AccountTile> createState() => _AccountTileState();
}

class _AccountTileState extends ConsumerState<_AccountTile> {
  /// While renaming, the name as typed, in the name's place.
  TextEditingController? _name;

  /// The name just given, shown until the list of accounts has it.
  String? _given;

  bool _saving = false;
  String? _problem;

  @override
  void didUpdateWidget(_AccountTile old) {
    super.didUpdateWidget(old);
    if (widget.account.user.username == _given) _given = null;
  }

  @override
  void dispose() {
    _name?.dispose();
    super.dispose();
  }

  void _startRenaming() {
    final name = widget.account.user.username;
    setState(() {
      _name = TextEditingController(text: name)
        ..selection = TextSelection(baseOffset: 0, extentOffset: name.length);
      _problem = null;
    });
  }

  void _stopRenaming() {
    final name = _name;
    setState(() {
      _name = null;
      _problem = null;
      _saving = false;
    });
    // Not while the field it belongs to is still on screen.
    WidgetsBinding.instance.addPostFrameCallback((_) => name?.dispose());
  }

  Future<void> _rename() async {
    final field = _name;
    if (field == null || _saving) return;
    final name = field.text.trim();
    if (name == widget.account.user.username) {
      _stopRenaming();
      return;
    }
    setState(() {
      _saving = true;
      _problem = null;
    });
    try {
      await ref
          .read(serverApiProvider)
          .renameAccount(widget.account.user.id, name);
    } on ServerException catch (error) {
      if (mounted) {
        setState(() {
          _problem = error.message;
          _saving = false;
        });
      }
      return;
    }
    if (!mounted) return;
    _given = name;
    _stopRenaming();
    // What the app calls whoever is signed in here.
    if (widget.isMe) {
      unawaited(ref.read(sessionProvider.notifier).refreshUser());
    }
    ref.invalidate(adminAccountsProvider);
  }

  /// Asks, and answers whether the answer was yes.
  Future<bool> _confirm(
    BuildContext context, {
    required String title,
    required String message,
    required String action,
    bool danger = false,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: SizedBox(width: 360, child: Text(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: danger ? dangerButton(context) : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _act(BuildContext context, _Action action) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final api = ref.read(serverApiProvider);
    final account = widget.account;
    final user = account.user;
    final name = user.username;

    final Future<void> Function() change;
    switch (action) {
      case _Action.rename:
        _startRenaming();
        return;
      case _Action.role:
        final confirmed = user.isAdmin
            ? await _confirm(
                context,
                title: 'Remove $name as administrator?',
                message:
                    'They keep their account but lose access to '
                    'Administration.',
                action: 'Remove',
              )
            : await _confirm(
                context,
                title: 'Make $name an administrator?',
                message:
                    'They can manage every account, including yours, and '
                    "the server's sources.",
                action: 'Make administrator',
              );
        if (!confirmed) return;
        change = () => api.changeAccount(user.id, isAdmin: !user.isAdmin);
      case _Action.disabled:
        // Enabling takes nothing away, so it is not asked about.
        if (!account.disabled) {
          final confirmed = await _confirm(
            context,
            title: 'Disable $name?',
            message:
                "They're signed out everywhere and can't sign in. Their "
                'data is kept.',
            action: 'Disable',
            danger: true,
          );
          if (!confirmed) return;
        }
        change = () => api.changeAccount(user.id, disabled: !account.disabled);
      case _Action.password:
        final reset = await showDialog<bool>(
          context: context,
          builder: (_) => _ResetPasswordDialog(account: account),
        );
        if (reset != true) return;
        messenger?.showSnackBar(
          SnackBar(
            content: Text('Password reset. $name has to sign in again.'),
          ),
        );
        change = () async {};
      case _Action.delete:
        final confirmed = await _confirm(
          context,
          title: 'Delete $name?',
          message:
              "They're signed out everywhere and lose access to this "
              "server. This can't be undone.",
          action: 'Delete',
          danger: true,
        );
        if (!confirmed) return;
        change = () => api.deleteUser(user.id);
    }

    try {
      await change();
    } on ServerException catch (error) {
      messenger?.showSnackBar(SnackBar(content: Text(error.message)));
    }
    if (context.mounted) ref.invalidate(adminAccountsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final account = widget.account;
    final isMe = widget.isMe;
    final user = account.user;
    final name = _given ?? user.username;
    final field = _name;
    final problem = _problem;
    final roles = [
      if (user.isAdmin) 'Administrator',
      if (isMe) 'You',
      if (account.disabled) 'Disabled',
    ];
    final use = [
      if (account.devices case final devices?)
        devices == 0 ? 'Not signed in' : countOf(devices, 'device'),
      if (account.lastSeenAt case final seen?)
        'Last seen ${formatAgo(seen, DateTime.now())}',
      if (account.createdAt case final created?)
        'Created ${formatDay(created)}',
    ];
    return ListTile(
      // Faded while disabled, which the line under the name says.
      leading: Opacity(
        opacity: account.disabled ? 0.35 : 1,
        child: AccountPicture(user.id),
      ),
      title: field == null
          ? Text(name)
          : CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape): _stopRenaming,
              },
              child: TextField(
                controller: field,
                autofocus: true,
                autocorrect: false,
                // Not disabled while saving, which would take the focus
                // away from it, to type again after a refusal.
                readOnly: _saving,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'Username',
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                ),
                // Keeps the focus, which Enter would otherwise take away,
                // for a name that is refused.
                onEditingComplete: _rename,
              ),
            ),
      subtitle: field != null && problem != null
          ? Text(problem, style: TextStyle(color: theme.colorScheme.error))
          : roles.isEmpty && use.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (roles.isNotEmpty)
                  Text(
                    roles.join(' · '),
                    style: account.disabled
                        ? TextStyle(color: theme.colorScheme.error)
                        : null,
                  ),
                if (use.isNotEmpty) Text(use.join(' · ')),
              ],
            ),
      trailing: field != null
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Save',
                  icon: const Icon(Icons.check),
                  onPressed: _saving ? null : _rename,
                ),
                IconButton(
                  tooltip: 'Cancel',
                  icon: const Icon(Icons.close),
                  onPressed: _stopRenaming,
                ),
              ],
            )
          : PopupMenuButton<_Action>(
              tooltip: 'Change $name',
              onSelected: (action) => _act(context, action),
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: _Action.rename,
                  child: Text('Rename'),
                ),
                // The server refuses the rest for the account asking.
                if (!isMe) ...[
                  PopupMenuItem(
                    value: _Action.role,
                    child: Text(
                      user.isAdmin
                          ? 'Remove as administrator'
                          : 'Make administrator',
                    ),
                  ),
                  PopupMenuItem(
                    value: _Action.disabled,
                    child: Text(account.disabled ? 'Enable' : 'Disable'),
                  ),
                  const PopupMenuItem(
                    value: _Action.password,
                    child: Text('Reset password'),
                  ),
                  const PopupMenuItem(
                    value: _Action.delete,
                    child: Text('Delete'),
                  ),
                ],
              ],
            ),
    );
  }
}

/// Asks for a new password for someone else, and sets it.
class _ResetPasswordDialog extends ConsumerStatefulWidget {
  const _ResetPasswordDialog({required this.account});

  final ManagedAccount account;

  @override
  ConsumerState<_ResetPasswordDialog> createState() =>
      _ResetPasswordDialogState();
}

class _ResetPasswordDialogState extends ConsumerState<_ResetPasswordDialog> {
  /// The server's own minimum.
  static const _shortest = 8;

  final _new = TextEditingController();
  final _repeated = TextEditingController();
  bool _busy = false;
  String? _problem;

  @override
  void dispose() {
    _new.dispose();
    _repeated.dispose();
    super.dispose();
  }

  Future<void> _reset() async {
    if (_busy) return;
    final problem = _new.text.length < _shortest
        ? 'Use at least $_shortest characters.'
        : _new.text != _repeated.text
        ? "Passwords don't match."
        : null;
    setState(() {
      _problem = problem;
      _busy = problem == null;
    });
    if (problem != null) return;
    try {
      await ref
          .read(serverApiProvider)
          .resetPassword(widget.account.user.id, _new.text);
      if (mounted) Navigator.pop(context, true);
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
    final name = widget.account.user.username;
    final problem = _problem;
    return AlertDialog(
      title: Text("Reset $name's password"),
      scrollable: true,
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '$name will be signed out everywhere. Anyone with the new '
              'password, including you, can sign in as them and see their '
              'library, favorites, playlists and history.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: ModuloColors.of(context).textSecondary,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _new,
              autofocus: true,
              obscureText: true,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'New password',
                helperText: 'At least $_shortest characters.',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _repeated,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Confirm new password',
              ),
              onSubmitted: (_) => _reset(),
            ),
            if (problem != null) ...[
              const SizedBox(height: 8),
              Text(problem, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _reset,
          child: const Text('Reset'),
        ),
      ],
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
      if (!mounted) return;
      ref.invalidate(adminAccountsProvider);
      Navigator.pop(context);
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
      scrollable: true,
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
              decoration: const InputDecoration(labelText: 'Username'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Password',
                helperText:
                    'At least 8 characters. Share it with them yourself.',
              ),
              onSubmitted: (_) => _create(),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Administrator'),
              subtitle: const Text('Can manage accounts and the server'),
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
