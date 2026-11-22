import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/admin_format.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/server/admin_models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// The catalog, the scan of the music folder, and how far measuring the
/// audio has got.
class LibraryCard extends ConsumerStatefulWidget {
  const LibraryCard({super.key});

  @override
  ConsumerState<LibraryCard> createState() => _LibraryCardState();
}

class _LibraryCardState extends ConsumerState<LibraryCard> {
  bool _starting = false;

  Future<void> _scan() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _starting = true);
    try {
      await ref.read(serverApiProvider).startScan();
    } on ServerException catch (error) {
      messenger?.showSnackBar(SnackBar(content: Text(error.message)));
    }
    if (!mounted) return;
    setState(() => _starting = false);
    ref.invalidate(adminStatusProvider);
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(adminStatusProvider);
    final scan = status.value?.scan;
    return SettingsGroup(
      title: 'Library',
      trailing: scan == null
          ? null
          : TextButton.icon(
              icon: const Icon(Icons.manage_search),
              label: const Text('Scan now'),
              onPressed: _starting || scan.running ? null : _scan,
            ),
      children: cardContent(
        context,
        status,
        onRetry: () => ref.invalidate(adminStatusProvider),
        data: (status) => [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.lg,
              Space.md,
              Space.lg,
              Space.sm,
            ),
            child: Wrap(
              spacing: Space.xxl,
              runSpacing: Space.md,
              children: [
                StatTile(label: 'Albums', value: formatCount(status.albums)),
                StatTile(label: 'Songs', value: formatCount(status.tracks)),
                StatTile(
                  label: 'With audio',
                  value: formatCount(status.tracksWithAudio),
                ),
              ],
            ),
          ),
          _ScanTile(scan: status.scan),
          if (status.scan?.last case final last? when last.failed > 0)
            ListTile(
              leading: Icon(
                Icons.error_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text('${countOf(last.failed, 'file')} could not be read'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showDialog<void>(
                context: context,
                builder: (_) => _UnreadableDialog(report: last),
              ),
            ),
          _MeasuringMeter(label: 'Loudness', measuring: status.loudness),
          _MeasuringMeter(label: 'Levels', measuring: status.levels),
        ],
      ),
    );
  }
}

class _ScanTile extends StatelessWidget {
  const _ScanTile({required this.scan});

  final ScanState? scan;

  @override
  Widget build(BuildContext context) {
    final scan = this.scan;
    final last = scan?.last;
    final String words;
    if (scan == null) {
      words = 'None set up (MODULO_MUSIC_DIR)';
    } else if (scan.running) {
      words = 'Being scanned now';
    } else if (scan.error != null) {
      words = 'The last scan stopped early';
    } else if (last == null) {
      words = 'Not scanned since the server started';
    } else {
      final at = last.finishedAt;
      words = [
        at == null ? 'Scanned' : 'Scanned ${formatAgo(at, DateTime.now())}',
        countOf(last.files, 'file'),
        if (last.added > 0) '${formatCount(last.added)} new',
        if (last.removed > 0) '${formatCount(last.removed)} gone',
      ].join(' · ');
    }
    return ListTile(
      leading: const Icon(Icons.folder_outlined),
      title: const Text('Music folder'),
      subtitle: Text(words),
    );
  }
}

class _MeasuringMeter extends StatelessWidget {
  const _MeasuringMeter({required this.label, required this.measuring});

  final String label;
  final Measuring measuring;

  @override
  Widget build(BuildContext context) {
    final total = measuring.total;
    final notes = [
      if (measuring.waiting > 0) '${formatCount(measuring.waiting)} waiting',
      if (measuring.failed > 0)
        '${formatCount(measuring.failed)} could not be measured',
    ];
    return Meter(
      label: label,
      figure: total == 0
          ? 'Nothing to measure'
          : '${formatCount(measuring.done)} of ${formatCount(total)} done',
      value: total == 0 ? 0 : measuring.done / total,
      detail: notes.isEmpty ? null : notes.join(' · '),
    );
  }
}

class _UnreadableDialog extends StatelessWidget {
  const _UnreadableDialog({required this.report});

  final ScanReport report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: ModuloColors.of(context).textSecondary,
    );
    final shown = report.failures.length;
    return AlertDialog(
      title: const Text('Files that could not be read'),
      scrollable: true,
      content: SizedBox(
        width: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final file in report.failures) ...[
              Text(file.path, style: theme.textTheme.bodyMedium),
              Text(file.error, style: secondary),
              const SizedBox(height: Space.md),
            ],
            if (shown < report.failed)
              Text(
                'And ${formatCount(report.failed - shown)} more.',
                style: secondary,
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
