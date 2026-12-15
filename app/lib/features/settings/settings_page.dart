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
import 'package:modulo/playback/playback_controller.dart'
    show playingGainProvider;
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

/// The parts of Settings, in the order they come.
enum SettingsSection {
  playback('Playback', Icons.play_circle_outline),
  visualizer('Visualizer', Icons.equalizer),
  device('This device', Icons.devices_outlined),
  account('Account', Icons.person_outline),
  server('Server', Icons.dns_outlined),
  keyboard('Keyboard', Icons.keyboard_outlined);

  const SettingsSection(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// Which part of Settings a wide window shows: the one shown last,
/// remembered between runs, and Playback at first.
class SettingsSectionSetting extends Notifier<SettingsSection> {
  static const _key = 'settings_section';

  @override
  SettingsSection build() {
    final kept = ref.watch(sharedPreferencesProvider).getString(_key);
    return SettingsSection.values.asNameMap()[kept] ?? SettingsSection.playback;
  }

  Future<void> set(SettingsSection section) async {
    state = section;
    await ref.read(sharedPreferencesProvider).setString(_key, section.name);
  }
}

final settingsSectionProvider =
    NotifierProvider<SettingsSectionSetting, SettingsSection>(
      SettingsSectionSetting.new,
    );

/// Settings. Where the page is wide enough, its parts are listed at the left
/// and the one chosen is shown beside them; narrower, as on a phone, all of
/// them follow one another.
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  /// How wide the page must be for its parts to be listed beside it.
  static const sideBySide = 720.0;

  /// The list of parts, where there is one.
  static const sectionsKey = Key('settings sections');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(sessionProvider).value?.user;
    final keyboard = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    final sections = [
      SettingsSection.playback,
      SettingsSection.visualizer,
      SettingsSection.device,
      if (user != null) SettingsSection.account,
      SettingsSection.server,
      if (keyboard) SettingsSection.keyboard,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageTopBar(),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) =>
                constraints.maxWidth >= sideBySide
                ? _Beside(sections: sections, keyboard: keyboard)
                : _OneAfterAnother(sections: sections, keyboard: keyboard),
          ),
        ),
      ],
    );
  }
}

/// What [section] holds.
List<Widget> _settingsOf(
  SettingsSection section,
  WidgetRef ref, {
  required bool keyboard,
}) => switch (section) {
  SettingsSection.playback => [
    const _LevelingTile(),
    const _StreamQualityTile(),
    const _AutoplayTile(),
    const _SkipSilencesTile(),
    if (!keyboard) const _SeekLyricsTile(),
  ],
  SettingsSection.visualizer => const [_VisualizerTiles()],
  SettingsSection.device => [
    if (ref.watch(downloadsAvailableProvider)) ...[
      const _DownloadsTile(),
      const _DownloadLimitTile(),
      const _KeptSongsTile(),
      const _FavoritesTile(),
      if (ref.watch(wifiOnlyAvailableProvider)) const _WiFiOnlyTile(),
    ],
    // What the account's other devices call this one.
    const DeviceNameTile(),
  ],
  SettingsSection.account => [
    const _AccountTile(),
    // Where the server can: an older one cannot.
    if (ref.watch(canImportProvider)) const _ImportTile(),
  ],
  SettingsSection.server => [
    const _ServerTile(),
    if (ref.watch(sessionProvider).value?.user.isAdmin ?? false)
      const _AdministrationTile(),
    if (ref.watch(coreVersionProvider) case final core?)
      ListTile(
        leading: const Icon(Icons.memory),
        title: const Text('Core version'),
        subtitle: Text(core),
      ),
  ],
  SettingsSection.keyboard => const [_Shortcuts()],
};

/// All the parts, one after another, as on a phone.
class _OneAfterAnother extends ConsumerWidget {
  const _OneAfterAnother({required this.sections, required this.keyboard});

  final List<SettingsSection> sections;
  final bool keyboard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.only(bottom: Space.xxl),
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
            child: Text('Settings', style: theme.textTheme.headlineMedium),
          ),
        ),
        for (final section in sections)
          SettingsGroup(
            title: section.label,
            children: _settingsOf(section, ref, keyboard: keyboard),
          ),
      ],
    );
  }
}

/// The parts listed at the left, and the one chosen beside them.
class _Beside extends ConsumerWidget {
  const _Beside({required this.sections, required this.keyboard});

