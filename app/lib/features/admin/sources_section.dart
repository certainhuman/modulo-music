import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/skeleton.dart';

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
    if (context.mounted) ref.invalidate(sourcesProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final sources = ref.watch(sourcesProvider);
    return SettingsGroup(
      title: 'Audio sources',
      description: 'Tried in this order. Drag to reorder.',
      children: [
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
          AsyncError(error: ServerUnreachableException()) =>
            const NeedsServerTile(),
          AsyncError(:final error) => ListTile(
            leading: Icon(Icons.error_outline, color: theme.colorScheme.error),
            title: Text('$error'),
            trailing: IconButton(
              tooltip: 'Try again',
              icon: const Icon(Icons.refresh),
              onPressed: () => ref.invalidate(sourcesProvider),
            ),
          ),
          _ => const SkeletonRows(count: 3, trailing: false),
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
      leading: DragHandle(index: index),
      title: Text(source.name),
      subtitle: Text(
        source.available ? kind : '$kind. Unavailable: $reason',
        style: source.available
            ? null
            : TextStyle(color: theme.colorScheme.error),
      ),
      onTap: () => showDialog<void>(
        context: context,
        builder: (_) => SourceSettingsDialog(
          name: source.name,
          about: source.about,
          fields: source.fields,
          save: (api, changes) =>
              api.updateSource(source.key, settings: changes),
          check: (api) => api.checkSource(source.key),
          refresh: sourcesProvider,
        ),
      ),
      trailing: Switch(value: source.enabled, onChanged: onEnabled),
    );
  }
}

/// A source's settings, and a way to try it: a source of audio, or of
/// metadata.
class SourceSettingsDialog extends ConsumerStatefulWidget {
  const SourceSettingsDialog({
    super.key,
    required this.name,
    required this.about,
    required this.fields,
    required this.save,
    required this.check,
    required this.refresh,
  });

  final String name;
  final String about;
  final List<SourceField> fields;

  /// Saves settings: a string sets one, `null` clears it.
  final Future<void> Function(ServerApi api, Map<String, Object?> changes) save;
  final Future<SourceCheck> Function(ServerApi api) check;

  /// What shows the source, asked again once it changed.
  final ProviderOrFamily refresh;

  @override
  ConsumerState<SourceSettingsDialog> createState() =>
      _SourceSettingsDialogState();
}

class _SourceSettingsDialogState extends ConsumerState<SourceSettingsDialog> {
  late final _fields = {
    for (final field in widget.fields)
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
    for (final field in widget.fields)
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
      await widget.save(ref.read(serverApiProvider), _changes);
      if (!mounted) return;
      ref.invalidate(widget.refresh);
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

  Future<void> _check() async {
    setState(() {
      _busy = true;
      _problem = null;
      _checked = null;
    });
    try {
      final api = ref.read(serverApiProvider);
      // Tried as it would be saved.
      if (widget.fields.isNotEmpty) {
        await widget.save(api, _changes);
        _touched.clear();
        if (!mounted) return;
        ref.invalidate(widget.refresh);
      }
      final result = await widget.check(api);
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
    final problem = _problem;
    final checked = _checked;
    return AlertDialog(
      title: Text(widget.name),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.about, style: theme.textTheme.bodyMedium),
              for (final field in widget.fields) ...[
                const SizedBox(height: 12),
                if (field.kind == SourceFieldKind.choice &&
                    field.choices.isNotEmpty)
                  _ChoiceField(
                    field: field,
                    chosen: _fields[field.key]!.text.trim(),
                    onChanged: (choice) => setState(() {
                      _fields[field.key]!.text = choice ?? '';
                      _touched.add(field.key);
                    }),
                  )
                else
                  TextField(
                    controller: _fields[field.key],
                    obscureText: field.secret,
                    autocorrect: false,
                    keyboardType: switch (field.kind) {
                      SourceFieldKind.minutes ||
                      SourceFieldKind.count => TextInputType.number,
                      SourceFieldKind.url => TextInputType.url,
                      _ => TextInputType.text,
                    },
                    onChanged: (_) => _touched.add(field.key),
                    decoration: InputDecoration(
                      labelText: field.required
                          ? field.label
                          : '${field.label} (optional)',
                      helperText: field.secret && field.isSet
                          ? 'Set. Type a new one to replace it.'
                          : field.help,
                      helperMaxLines: 3,
                      // What is used while it is left empty.
                      hintText: field.fallback,
                      floatingLabelBehavior: field.fallback == null
                          ? null
                          : FloatingLabelBehavior.always,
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
        if (widget.fields.isNotEmpty)
          FilledButton(
            onPressed: _busy ? null : _save,
            child: const Text('Save'),
          ),
      ],
    );
  }
}

/// A setting that is one of a few values. None chosen leaves it to the
/// server's default, which the help says; choosing the chosen one again
/// goes back to that.
class _ChoiceField extends StatelessWidget {
  const _ChoiceField({
    required this.field,
    required this.chosen,
    required this.onChanged,
  });

  final SourceField field;
  final String chosen;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: field.required ? field.label : '${field.label} (optional)',
        helperText: field.help,
        helperMaxLines: 5,
        border: InputBorder.none,
        contentPadding: const EdgeInsets.only(top: 8),
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SegmentedButton<String>(
          segments: [
            for (final choice in field.choices)
              ButtonSegment(value: choice, label: Text(choice)),
          ],
          selected: {if (field.choices.contains(chosen)) chosen},
          emptySelectionAllowed: true,
          showSelectedIcon: false,
          onSelectionChanged: (selected) => onChanged(selected.firstOrNull),
        ),
      ),
    );
  }
}
