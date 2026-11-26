import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/admin/sources_section.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// Where the server asks for metadata, pictures and lyrics: which services
/// are on, and where each answers, as at a mirror of your own. For
/// administrators.
class MetadataSection extends ConsumerWidget {
  const MetadataSection({super.key});

  Future<void> _switch(
    BuildContext context,
    WidgetRef ref,
    MetadataService service,
    bool enabled,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await ref
          .read(serverApiProvider)
          .updateMetadataService(service.key, enabled: enabled);
    } on ServerException catch (error) {
      messenger?.showSnackBar(SnackBar(content: Text(error.message)));
    }
    if (context.mounted) ref.invalidate(metadataServicesProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsGroup(
      title: 'Where metadata comes from',
      description: 'Tap one to point it at a mirror of your own.',
      children: cardContent(
        context,
        ref.watch(metadataServicesProvider),
        rows: 6,
        onRetry: () => ref.invalidate(metadataServicesProvider),
        data: (services) => [
          for (final service in services)
            _ServiceTile(
              service: service,
              onEnabled: (enabled) => _switch(context, ref, service, enabled),
            ),
        ],
      ),
    );
  }
}

class _ServiceTile extends StatelessWidget {
  const _ServiceTile({required this.service, required this.onEnabled});

  final MetadataService service;
  final ValueChanged<bool> onEnabled;

  @override
  Widget build(BuildContext context) {
    final where = switch (service.address) {
      final address? => placeOf(address),
      null => null,
    };
    return ListTile(
      title: Text(service.name),
      subtitle: Text(
        where == null ? service.purpose : '${service.purpose} · $where',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () => showDialog<void>(
        context: context,
        builder: (_) => SourceSettingsDialog(
          name: service.name,
          about: service.about,
          fields: service.fields,
          save: (api, changes) =>
              api.updateMetadataService(service.key, settings: changes),
          check: (api) => api.checkMetadataService(service.key),
          refresh: metadataServicesProvider,
        ),
      ),
      // MusicBrainz is the catalog, and is always asked.
      trailing: service.optional
          ? Switch(value: service.enabled, onChanged: onEnabled)
          : null,
    );
  }
}

/// An address as briefly as it can be told apart: its host, and its port
/// and path where it has them, as "musicbrainz.org" or "mb.lan:5000".
String placeOf(String address) {
  final uri = Uri.tryParse(address);
  if (uri == null || uri.host.isEmpty) return address;
  final path = uri.path.replaceAll(RegExp(r'/+$'), '');
  return [uri.host, if (uri.hasPort) ':${uri.port}', path].join();
}
