import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/features/settings/password_dialog.dart';
import 'package:modulo/features/settings/sources_section.dart';
import 'package:modulo/features/settings/users_section.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/playback/loudness.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(sessionProvider).value?.user;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageTopBar(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Semantics(
                  header: true,
                  child: Text(
                    'Settings',
                    style: theme.textTheme.headlineMedium,
                  ),
                ),
              ),
              const _AccountTile(),
              const _ServerTile(),
              const _DownloadsTile(),
              const _LevelingTile(),
              if (user != null && user.isAdmin) ...[
                const Divider(),
                const UsersSection(),
                const Divider(),
                const SourcesSection(),
              ],
              const Divider(),
              ListTile(
                leading: const Icon(Icons.memory),
                title: const Text('Core version'),
                subtitle: Text(ref.watch(coreVersionProvider)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AccountTile extends ConsumerWidget {
  const _AccountTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(sessionProvider).value?.user;
    if (user == null) return const SizedBox.shrink();
    final online = ref.watch(onlineProvider);
    return Column(
      children: [
        ListTile(
          leading: const Icon(Icons.account_circle),
          title: Text(user.username),
          subtitle: Text(user.isAdmin ? 'Administrator' : 'Signed in'),
          trailing: OutlinedButton(
            onPressed: () async {
              // Stop the music first: it belongs to the account being left.
              await ref.read(playbackProvider.notifier).stop();
              await ref.read(sessionProvider.notifier).signOut();
            },
            child: const Text('Sign out'),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.password),
          title: const Text('Change password'),
          subtitle: online ? null : const Text('Needs the server'),
          enabled: online,
          onTap: () => showChangePasswordDialog(context),
        ),
      ],
    );
  }
}

/// How much audio is saved on this device, with a way to free the space.
class _DownloadsTile extends ConsumerWidget {
  const _DownloadsTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(
      downloadsProvider.select((downloads) => downloads.saved.length),
    );
    return ListTile(
      leading: const Icon(Icons.download_done),
      title: const Text('Saved on this device'),
      subtitle: Text(switch (count) {
        0 => 'Nothing yet. Download an album to play it without the server.',
        1 => '1 track',
        _ => '$count tracks',
      }),
      trailing: count == 0
          ? null
          : TextButton(
              onPressed: () => ref.read(downloadsProvider.notifier).removeAll(),
              child: const Text('Remove all'),
            ),
    );
  }
}

/// Whether tracks are played at an even loudness, and which.
class _LevelingTile extends ConsumerWidget {
  const _LevelingTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final leveling = ref.watch(levelingProvider);
    final setting = ref.read(levelingProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.graphic_eq),
          title: const Text('Even out volume'),
          subtitle: const Text(
            'Plays every track at about the same loudness, '
            'whatever album or source it comes from.',
          ),
          value: leveling.enabled,
          onChanged: setting.setEnabled,
        ),
        if (leveling.enabled)
          Padding(
            padding: const EdgeInsets.fromLTRB(72, 0, 16, 12),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: SegmentedButton<LevelingTarget>(
                segments: const [
                  ButtonSegment(
                    value: LevelingTarget.quieter,
                    label: Text('Quieter'),
                  ),
                  ButtonSegment(
                    value: LevelingTarget.standard,
                    label: Text('Standard'),
                  ),
                  ButtonSegment(
                    value: LevelingTarget.louder,
                    label: Text('Louder'),
                  ),
                ],
                selected: {leveling.target},
                showSelectedIcon: false,
                onSelectionChanged: (selected) =>
                    setting.setTarget(selected.single),
              ),
            ),
          ),
      ],
    );
  }
}

/// Which server the app is signed in to. Changing it means signing out.
class _ServerTile extends ConsumerWidget {
  const _ServerTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final address = ref.watch(serverUrlProvider).toString();
    final retry = IconButton(
      tooltip: 'Check again',
      icon: const Icon(Icons.refresh),
      onPressed: () => ref.invalidate(serverHealthProvider),
    );
    return ref
        .watch(serverHealthProvider)
        .when(
          loading: () => ListTile(
            leading: const SmallSpinner(size: 24),
            title: Text(address),
            subtitle: const Text('Checking the server'),
          ),
          error: (error, _) => ListTile(
            leading: Icon(Icons.error_outline, color: theme.colorScheme.error),
            title: Text(address),
            subtitle: Text('Not connected. $error'),
            trailing: retry,
          ),
          data: (health) => ListTile(
            leading: Icon(Icons.dns, color: theme.colorScheme.primary),
            title: Text(address),
            subtitle: Text('Connected, server version ${health.serverVersion}'),
            trailing: retry,
          ),
        );
  }
}
