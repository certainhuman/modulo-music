import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// Every source of audio the server knows, as the administrator has set
/// them up. Only administrators may ask.
final sourcesProvider = FutureProvider<List<SourceInfo>>(
  (ref) => ref.watch(serverApiProvider).sources(),
);

/// Where the server fetches audio from: which sources are on, in what order
/// they are asked, and how each is set up. For administrators.
class SourcesSection extends ConsumerWidget {
  const SourcesSection({super.key});

  Future<void> _change(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function(ServerApi api) change,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await change(ref.read(serverApiProvider));
    } on ServerException catch (error) {
      messenger?.showSnackBar(SnackBar(content: Text(error.message)));
    }
    ref.invalidate(sourcesProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final sources = ref.watch(sourcesProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text(
            'Where audio comes from',
            style: theme.textTheme.titleSmall,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Text(
            'Sources are asked in this order. Drag to change it.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        switch (sources) {
          AsyncData(:final value) => ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: value.length,
            onReorderItem: (from, to) {
              final keys = [for (final source in value) source.key];
              keys.insert(to, keys.removeAt(from));
              _change(context, ref, (api) => api.reorderSources(keys));
            },
            itemBuilder: (context, index) => _SourceTile(
              key: ValueKey(value[index].key),
              source: value[index],
              index: index,
              onEnabled: (enabled) => _change(
                context,
                ref,
                (api) => api.updateSource(value[index].key, enabled: enabled),
              ),
            ),
          ),
          AsyncError(:final error) => ListTile(
            leading: Icon(Icons.error_outline, color: theme.colorScheme.error),
            title: Text('$error'),
            trailing: IconButton(
              tooltip: 'Try again',
              icon: const Icon(Icons.refresh),
              onPressed: () => ref.invalidate(sourcesProvider),
            ),
          ),
          _ => const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          ),
        },
      ],
    );
  }
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({
    super.key,
    required this.source,
    required this.index,
    required this.onEnabled,
  });

  final SourceInfo source;
  final int index;
  final ValueChanged<bool> onEnabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reason = source.unavailableReason;
    final kind = switch (source.lane) {
      SourceLane.fill => 'Fills in missing audio',
      SourceLane.upgrade => 'Finds better audio',
    };
    return ListTile(
      leading: ReorderableDragStartListener(
        index: index,
        child: const Tooltip(
          message: 'Drag to move',
          child: Icon(Icons.drag_handle),
        ),
      ),
      title: Text(source.name),
      subtitle: Text(
        source.available ? kind : '$kind. Not usable: $reason',
        style: source.available
            ? null
            : TextStyle(color: theme.colorScheme.error),
      ),
      onTap: () => showDialog<void>(
        context: context,
        builder: (_) => _SourceDialog(source: source),
      ),
      trailing: Switch(value: source.enabled, onChanged: onEnabled),
    );
  }
}

/// A source's settings, and a way to try it.
class _SourceDialog extends ConsumerStatefulWidget {
  const _SourceDialog({required this.source});

  final SourceInfo source;

  @override
  ConsumerState<_SourceDialog> createState() => _SourceDialogState();
}

class _SourceDialogState extends ConsumerState<_SourceDialog> {
  late final _fields = {
    for (final field in widget.source.fields)
      field.key: TextEditingController(text: field.value ?? ''),
  };

  /// Secrets that are set and were not touched are left as they are.
  final _touched = <String>{};
  bool _busy = false;
  String? _problem;
  String? _checked;
  bool? _checkedOk;

  @override
  void dispose() {
    for (final controller in _fields.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Map<String, Object?> get _changes => {
    for (final field in widget.source.fields)
      if (!field.secret || _touched.contains(field.key))
        field.key: _fields[field.key]!.text.trim().isEmpty
            ? null
            : _fields[field.key]!.text.trim(),
  };

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await ref
          .read(serverApiProvider)
          .updateSource(widget.source.key, settings: _changes);
      ref.invalidate(sourcesProvider);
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

  Future<void> _check() async {
    setState(() {
      _busy = true;
      _problem = null;
      _checked = null;
    });
    try {
      final api = ref.read(serverApiProvider);
      // Tried as it would be saved.
      if (widget.source.fields.isNotEmpty) {
        await api.updateSource(widget.source.key, settings: _changes);
        _touched.clear();
        ref.invalidate(sourcesProvider);
      }
      final result = await api.checkSource(widget.source.key);
      if (mounted) {
        setState(() {
          _checked = result.message;
          _checkedOk = result.ok;
        });
      }
    } on ServerException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = widget.source;
    final problem = _problem;
    final checked = _checked;
    return AlertDialog(
      title: Text(source.name),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(source.about, style: theme.textTheme.bodyMedium),
              for (final field in source.fields) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _fields[field.key],
                  obscureText: field.secret,
                  autocorrect: false,
                  keyboardType: field.kind == SourceFieldKind.minutes
                      ? TextInputType.number
                      : TextInputType.text,
                  onChanged: (_) => _touched.add(field.key),
                  decoration: InputDecoration(
                    labelText: field.required
                        ? field.label
                        : '${field.label} (optional)',
                    helperText: field.secret && field.isSet
                        ? 'Set. Type a new one to replace it.'
                        : field.help,
                    helperMaxLines: 3,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
              if (checked != null) ...[
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      (_checkedOk ?? false)
                          ? Icons.check_circle
                          : Icons.error_outline,
                      color: (_checkedOk ?? false)
                          ? theme.colorScheme.primary
                          : theme.colorScheme.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(checked)),
                  ],
                ),
              ],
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
          onPressed: _busy ? null : _check,
          child: const Text('Check'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        if (source.fields.isNotEmpty)
          FilledButton(
            onPressed: _busy ? null : _save,
            child: const Text('Save'),
          ),
      ],
    );
  }
}