  final List<SettingsSection> sections;
  final bool keyboard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final chosen = ref.watch(settingsSectionProvider);
    final shown = sections.contains(chosen) ? chosen : sections.first;
    return LayoutBuilder(
      builder: (context, constraints) {
        final listWidth = constraints.maxWidth >= 1300 ? 232.0 : 208.0;
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: listWidth,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(
                      Space.lg,
                      0,
                      Space.sm,
                      Space.lg,
                    ),
                    child: Column(
                      key: SettingsPage.sectionsKey,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            Space.md,
                            0,
                            0,
                            Space.lg,
                          ),
                          child: Semantics(
                            header: true,
                            child: Text(
                              'Settings',
                              style: theme.textTheme.headlineMedium,
                            ),
                          ),
                        ),
                        for (final section in sections)
                          _SectionButton(
                            section: section,
                            chosen: section == shown,
                            onTap: () => ref
                                .read(settingsSectionProvider.notifier)
                                .set(section),
                          ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    // Each part from its top.
                    key: ValueKey(shown),
                    padding: const EdgeInsets.fromLTRB(
                      Space.lg,
                      0,
                      Space.xl,
                      Space.xxl,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 40),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Semantics(
                              header: true,
                              child: Text(
                                shown.label,
                                style: theme.textTheme.titleLarge,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: Space.lg),
                        Material(
                          color: colors.raised,
                          borderRadius: BorderRadius.circular(Radii.panel),
                          clipBehavior: Clip.antiAlias,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: Space.xs,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: _settingsOf(
                                shown,
                                ref,
                                keyboard: keyboard,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// One part of Settings in the list at the left: lit while it is shown.
class _SectionButton extends StatelessWidget {
  const _SectionButton({
    required this.section,
    required this.chosen,
    required this.onTap,
  });

  final SettingsSection section;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Semantics(
        selected: chosen,
        button: true,
        child: Material(
          color: chosen
              ? colors.accent.withValues(alpha: 0.14)
              : const Color(0x00000000),
          borderRadius: BorderRadius.circular(Radii.card),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            hoverColor: colors.hover,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.md,
                  vertical: Space.sm,
                ),
                child: Row(
                  children: [
                    Icon(
                      section.icon,
                      size: 20,
                      color: chosen ? colors.accent : colors.textSecondary,
                    ),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: Text(
                        section.label,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: chosen ? null : colors.textSecondary,
                          fontWeight: chosen ? FontWeight.w600 : null,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A setting chosen from a few, as [choices]: what each is called, whether
/// it is the one chosen, and what choosing it does. Beside the words where
/// the row has room for them, as one strip; under them where not, as chips.
/// One that can be turned off has its switch at the end ([on],
/// [onChanged]). Without an [icon] or [subtitle], it belongs to the setting
/// above it.
class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    this.icon,
    required this.title,
    this.subtitle,
    required this.choices,
    this.showChoices = true,
    this.on,
    this.onChanged,
  });

  final IconData? icon;
  final String title;
  final String? subtitle;
  final List<(String, bool, VoidCallback)> choices;

  /// Whether the choices are offered just now: not while it is off.
  final bool showChoices;
  final bool? on;
  final ValueChanged<bool>? onChanged;

  /// Room left for the words beside the choices, at the least.
  static const _words = 170.0;

  @override
  Widget build(BuildContext context) {
    final on = this.on;
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(1);
        final needed =
            Space.lg +
            40 +
            _words * scale +
            Space.lg +
            _Strip.widthOf(context, [
              for (final (label, _, _) in choices) label,
            ]) +
            (on == null ? 0 : Space.md + 52) +
            Space.lg;
        // Measured with every choice, so that it stays where it is as they
        // come and go.
        final beside = constraints.maxWidth >= needed;
        final offered = showChoices
            ? choices
            : const <(String, bool, VoidCallback)>[];
        final subtitle = this.subtitle;
        final words = subtitle == null ? null : Text(subtitle);
        final leading = icon == null ? null : Icon(icon);
        if (beside) {
          return ListTile(
            // One that belongs to the setting above in line with its
            // other parts.
            leading: leading ?? const SizedBox(width: 28),
            dense: icon == null,
            title: Text(title),
            subtitle: words,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (offered.isNotEmpty) _Strip(offered),
                if (on != null) ...[
                  if (offered.isNotEmpty) const SizedBox(width: Space.md),
                  Semantics(
                    label: title,
                    child: Switch(value: on, onChanged: onChanged),
                  ),
                ],
              ],
            ),
          );
        }
        final chips = Padding(
          padding: EdgeInsets.fromLTRB(
            56,
            0,
            Space.lg,
            icon == null && subtitle == null ? 0 : Space.md,
          ),
          child: Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final (label, chosen, choose) in offered)
                ChoiceChip(
                  label: Text(label),
                  selected: chosen,
                  onSelected: (_) => choose(),
                ),
            ],
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (on != null)
              SwitchListTile(
                secondary: leading,
                title: Text(title),
                subtitle: words,
                value: on,
                onChanged: onChanged,
              )
            // A setting that belongs to the one above has its choices alone.
            else if (icon != null || subtitle != null)
              ListTile(leading: leading, title: Text(title), subtitle: words),
            if (offered.isNotEmpty) chips,
          ],
        );
      },
    );
  }
}

/// Choices side by side in one strip, the chosen one lit, as a row of a
/// wide window has them.
class _Strip extends StatelessWidget {
  const _Strip(this.choices);

