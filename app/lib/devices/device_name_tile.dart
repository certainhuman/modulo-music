import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/devices_sheet.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/server/server_api.dart';

/// This device's name, as the account's other devices show it, with a way
/// to change it.
class DeviceNameTile extends ConsumerWidget {
  const DeviceNameTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String? known = ref.watch(
      devicesProvider.select((devices) => devices.self?.name),
    );
    final String name = known ?? ref.watch(deviceNameProvider);
    final online = ref.watch(onlineProvider);
    return ListTile(
      leading: Icon(platformIcon(thisPlatform)),
      title: const Text('Device name'),
      subtitle: Text(online ? name : '$name\nNeeds the server to change'),
      isThreeLine: !online,
      trailing: online ? const Icon(Icons.edit_outlined) : null,
      onTap: online
          ? () => showDialog<void>(
              context: context,
              builder: (context) => _RenameDialog(name: name),
            )
          : null,
    );
  }
}

class _RenameDialog extends ConsumerStatefulWidget {
  const _RenameDialog({required this.name});

  final String name;

  @override
  ConsumerState<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends ConsumerState<_RenameDialog> {
  late final _field = TextEditingController(text: widget.name);
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _field.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give it a name.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(playbackSyncProvider).rename(name);
      if (mounted) Navigator.of(context).pop();
    } on ServerException catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Device name'),
    content: TextField(
      controller: _field,
      autofocus: true,
      maxLength: 100,
      decoration: InputDecoration(
        labelText: 'Name',
        helperText: 'What your other devices call this one',
        errorText: _error,
      ),
      onSubmitted: (_) => _save(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _saving ? null : _save,
        child: const Text('Save'),
      ),
    ],
  );
}
