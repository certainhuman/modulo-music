import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/admin_format.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/server/admin_models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// The server itself: its version, the programs it runs, and how it gets
/// on with YouTube Music.
class ServerCard extends ConsumerStatefulWidget {
  const ServerCard({super.key});

  @override
  ConsumerState<ServerCard> createState() => _ServerCardState();
}

class _ServerCardState extends ConsumerState<ServerCard> {
  bool _checking = false;

  Future<void> _check() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _checking = true);
    try {
      await ref.read(serverApiProvider).adminTools(refresh: true);
    } on ServerException catch (error) {
      messenger?.showSnackBar(SnackBar(content: Text(error.message)));
    }
    if (!mounted) return;
    setState(() => _checking = false);
    ref
      ..invalidate(adminToolsProvider)
      ..invalidate(adminStatusProvider);
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(adminStatusProvider);
    final tools = ref.watch(adminToolsProvider);
    return SettingsGroup(
      title: 'Server',
      trailing: TextButton.icon(
        icon: const Icon(Icons.refresh),
        label: Text(_checking ? 'Checking' : 'Check again'),
        onPressed: _checking ? null : _check,
      ),
      children: cardContent(
        context,
        status,
        rows: 4,
        onRetry: () => ref.invalidate(adminStatusProvider),
        data: (status) => [
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text('Modulo ${status.serverVersion}'),
            subtitle: Text(
              'Running for ${formatSpan(status.uptime)} · '
              'core ${status.coreVersion}',
            ),
          ),
          ...cardContent(
            context,
            tools,
            rows: 2,
            onRetry: () => ref.invalidate(adminToolsProvider),
            data: (tools) => [
              _ToolTile(
                name: 'yt-dlp',
                variable: 'MODULO_YTDLP',
                tool: tools.ytdlp,
                needed: status.youtubeEnabled,
              ),
              _ToolTile(
                name: 'ffmpeg',
                variable: 'MODULO_FFMPEG',
                tool: tools.ffmpeg,
                needed: true,
              ),
            ],
          ),
          // The two rest each on their own, so each is said.
          _DirectTile(
            title: 'YouTube Music for streams',
            direct: status.youtubeEnabled ? status.streams : null,
            otherwise: status.youtubeEnabled
                ? 'Not asked directly'
                : 'Turned off as a source of audio',
          ),
          _DirectTile(
            title: 'YouTube Music for searches',
            direct: status.searches,
            otherwise: 'Not searched',
          ),
        ],
      ),
    );
  }
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({
    required this.name,
    required this.variable,
    required this.tool,
    required this.needed,
  });

  final String name;

  /// The environment variable that says where it is.
  final String variable;
  final ServerTool tool;

  /// Whether going without it is wrong, as things are set up.
  final bool needed;

  @override
  Widget build(BuildContext context) {
    final ready = tool.state == ToolState.ready;
    final wrong = needed && !ready;
    final danger = Theme.of(context).colorScheme.error;
    return ListTile(
      leading: Icon(
        ready
            ? Icons.check_circle_outline
            : wrong
            ? Icons.error_outline
            : Icons.remove_circle_outline,
        color: wrong ? danger : null,
      ),
      title: Text(name),
      subtitle: Text(switch (tool.state) {
        ToolState.ready => 'Version ${tool.version ?? 'unknown'}',
        ToolState.notSet => 'Not set up ($variable)',
        ToolState.notFound => 'Not where $variable says it is',
        ToolState.failed => 'There, but it will not run',
      }),
    );
  }
}

class _DirectTile extends StatelessWidget {
  const _DirectTile({
    required this.title,
    required this.direct,
    required this.otherwise,
  });

  final String title;
  final DirectStatus? direct;

  /// What to say where it is not asked directly.
  final String otherwise;

  @override
  Widget build(BuildContext context) {
    final direct = this.direct;
    final (icon, words) = switch (direct?.state) {
      null => (Icons.remove_circle_outline, otherwise),
      DirectState.answering => (Icons.check_circle_outline, 'Working'),
      DirectState.untried => (Icons.schedule, 'Not asked yet'),
      DirectState.unreachable => (
        Icons.cloud_off,
        'Could not be reached when last asked',
      ),
      DirectState.refusing => (
        Icons.warning_amber,
        'Refused when last asked. Three times in a row and it rests.',
      ),
      DirectState.resting => (
        Icons.pause_circle_outline,
        'Resting until '
            '${clockTime(context, DateTime.now().add(direct!.restingFor ?? Duration.zero))}',
      ),
    };
    return ListTile(
      leading: Icon(
        icon,
        color: (direct?.resting ?? false)
            ? Theme.of(context).colorScheme.error
            : null,
      ),
      title: Text(title),
      subtitle: Text(words),
    );
  }
}