  final List<(String, bool, VoidCallback)> choices;

  /// Around each choice's words.
  static const _around = 2 * (4 + 8.0);

  static TextStyle _style(BuildContext context) =>
      Theme.of(context).chipTheme.labelStyle ??
      Theme.of(context).textTheme.labelMedium!;

  /// How wide a strip of [labels] is.
  static double widthOf(BuildContext context, List<String> labels) {
    final scaler = MediaQuery.textScalerOf(context);
    var width = 6.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: _style(context)),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout();
      width += painter.width + _around;
      painter.dispose();
    }
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    final chips = ChipTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colors.selected,
        borderRadius: BorderRadius.circular(Radii.pill),
      ),
      child: ChipTheme(
        data: chips.copyWith(
          // Unchosen, the strip shows through.
          color: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? chips.color?.resolve(states)
                : states.contains(WidgetState.hovered)
                ? colors.hover
                : colors.selected,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (label, chosen, choose) in choices)
              ChoiceChip(
                label: Text(label),
                selected: chosen,
                onSelected: (_) => choose(),
                visualDensity: const VisualDensity(vertical: -4),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
          ],
        ),
      ),
    );
  }
}

/// How full something is, from 0 to 1, as a thin bar.
class _Fill extends StatelessWidget {
  const _Fill(this.share);

