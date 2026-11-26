import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/theme/tokens.dart';

/// The address share links are made with, changed where it is shown. For
/// administrators.
class PublicAddressCard extends ConsumerWidget {
  const PublicAddressCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final address = ref.watch(adminPublicAddressProvider);
    return SettingsGroup(
      title: 'Public address',
      description:
          'Where people outside reach this server. Share links are made '
          'with it.',
      children: cardContent(
        context,
        address,
        rows: 1,
        onRetry: () => ref.invalidate(adminPublicAddressProvider),
        data: (address) => [_AddressField(address: address)],
      ),
    );
  }
}

class _AddressField extends ConsumerStatefulWidget {
  const _AddressField({required this.address});

  final PublicAddress address;

  @override
  ConsumerState<_AddressField> createState() => _AddressFieldState();
}

class _AddressFieldState extends ConsumerState<_AddressField> {
  // What was set here, never what MODULO_PUBLIC_URL says.
  late final _field = TextEditingController(text: widget.address.value ?? '');
  bool _busy = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    _field.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  bool get _changed => _field.text.trim() != (widget.address.value ?? '');

  Future<void> _save() async {
    if (_busy || !_changed) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    final text = _field.text.trim();
    try {
      final saved = await ref
          .read(serverApiProvider)
          .setPublicAddress(text.isEmpty ? null : text);
      _field.text = saved.value ?? '';
      ref.invalidate(adminPublicAddressProvider);
    } on ServerException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final environment = widget.address.environment;
    final problem = _problem;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.lg,
        Space.sm,
        Space.sm,
        Space.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              controller: _field,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _save(),
              decoration: InputDecoration(
                isDense: true,
                hintText: environment ?? 'https://music.example.org',
                helperText: problem == null
                    ? environment == null
                          ? 'Empty, links use the address this app reaches '
                                'the server at.'
                          : 'Empty, links use MODULO_PUBLIC_URL.'
                    : null,
                errorText: problem,
                helperMaxLines: 2,
                errorMaxLines: 3,
              ),
            ),
          ),
          const SizedBox(width: Space.sm),
          // Only while there is something to save.
          if (_changed)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: FilledButton(
                onPressed: _busy ? null : _save,
                child: Text('Save', style: theme.textTheme.labelLarge),
              ),
            ),
        ],
      ),
    );
  }
}
