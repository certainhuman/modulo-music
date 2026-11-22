import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/admin_format.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/settings/settings_group.dart';

/// How much room what the server keeps takes, and how much is left.
class StorageCard extends ConsumerWidget {
  const StorageCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsGroup(
      title: 'Storage',
      children: cardContent(
        context,
        ref.watch(adminStorageProvider),
        rows: 4,
        onRetry: () => ref.invalidate(adminStorageProvider),
        data: (storage) => [
          if (storage.music case final music?)
            FigureRow(label: 'Music folder', figure: formatBytes(music)),
          FigureRow(
            label: 'Fetched audio',
            figure: formatBytes(storage.fetched),
          ),
          FigureRow(label: 'Pictures', figure: formatBytes(storage.pictures)),
          FigureRow(
            label: 'Songs being streamed',
            figure: formatBytes(storage.streaming),
          ),
          FigureRow(label: 'Database', figure: formatBytes(storage.database)),
          for (final disk in storage.disks)
            Meter(
              label: disk.name,
              figure:
                  '${formatBytes(disk.free)} free of '
                  '${formatBytes(disk.total)}',
              value: disk.total == 0 ? 0 : 1 - disk.free / disk.total,
              danger: disk.low,
              detail: disk.low ? 'Nearly full' : null,
            ),
        ],
      ),
    );
  }
}
