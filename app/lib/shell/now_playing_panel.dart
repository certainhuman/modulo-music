import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/cover_flight.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/play_button.dart';

/// Where the panel at the desktop's right has room.
abstract final class DesktopPanels {
  /// The window width from which it opens; below, the page has the room.
  static const from = 1100.0;
}

/// What the panel at the desktop's right shows, when it is open.
enum RightPanel {
  nowPlaying('Now playing'),
  queue('Up next'),
  lyrics('Lyrics'),

  /// The account's devices, to move the music between and to control.
  devices('Devices'),

  /// Who listens along with this device, or whose music it listens to.
  party('Listen party');

  const RightPanel(this.title);

  final String title;
}

/// Which panel is open at the right, if any, as left on this device.
class RightPanelNotifier extends Notifier<RightPanel?> {
  static const _key = 'right_panel';

  @override
  RightPanel? build() => RightPanel.values
      .asNameMap()[ref.read(sharedPreferencesProvider).getString(_key)];

  /// Opens [panel], or closes it if it is the one open.
  void toggle(RightPanel panel) => _set(state == panel ? null : panel);

  void show(RightPanel panel) => _set(panel);

  void close() => _set(null);

  void _set(RightPanel? panel) {
    state = panel;
    final preferences = ref.read(sharedPreferencesProvider);
    unawaited(
      panel == null
          ? preferences.remove(_key)
          : preferences.setString(_key, panel.name),
    );
  }
}

final rightPanelProvider = NotifierProvider<RightPanelNotifier, RightPanel?>(
  RightPanelNotifier.new,
);

/// The panel at the desktop's right: what is playing, large, with its
/// artist, a look at the lyrics and what is next; or the whole queue, the
/// lyrics, the devices or the listen party, from the buttons in the player
/// bar.
class NowPlayingPanel extends ConsumerWidget {
  const NowPlayingPanel({
    super.key,
    required this.panel,
    this.endRoom = 0,
    this.hideAtStart = false,
    this.top = Space.sm,
  });

  final RightPanel panel;

  /// Left at the end of its heading, for what sits over its corner.
  final double endRoom;

  /// Hidden by a button at the start of its heading, pointing where it
  /// goes, rather than closed by a cross at the end: where the window's
  /// own cross is in its corner.
  final bool hideAtStart;

