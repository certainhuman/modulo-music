import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/server/admin_models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// What the contact is for, and where it goes.
const contactAbout =
    'A web or email address where whoever runs this server can be reached. '
    'It is sent, in the User-Agent of every request, to MusicBrainz, the '
    'Cover Art Archive, Wikimedia, ListenBrainz and LRCLIB, and to nobody '
    'else. They ask every client for one, so that they can get in touch '
    'about a server that misbehaves rather than block it. MusicBrainz may '
    'slow down a server that names nobody.';

/// Who the services the server asks for metadata, pictures and lyrics are
/// told to contact about it. For administrators.
class ContactCard extends ConsumerWidget {
  const ContactCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final contact = ref.watch(adminContactProvider);
    return SettingsGroup(
      title: 'Contact',
      description:
          'Sent to the services the server asks for metadata, pictures and '
          'lyrics, so that they can reach you.',
      children: cardContent(
        context,
        contact,
        rows: 1,
        onRetry: () => ref.invalidate(adminContactProvider),
        data: (contact) => [_ContactTile(contact: contact)],
      ),
    );
  }
}

class _ContactTile extends StatelessWidget {
  const _ContactTile({required this.contact});

  final ServerContact contact;

  @override
  Widget build(BuildContext context) {
    final inUse = contact.inUse;
    final danger = Theme.of(context).colorScheme.error;
    return ListTile(
      leading: inUse == null
          ? Icon(Icons.warning_amber, color: danger)
          : const Icon(Icons.contact_mail_outlined),
      title: Text(inUse ?? 'Not set'),
      subtitle: Text(switch (contact.from) {
        ContactFrom.administration => 'Set here',
        ContactFrom.environment => 'From MODULO_CONTACT on the server',
        null => 'MusicBrainz may slow down a server that names nobody',
      }),
      trailing: const Icon(Icons.edit_outlined),
      onTap: () => showDialog<void>(
        context: context,
        builder: (_) => ContactDialog(contact: contact),
      ),
    );
  }
}

/// Changes the contact, saying what it is for.
class ContactDialog extends ConsumerStatefulWidget {
  const ContactDialog({super.key, required this.contact});

  final ServerContact contact;

  @override
  ConsumerState<ContactDialog> createState() => _ContactDialogState();
}

class _ContactDialogState extends ConsumerState<ContactDialog> {
  // What was set here, never what MODULO_CONTACT says: left empty, that is
  // what is sent.
  late final _field = TextEditingController(text: widget.contact.value ?? '');
  bool _busy = false;
  String? _problem;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    final text = _field.text.trim();
    try {
      await ref.read(serverApiProvider).setContact(text.isEmpty ? null : text);
      if (!mounted) return;
      ref.invalidate(adminContactProvider);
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
    final environment = widget.contact.environment;
    final problem = _problem;
    return AlertDialog(
      title: const Text('Contact'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(contactAbout, style: theme.textTheme.bodyMedium),
              const SizedBox(height: 12),
              TextField(
                controller: _field,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
                decoration: InputDecoration(
                  labelText: 'Web or email address',
                  helperText: environment == null
                      ? 'Leave it empty to name nobody.'
                      : 'Leave it empty to send what MODULO_CONTACT says on '
                            'the server: $environment',
                  helperMaxLines: 3,
                ),
              ),
              if (problem != null) ...[
                const SizedBox(height: 12),
                Text(problem, style: TextStyle(color: theme.colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