  final double share;

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(Radii.pill),
      child: SizedBox(
        height: 4,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: colors.selected),
            FractionallySizedBox(
              alignment: AlignmentDirectional.centerStart,
              widthFactor: share.clamp(0.0, 1.0),
              child: ColoredBox(color: colors.accent),
            ),
          ],
        ),
      ),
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
    final most = ref.watch(downloadLimitBytesProvider);
    final room = size != null && most != null && most > 0 ? size / most : null;
    return ListTile(
      leading: const Icon(Icons.download_done),
      title: const Text('Downloads'),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            count == 0 && coming == 0
                ? 'None yet. Download an album to play it offline.'
                : '$saved$more. Kept ${keptAfterSigningOut.inDays} days after '
                      'you sign out.',
          ),
          // How full the limit is.
          if (room != null && count > 0)
            Padding(
              padding: const EdgeInsets.only(top: Space.sm, bottom: 2),
              child: _Fill(room),
            ),
        ],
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
    return _ChoiceTile(
      icon: Icons.sd_storage_outlined,
      title: 'Download limit',
      subtitle: 'New downloads wait at the limit.',
      choices: [
        for (final choice in [null, ...DownloadLimit.choices])
          (
            choice == null ? 'Off' : '$choice GB',
            limit == choice,
            () => setting.set(choice),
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
    return _ChoiceTile(
      icon: Icons.queue_music,
      title: 'Keep upcoming songs',
      subtitle: limit == 0
          ? 'Off: only downloads play without signal.'
          : 'The next few songs and recent ones, to play without signal.'
                '${size == 0 ? '' : ' ${formatBytes(size)} now.'}',
      choices: [
        for (final choice in SongCacheLimit.choices)
          (
            choice == 0 ? 'Off' : '$choice GB',
            limit == choice,
            () => setting.set(choice),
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
      'Favorites download here too. Off removes them, but not downloaded '
      'albums.',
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

/// Whether tracks are played at an even loudness, and which, with the gain
/// the song playing here gets.
class _LevelingTile extends ConsumerWidget {
  const _LevelingTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final leveling = ref.watch(levelingProvider);
    final setting = ref.read(levelingProvider.notifier);
    final gain = ref.watch(playingGainProvider);
    return _ChoiceTile(
      icon: Icons.graphic_eq,
      title: 'Even out volume',
      subtitle: gain == null
          ? 'Every track at about the same loudness.'
          : 'This song ${_decibels(gain)}.',
      choices: [
        for (final (target, label) in const [
          (LevelingTarget.quieter, 'Quieter'),
          (LevelingTarget.standard, 'Standard'),
          (LevelingTarget.louder, 'Louder'),
        ])
          (label, leveling.target == target, () => setting.setTarget(target)),
      ],
      // Which loudness, only while it is on.
      showChoices: leveling.enabled,
      on: leveling.enabled,
      onChanged: setting.setEnabled,
    );
  }
}

/// [gain] as said: its sign always, one decimal.
String _decibels(double gain) {
  final rounded = (gain * 10).round() / 10;
  if (rounded == 0) return '0 dB';
  return '${rounded > 0 ? '+' : '−'}${rounded.abs().toStringAsFixed(1)} dB';
}

/// How good the audio streamed from the server is: chosen by the
/// connection, as it is, or at fewer kbps.
class _StreamQualityTile extends ConsumerWidget {
  const _StreamQualityTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final quality = ref.watch(streamQualityProvider);
    final setting = ref.read(streamQualityProvider.notifier);
    return _ChoiceTile(
      icon: Icons.network_check,
      title: 'Streaming quality',
      subtitle: switch (quality) {
        StreamQuality.auto => 'Lower on slow connections.',
        StreamQuality.original => 'As stored on the server.',
        StreamQuality.high => 'Up to 192 kbps.',
        StreamQuality.low => 'Up to 96 kbps.',
      },
      choices: [
        for (final (value, label) in const [
          (StreamQuality.auto, 'Auto'),
          (StreamQuality.original, 'Original'),
          (StreamQuality.high, 'High'),
          (StreamQuality.low, 'Low'),
        ])
          (label, quality == value, () => setting.set(value)),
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
    subtitle: const Text('3 seconds or more, at a song\'s start or end.'),
    value: ref.watch(skipSilencesProvider),
    onChanged: ref.read(skipSilencesProvider.notifier).set,
  );
}

/// Whether something moves with the music behind the players, which look
/// it has, and whether light flashes along the foot on the music's hits:
/// the bar or the mini player on screen shows it as it changes.
class _VisualizerTiles extends ConsumerWidget {
  const _VisualizerTiles();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(visualizerProvider);
    final look = ref.watch(visualizerLookProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.equalizer),
          title: const Text('Visualizer'),
          subtitle: const Text('Off when reduced motion is on.'),
          value: on,
          onChanged: ref.read(visualizerProvider.notifier).set,
        ),
        if (on) ...[
          _ChoiceTile(
            title: 'Look',
            choices: [
              for (final value in VisualizerLook.values)
                (
                  value.label,
                  look == value,
                  () => ref.read(visualizerLookProvider.notifier).set(value),
                ),
            ],
          ),
          SwitchListTile(
            dense: true,
            contentPadding: const EdgeInsetsDirectional.only(
              start: 56,
              end: Space.lg,
            ),
            title: const Text('Flash on beats'),
            value: ref.watch(visualizerFlashProvider),
            onChanged: ref.read(visualizerFlashProvider.notifier).set,
          ),
        ],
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

/// The keys that work in the app, on a computer: anywhere, then in the
/// player.
class _Shortcuts extends ConsumerWidget {
  const _Shortcuts();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    // Only where the window can cover the whole screen.
    final wholeScreen = ref.watch(
      windowAtStartProvider.select((window) => window?.canFullscreen ?? false),
    );
    final apple = switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.iOS => true,
      _ => false,
    };
    final command = apple ? '⌘' : 'Ctrl';
    Widget row((String, List<List<String>>) shortcut) => ListTile(
      dense: true,
      title: Text(shortcut.$1),
      trailing: _Keys(shortcut.$2),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final shortcut in [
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
        ])
          row(shortcut),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.lg,
            Space.md,
            Space.lg,
            Space.xs,
          ),
          child: Text(
            'In the player',
            style: theme.textTheme.labelMedium?.copyWith(
              color: colors.textSecondary,
            ),
          ),
        ),
        for (final shortcut in [
          // In a window.
          if (wholeScreen)
            (
              'The whole screen',
              [
                ['F11'],
              ],
            ),
          (
            'Lyrics, up next, devices',
            [
              ['L'],
              ['Q'],
              ['D'],
            ],
          ),
          (
            '5 seconds back or on',
            [
              ['←'],
              ['→'],
            ],
          ),
          (
            'Quieter or louder',
            [
              ['↓'],
              ['↑'],
            ],
          ),
        ])
          row(shortcut),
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