  /// Above its heading.
  final double top;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final current = ref.watch(
      playbackProvider.select((state) => state.current),
    );
    final title = switch (panel) {
      RightPanel.nowPlaying when current != null => current.albumTitle,
      _ => panel.title,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Where the app has the window's title bar, what is not pressed on
        // the heading moves the window: the heading's words too.
        WindowDragArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              hideAtStart ? Space.xs : Space.lg,
              top,
              Space.xs + endRoom,
              0,
            ),
            child: Row(
              children: [
                if (hideAtStart)
                  IconButton(
                    tooltip: 'Hide the panel',
                    icon: const Icon(Icons.last_page),
                    onPressed: ref.read(rightPanelProvider.notifier).close,
                  ),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: IgnorePointer(
                      child: _Crossfade(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          title.isEmpty ? panel.title : title,
                          key: ValueKey(title.isEmpty ? panel.title : title),
                          style: theme.textTheme.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                ),
                if (!hideAtStart)
                  IconButton(
                    tooltip: 'Close the panel',
                    icon: const Icon(Icons.close),
                    onPressed: ref.read(rightPanelProvider.notifier).close,
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: _Crossfade(
            child: KeyedSubtree(
              key: ValueKey(panel),
              child: switch (panel) {
                // Whatever plays, and with nothing playing: what another
                // device has can be brought here. The volume of the one
                // controlled is in the player bar under it.
                RightPanel.devices => const DevicesList(volume: false),
                RightPanel.party => const PartyList(),
                _ when current == null => Center(
                  child: Text(
                    'Nothing playing',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                RightPanel.queue => const QueueView(spread: true),
                RightPanel.lyrics => const LyricsView(),
                RightPanel.nowPlaying => _NowPlaying(current: current),
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// [child], faded across from what it was when its key changes, as when
/// the panel goes from one thing to another; at once with as little motion
/// as can be.
class _Crossfade extends StatelessWidget {
  const _Crossfade({
    required this.child,
    this.alignment = AlignmentDirectional.topStart,
  });

  final Widget child;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: Motion.reduced(context) ? Duration.zero : Motion.page,
    // What goes is only seen going: not pressed, nor told of.
    transitionBuilder: (child, shown) => FadeTransition(
      opacity: shown,
      child: ListenableBuilder(
        listenable: shown,
        builder: (context, child) {
          final going = shown.status == AnimationStatus.reverse;
          return IgnorePointer(
            ignoring: going,
            child: ExcludeSemantics(excluding: going, child: child),
          );
        },
        child: child,
      ),
    ),
    layoutBuilder: (current, previous) => Stack(
      alignment: alignment,
      fit: alignment == AlignmentDirectional.topStart
          ? StackFit.expand
          : StackFit.loose,
      children: [...previous, ?current],
    ),
    child: child,
  );
}

class _NowPlaying extends ConsumerWidget {
  const _NowPlaying({required this.current});

  final QueueItem current;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = current.art == null
        ? null
        : ref.watch(artColorsProvider(current.art!)).value;
    final artist = current.track.artists
        .where((credit) => credit.musicbrainzId != null)
        .firstOrNull;
    return ArtColorsScope(
      colors: colors,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, 24),
        children: [
          LayoutBuilder(
            builder: (context, constraints) => Tooltip(
              message: 'Open the full-screen player',
              child: InkWell(
                onTap: () => showFullPlayer(context),
                // The full player's cover comes out of this one when it
                // is pressed.
                child: PlayingCoverOrigin(
                  child: ArtImage(
                    source: current.art,
                    size: constraints.maxWidth,
                    icon: Icons.music_note,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: Space.lg),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      current.track.title,
                      style: theme.textTheme.titleLarge,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    LinkedText(
                      creditParts(
                        current.track.artists,
                        printed: current.track.artist,
                      ),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: ModuloColors.of(context).textSecondary,
                      ),
                    ),
                    // How often it was played, once it has been.
                    SongHeardLine(
                      trackId: current.track.id,
                      first: true,
                      padding: const EdgeInsets.only(top: Space.xs),
                    ),
                  ],
                ),
              ),
              FavoriteButton(track: current.listed),
            ],
          ),
          if (artist != null) ...[
            const SizedBox(height: Space.lg),
            _ArtistCard(credit: artist),
          ],
          const SizedBox(height: Space.md),
          _LyricsCard(current: current, tint: colors?.tint),
          const SizedBox(height: Space.md),
          const _NextCard(),
        ],
      ),
    );
  }
}

/// A card in the panel, opening something more when tapped.
class _Card extends StatelessWidget {
  const _Card({required this.child, this.onTap, this.color});

  final Widget child;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) => Material(
    color: color ?? ModuloColors.of(context).raised,
    borderRadius: BorderRadius.circular(Radii.card),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(padding: const EdgeInsets.all(Space.lg), child: child),
    ),
  );
}

/// Who made what is playing: their photo, and their page a tap away.
class _ArtistCard extends ConsumerWidget {
  const _ArtistCard({required this.credit});

  final ArtistCredit credit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final place = ArtistPlace.of(credit);
    final photo = ArtSource.artist(credit.musicbrainzId!);
    return _Card(
      onTap: place == null ? null : () => openPlace(ref, place),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('About the artist', style: theme.textTheme.labelMedium),
          const SizedBox(height: Space.md),
          Row(
            children: [
              ArtImage(
                source: photo,
                size: 56,
                circle: true,
                icon: Icons.person,
              ),
              const SizedBox(width: Space.md),
              Expanded(
                child: Text(
                  credit.name,
                  style: theme.textTheme.titleMedium,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A few lines of the lyrics, the ones being sung if they are timed; the
/// rest a tap away.
class _LyricsCard extends ConsumerWidget {
  const _LyricsCard({required this.current, required this.tint});

  final QueueItem current;
  final Color? tint;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final lyrics = ref.watch(lyricsProvider(current.track.id)).value;
    final position = ref.watch(playbackPositionProvider).value ?? Duration.zero;
    final List<String> lines;
    if (lyrics?.lines case final synced? when synced.isNotEmpty) {
      final now = synced.lastIndexWhere((line) => line.time <= position);
      final from = now < 0 ? 0 : now;
      lines = [
        for (final line in synced.skip(from).take(3))
          if (line.text.trim().isNotEmpty) line.text,
      ];
    } else {
      lines = [
        for (final line in (lyrics?.plain ?? '').split('\n').take(4))
          if (line.trim().isNotEmpty) line,
      ];
    }
    if (lines.isEmpty) return const SizedBox.shrink();
    return _Card(
      color: tint,
      onTap: () =>
          ref.read(rightPanelProvider.notifier).show(RightPanel.lyrics),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Lyrics', style: theme.textTheme.labelMedium),
          const SizedBox(height: Space.sm),
          for (final (index, line) in lines.indexed)
            Text(
              line,
              style: theme.textTheme.titleMedium?.copyWith(
                color: index == 0
                    ? theme.colorScheme.onSurface
                    : ModuloColors.of(context).textSecondary,
              ),
            ),
        ],
      ),
    );
  }
}

/// The next few tracks; the whole queue a tap away.
class _NextCard extends ConsumerWidget {
  const _NextCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final next = ref.watch(
      playbackProvider.select((state) => state.upNext.take(3).toList()),
    );
    return _Card(
      onTap: () => ref.read(rightPanelProvider.notifier).show(RightPanel.queue),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Next in the queue', style: theme.textTheme.labelMedium),
          const SizedBox(height: Space.sm),
          if (next.isEmpty)
            Text('Nothing after this.', style: theme.textTheme.bodySmall)
          else
            for (final item in next)
              // Each song's menu, from a right click or held.
              ContextMenuArea(
                entries: (context) => queuedSongMenu(context, ref, item),
                subject: TrackMenu.playingSubject(item),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.xs),
                  child: Row(
                    children: [
                      ArtImage(
                        source: item.art,
                        size: 40,
                        icon: Icons.music_note,
                      ),
                      const SizedBox(width: Space.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.track.title,
                              style: theme.textTheme.titleSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              item.track.artist,
                              style: theme.textTheme.bodySmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

/// The buttons in the player bar that open the panels.
class PanelButton extends ConsumerWidget {
  const PanelButton({super.key, required this.panel, required this.icon});

  final RightPanel panel;
  final IconData icon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(rightPanelProvider) == panel;
    final colors = ModuloColors.of(context);
    return IconButton(
      tooltip: switch (panel) {
        RightPanel.nowPlaying => 'Now playing view',
        RightPanel.queue => 'Up next',
        RightPanel.lyrics => 'Lyrics',
        RightPanel.devices => 'Devices',
        RightPanel.party => 'Listen party',
      },
      isSelected: open,
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: colors.textSecondary,
      selectedIcon: Icon(icon, color: colors.accent),
      icon: Icon(icon),
      onPressed: () => ref.read(rightPanelProvider.notifier).toggle(panel),
    );
  }
}
