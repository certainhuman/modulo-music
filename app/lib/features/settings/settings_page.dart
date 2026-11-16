import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListView(
      children: [
        const _ServerAddress(),
        const _ServerStatus(),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.memory),
          title: const Text('Core version'),
          subtitle: Text(ref.watch(coreVersionProvider)),
        ),
      ],
    );
  }
}

class _ServerAddress extends ConsumerStatefulWidget {
  const _ServerAddress();

  @override
  ConsumerState<_ServerAddress> createState() => _ServerAddressState();
}

class _ServerAddressState extends ConsumerState<_ServerAddress> {
  late final _controller = TextEditingController(
    text: ref.read(serverUrlProvider).toString(),
  );
  String? _problem;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final url = ServerApi.parseBaseUrl(_controller.text);
    setState(() {
      _problem = url == null
          ? 'Enter an address such as http://192.168.1.10:4650'
          : null;
    });
    if (url != null) await ref.read(serverUrlProvider.notifier).set(url);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              controller: _controller,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Server address',
                border: const OutlineInputBorder(),
                errorText: _problem,
              ),
              onSubmitted: (_) => _save(),
            ),
          ),
          const SizedBox(width: 12),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: FilledButton(onPressed: _save, child: const Text('Save')),
          ),
        ],
      ),
    );
  }
}

class _ServerStatus extends ConsumerWidget {
  const _ServerStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final health = ref.watch(serverHealthProvider);
    final retry = IconButton(
      tooltip: 'Check again',
      icon: const Icon(Icons.refresh),
      onPressed: () => ref.invalidate(serverHealthProvider),
    );
    return health.when(
      loading: () => const ListTile(
        leading: SizedBox.square(
          dimension: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        title: Text('Checking the server'),
      ),
      error: (error, _) => ListTile(
        leading: Icon(Icons.error_outline, color: theme.colorScheme.error),
        title: const Text('Not connected'),
        subtitle: Text('$error'),
        trailing: retry,
      ),
      data: (health) => ListTile(
        leading: Icon(Icons.check_circle, color: theme.colorScheme.primary),
        title: const Text('Connected'),
        subtitle: Text('Server version ${health.serverVersion}'),
        trailing: retry,
      ),
    );
  }
}
