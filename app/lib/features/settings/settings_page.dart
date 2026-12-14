import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/sign_out.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/devices/device_name_tile.dart';
import 'package:modulo/features/admin/admin_format.dart' show formatBytes;
import 'package:modulo/features/imports/imports.dart';
import 'package:modulo/features/imports/imports_page.dart';
import 'package:modulo/features/settings/password_dialog.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/download_limit.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/favorite_downloads.dart';
import 'package:modulo/offline/offline_owner.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/offline/wifi_only.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/loudness.dart';
import 'package:modulo/playback/stream_quality.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/visualizer.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/account_picture.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/silences.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(sessionProvider).value?.user;
    final theme = Theme.of(context);
    final keyboard = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageTopBar(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: Space.xxl),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Space.lg + Space.xs,
                          0,
                          Space.lg,
                          0,
                        ),
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Settings',
                            style: theme.textTheme.headlineMedium,
                          ),
                        ),
                      ),
                      const _AccountGroup(),
                      SettingsGroup(
                        title: 'Server',
                        children: [
                          const _ServerTile(),
                          if (user?.isAdmin ?? false)
                            const _AdministrationTile(),
                        ],
                      ),
                      SettingsGroup(
                        title: 'Playback',
                        children: [
                          const _LevelingTile(),
                          const _StreamQualityTile(),
                          const _AutoplayTile(),
                          const _SkipSilencesTile(),
                          const _VisualizerTile(),
                          if (!keyboard) const _SeekLyricsTile(),
                        ],
                      ),
                      if (ref.watch(downloadsAvailableProvider))
                        SettingsGroup(
                          title: 'On this device',
                          children: [
                            const _DownloadsTile(),
                            const _DownloadLimitTile(),
                            const _KeptSongsTile(),
                            const _FavoritesTile(),
                            if (ref.watch(wifiOnlyAvailableProvider))
                              const _WiFiOnlyTile(),
                          ],
                        ),
                      if (keyboard) const _KeyboardGroup(),
                      if (ref.watch(coreVersionProvider) case final core?)
                        SettingsGroup(
                          title: 'About',
                          children: [
                            ListTile(
                              leading: const Icon(Icons.memory),
                              title: const Text('Core version'),
                              subtitle: Text(core),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Who is signed in, and what they can do about it.
class _AccountGroup extends ConsumerWidget {
  const _AccountGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(sessionProvider).value?.user;
    if (user == null) return const SizedBox.shrink();
    return SettingsGroup(
      title: 'Account',
      children: [
        const _AccountTile(),
        // Where the server can: an older one cannot.
        if (ref.watch(canImportProvider)) const _ImportTile(),
        // What the account's other devices call this one.
        const DeviceNameTile(),
      ],
    );
  }
}

/// The way to Import, which brings in playlists, likes and history from
/// another service's export.
class _ImportTile extends ConsumerWidget {
  const _ImportTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    return ListTile(
      leading: const Icon(Icons.move_to_inbox_outlined),
      title: const Text('Import'),
      subtitle: Text(
        online
            ? 'Spotify, Apple Music or YouTube Music'
            : 'Unavailable offline',
      ),
      trailing: const Icon(Icons.chevron_right),
      enabled: online,
      onTap: () => openImports(ref),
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
    final name = user.username;
    return Column(
      children: [
        ListTile(
          leading: AccountPicture(user.id, size: 36),
          title: Text(name),
          subtitle: Text(user.isAdmin ? 'Administrator' : 'Signed in'),
          trailing: OutlinedButton(
            onPressed: () => signOutHere(context, ref),
            child: const Text('Sign out'),
          ),
        ),
        const Divider(indent: Space.lg, endIndent: Space.lg),
        ListTile(
          leading: const Icon(Icons.password),
          title: const Text('Change password'),
          subtitle: online ? null : const Text('Unavailable offline'),
          enabled: online,
          onTap: () => showChangePasswordDialog(context),
        ),
      ],
    );
  }
}

/// How much audio is downloaded to this device and how much room it takes
/// up, how much more is on the way or waits, for Wi-Fi, for room or for the
/// server, and how long it stays, with a way to free the space. Freed
/// offline, it can be undone for a moment, by the same button.
class _DownloadsTile extends ConsumerWidget {
  const _DownloadsTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (count, coming, wifi, size, full, removing) = ref.watch(
      downloadsProvider.select(
        (downloads) => (
          downloads.saved.length,
          downloads.waiting.length + (downloads.active == null ? 0 : 1),
          downloads.waitingForWiFi,
          downloads.size,
          downloads.full,
          downloads.removing.contains(Downloads.everything),
        ),
      ),
    );
    final offline = !ref.watch(onlineProvider);
    final limit = ref.watch(downloadLimitProvider);
    final taken = switch (size) {
      null => '',
      final size when limit != null => ', ${formatBytes(size)} of $limit GB',
      final size => ', ${formatBytes(size)}',
    };
    final saved = switch (count) {
      0 => 'Nothing yet',
      1 => '1 track$taken',
      _ => '$count tracks$taken',
    };
    final how = full
        ? 'waiting for space'
        : wifi
        ? 'waiting for Wi-Fi'
        : offline
        ? 'paused while offline'
        : 'on the way';
    final more = switch (coming) {
      0 => '',
      _ when count == 0 => ', $coming $how',
      _ => ', $coming more $how',
    };
    return ListTile(
      leading: const Icon(Icons.download_done),
      title: const Text('Downloads'),
      subtitle: Text(
        count == 0 && coming == 0
            ? 'None yet. Download an album to play it offline.'
            : '$saved$more. Kept ${keptAfterSigningOut.inDays} days after you '
                  'sign out.',
      ),
      trailing: count == 0
          ? null
          : removing
          ? TextButton(
              onPressed: () => ref
                  .read(downloadsProvider.notifier)
                  .undoRemoval(Downloads.everything),
              child: const Text('Undo'),
            )
          : TextButton(
              onPressed: () => ref
                  .read(downloadsProvider.notifier)
                  .removeUndoably(Downloads.everything),
              child: const Text('Remove all'),
            ),
    );
  }
}

/// The most downloads may take up here, if anything: past it, new ones
/// wait.
class _DownloadLimitTile extends ConsumerWidget {
  const _DownloadLimitTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final limit = ref.watch(downloadLimitProvider);
    final setting = ref.read(downloadLimitProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ListTile(
          leading: Icon(Icons.sd_storage_outlined),
          title: Text('Download limit'),
          subtitle: Text('New downloads wait at the limit.'),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(56, 0, Space.lg, Space.md),
          child: Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final choice in [null, ...DownloadLimit.choices])
                ChoiceChip(
                  label: Text(choice == null ? 'Off' : '$choice GB'),
                  selected: limit == choice,
                  onSelected: (_) => setting.set(choice),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// How much room the songs kept to play next, and played lately, may take
/// up here, if any: see [SongCache].
class _KeptSongsTile extends ConsumerWidget {
  const _KeptSongsTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final limit = ref.watch(songCacheLimitProvider);
    final setting = ref.read(songCacheLimitProvider.notifier);
    final size = ref.watch(songCacheProvider.select((cache) => cache.size));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.queue_music),
          title: const Text('Keep upcoming songs'),
          subtitle: Text(
            limit == 0
                ? 'Off: only downloads play without signal.'
                : 'The next few songs and recent ones, to play without '
                      'signal.${size == 0 ? '' : ' ${formatBytes(size)} now.'}',
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(56, 0, Space.lg, Space.md),
          child: Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final choice in SongCacheLimit.choices)
                ChoiceChip(
                  label: Text(choice == 0 ? 'Off' : '$choice GB'),
                  selected: limit == choice,
                  onSelected: (_) => setting.set(choice),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Whether every favorite is downloaded to this device as well.
class _FavoritesTile extends ConsumerWidget {
  const _FavoritesTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SwitchListTile(
    secondary: const Icon(Icons.favorite_border),
    title: const Text('Download favorites'),
    subtitle: const Text(
      'Songs you favorite download here too. Turning this off removes them, '
      'except songs on downloaded albums.',
    ),
    value: ref.watch(downloadFavoritesProvider),
    onChanged: ref.read(downloadFavoritesProvider.notifier).set,
  );
}

/// Whether downloads wait for Wi-Fi rather than use mobile data.
class _WiFiOnlyTile extends ConsumerWidget {
  const _WiFiOnlyTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SwitchListTile(
    secondary: const Icon(Icons.wifi),
    title: const Text('Download only on Wi-Fi'),
    subtitle: const Text(
      'Downloads wait for Wi-Fi. Streaming works on any network.',
    ),
    value: ref.watch(downloadOnlyOnWiFiProvider),
    onChanged: ref.read(downloadOnlyOnWiFiProvider.notifier).set,
  );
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
          subtitle: const Text('Plays every track at about the same loudness.'),
          value: leveling.enabled,
          onChanged: setting.setEnabled,
        ),
        if (leveling.enabled)
          Padding(
            padding: const EdgeInsets.fromLTRB(56, 0, Space.lg, Space.md),
            child: Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                for (final (target, label) in const [
                  (LevelingTarget.quieter, 'Quieter'),
                  (LevelingTarget.standard, 'Standard'),
                  (LevelingTarget.louder, 'Louder'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: leveling.target == target,
                    onSelected: (_) => setting.setTarget(target),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// How good the audio streamed from the server is: chosen by the
/// connection, as it is, or at fewer kbps.
class _StreamQualityTile extends ConsumerWidget {
  const _StreamQualityTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final quality = ref.watch(streamQualityProvider);
    final setting = ref.read(streamQualityProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.network_check),
          title: const Text('Streaming quality'),
          subtitle: Text(switch (quality) {
            StreamQuality.auto => 'Lower on slow connections.',
            StreamQuality.original => 'As stored on the server.',
            StreamQuality.high => 'Up to 192 kbps.',
            StreamQuality.low => 'Up to 96 kbps.',
          }),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(56, 0, Space.lg, Space.md),
          child: Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final (value, label) in const [
                (StreamQuality.auto, 'Auto'),
                (StreamQuality.original, 'Original'),
                (StreamQuality.high, 'High'),
                (StreamQuality.low, 'Low'),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: quality == value,
                  onSelected: (_) => setting.set(value),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Whether songs like what just played follow once the queue is done.
class _AutoplayTile extends ConsumerWidget {
  const _AutoplayTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SwitchListTile(
    secondary: const Icon(Icons.all_inclusive),
    title: const Text('Autoplay'),
    subtitle: const Text('Plays similar songs when the queue ends.'),
    value: ref.watch(autoplayProvider),
    onChanged: ref.read(autoplayProvider.notifier).set,
  );
}

/// Whether a long silence at the start or the end of a song is skipped.
class _SkipSilencesTile extends ConsumerWidget {
  const _SkipSilencesTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SwitchListTile(
    secondary: const Icon(Icons.fast_forward),
    title: const Text('Skip silences'),
    subtitle: const Text(
      'Jumps over 3 seconds or more of silence at the start or end of a '
      'song.',
    ),
    value: ref.watch(skipSilencesProvider),
    onChanged: ref.read(skipSilencesProvider.notifier).set,
  );
}

/// Whether something moves with the music behind the players, and which
/// look it has.
class _VisualizerTile extends ConsumerWidget {
  const _VisualizerTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(visualizerProvider);
    final look = ref.watch(visualizerLookProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.graphic_eq),
          title: const Text('Visualizer'),
          subtitle: const Text(
            'Moves with the music in the players. Off when reduced motion '
            'is on.',
          ),
          value: on,
          onChanged: ref.read(visualizerProvider.notifier).set,
        ),
        if (on)
          Padding(
            padding: const EdgeInsets.fromLTRB(56, 0, Space.lg, Space.md),
            child: Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                for (final value in VisualizerLook.values)
                  ChoiceChip(
                    label: Text(value.label),
                    selected: look == value,
                    onSelected: (_) =>
                        ref.read(visualizerLookProvider.notifier).set(value),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Whether, on a phone, the lyrics come into the cover's place while a
/// finger drags the seek bar.
class _SeekLyricsTile extends ConsumerWidget {
  const _SeekLyricsTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SwitchListTile(
    secondary: const Icon(Icons.lyrics_outlined),
    title: const Text('Lyrics while seeking'),
    subtitle: const Text(
      "Dragging the seek bar shows the lyrics there in the cover's place.",
    ),
    value: ref.watch(seekLyricsProvider),
    onChanged: ref.read(seekLyricsProvider.notifier).set,
  );
}

/// Which server the app is signed in to. Changing it means signing out.
class _ServerTile extends ConsumerWidget {
  const _ServerTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final address = ref.watch(serverUrlProvider).toString();
    // What the server said when last asked may be out of date once the app
    // has lost it, or found it again.
    ref.listen(onlineProvider, (was, online) {
      if (was != online) ref.invalidate(serverHealthProvider);
    });
    if (!ref.watch(onlineProvider)) {
      return ListTile(
        leading: Icon(Icons.cloud_off, color: theme.colorScheme.error),
        title: Text(address),
        subtitle: const Text("Not connected. It can't be reached just now."),
        trailing: IconButton(
          tooltip: 'Check again',
          icon: const Icon(Icons.refresh),
          onPressed: () =>
              ref.read(connectionMonitorProvider).checkNow(manual: true),
        ),
      );
    }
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
            subtitle: const Text('Connecting…'),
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
            subtitle: Text('Connected · version ${health.serverVersion}'),
            trailing: retry,
          ),
        );
  }
}

/// The way to Administration, where the server's accounts and sources
/// are, for administrators.
class _AdministrationTile extends ConsumerWidget {
  const _AdministrationTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListTile(
    leading: const Icon(Icons.admin_panel_settings_outlined),
    title: const Text('Administration'),
    subtitle: const Text('Accounts, sources and server status'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => openPlace(ref, const AdminPlace()),
  );
}

/// The keys that work anywhere in the app, on a computer.
class _KeyboardGroup extends ConsumerWidget {
  const _KeyboardGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Only where the window can cover the whole screen.
    final wholeScreen = ref.watch(
      windowAtStartProvider.select((window) => window?.canFullscreen ?? false),
    );
    final apple = switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.iOS => true,
      _ => false,
    };
    final command = apple ? '⌘' : 'Ctrl';
    return SettingsGroup(
      title: 'Keyboard shortcuts',
      children: [
        for (final (what, keys) in [
          (
            'Play or pause',
            [
              ['Space'],
            ],
          ),
          (
            'Search',
            [
              [command, 'K'],
            ],
          ),
          (
            'Back',
            [
              [if (apple) '⌘' else 'Alt', if (apple) '[' else '←'],
            ],
          ),
          (
            'Previous or next song',
            [
              [command, '←'],
              [command, '→'],
            ],
          ),
          (
            'Close the player',
            [
              ['Esc'],
            ],
          ),
          // In the full player, in a window.
          if (wholeScreen)
            (
              'In the player: the whole screen',
              [
                ['F11'],
              ],
            ),
          (
            'In the player: lyrics, up next, devices',
            [
              ['L'],
              ['Q'],
              ['D'],
            ],
          ),
          (
            'In the player: 5 seconds back or on',
            [
              ['←'],
              ['→'],
            ],
          ),
          (
            'In the player: quieter or louder',
            [
              ['↓'],
              ['↑'],
            ],
          ),
        ])
          ListTile(dense: true, title: Text(what), trailing: _Keys(keys)),
      ],
    );
  }
}

/// Key caps: each combination's keys side by side, combinations apart.
class _Keys extends StatelessWidget {
  const _Keys(this.combinations);

  final List<List<String>> combinations;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    Widget cap(String key) => Container(
      constraints: const BoxConstraints(minWidth: 28),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: colors.selected,
        borderRadius: BorderRadius.circular(Radii.cover),
        border: Border(bottom: BorderSide(color: colors.canvas, width: 2)),
      ),
      child: Text(
        key,
        textAlign: TextAlign.center,
        style: theme.textTheme.labelMedium,
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, keys) in combinations.indexed) ...[
          if (index > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.sm),
              child: Text(
                'or',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
          for (final (at, key) in keys.indexed) ...[
            if (at > 0) const SizedBox(width: Space.xs),
            cap(key),
          ],
        ],
      ],
    );
  }
}
