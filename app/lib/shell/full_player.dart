import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favourite_button.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/linked_text.dart';

/// Opens the full player over everything else.
///
/// On a phone it is the playing track, large, with every control at the
/// foot within reach of the thumb, and what is up next and the lyrics a tab
/// away. In a wide window the track is beside the other two.
Future<void> showFullPlayer(BuildContext context) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    fullscreenDialog: true,
    builder: (context) => const FullPlayer(),
  ),
);

class FullPlayer extends ConsumerWidget {
  const FullPlayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasTrack = ref.watch(
      playbackProvider.select((state) => state.current != null),
    );
    final wide = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    final close = IconButton(
      tooltip: 'Close the player',
      icon: const Icon(Icons.expand_more),
      onPressed: () => Navigator.of(context).pop(),
    );
    if (!hasTrack) {
      return Scaffold(
        appBar: AppBar(leading: close),
        body: const Center(child: Text('Nothing playing')),
      );
    }
    if (wide) {
      return Scaffold(
        appBar: AppBar(leading: close, title: const Text('Now playing')),
        body: const Row(
          children: [
            Expanded(flex: 5, child: _Playing()),
            VerticalDivider(width: 1),
            Expanded(
              flex: 4,
              child: DefaultTabController(
                length: 2,
                child: Column(
                  children: [
                    TabBar(
                      tabs: [
                        Tab(text: 'Up next'),
                        Tab(text: 'Lyrics'),
                      ],
                    ),
                    Expanded(
                      child: TabBarView(children: [QueueView(), LyricsView()]),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          leading: close,
          title: const TabBar(
            tabs: [
              Tab(text: 'Playing'),
              Tab(text: 'Up next'),
              Tab(text: 'Lyrics'),
            ],
          ),
        ),
        body: const TabBarView(
          children: [_Playing(), QueueView(), LyricsView()],
        ),
      ),
    );
  }
}

/// The playing track, large, and every control for it.
class _Playing extends ConsumerWidget {
  const _Playing();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final playback = ref.watch(playbackProvider);
    final current = playback.current;
    if (current == null) return const SizedBox.shrink();
    final controller = ref.read(playbackProvider.notifier);
    final muted = theme.colorScheme.onSurfaceVariant;
    final error = playback.error;

    return LayoutBuilder(
      builder: (context, constraints) {
        // As large as leaves room below for every control.
        final cover = math.max(
          120.0,
          math.min(
            math.min(constraints.maxWidth - 48, constraints.maxHeight - 330),
            480.0,
          ),
        );
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight - 40),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                ArtImage(
                  source: current.art,
                  size: cover,
                  icon: Icons.music_note,
                ),
                Column(
                  children: [
                    const SizedBox(height: 16),
                    Text(
                      current.track.title,
                      style: theme.textTheme.titleLarge,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    // The player goes out of the way of the page a name
                    // opens.
                    LinkedText(
                      playingParts(current),
                      style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                      textAlign: TextAlign.center,
                      onOpen: () => Navigator.of(context).pop(),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Could not play: $error',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    const SizedBox(height: 16),
                    const SeekBar(),
                    const SizedBox(height: 8),
                    const TransportControls(large: true),
                    const SizedBox(height: 8),
                    // At the foot, where the thumb is.
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: playback.shuffled
                              ? 'Put up next back in order'
                              : 'Shuffle up next',
                          isSelected: playback.shuffled,
                          iconSize: 28,
                          icon: const Icon(Icons.shuffle),
                          selectedIcon: const Icon(Icons.shuffle_on_outlined),
                          onPressed: controller.toggleShuffle,
                        ),
                        const SizedBox(width: 16),
                        FavouriteButton(track: current.listed, iconSize: 28),
                        const SizedBox(width: 16),
                        IconButton(
                          tooltip: 'Add to playlist',
                          iconSize: 28,
                          icon: const Icon(Icons.playlist_add),
                          // Playlists are kept on the server.
                          onPressed: ref.watch(onlineProvider)
                              ? () => showAddToPlaylist(
                                  context,
                                  track: current.listed,
                                )
                              : null,
                        ),
                        const SizedBox(width: 16),
                        IconButton(
                          tooltip: switch (playback.repeat) {
                            Repeat.off => 'Repeat: off',
                            Repeat.all => 'Repeat: everything',
                            Repeat.one => 'Repeat: this track',
                          },
                          isSelected: playback.repeat != Repeat.off,
                          iconSize: 28,
                          icon: Icon(
                            playback.repeat == Repeat.one
                                ? Icons.repeat_one
                                : Icons.repeat,
                          ),
                          onPressed: controller.cycleRepeat,
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// What is playing and what plays after it, which can be reordered by
/// dragging, taken out, jumped to, or cleared.
class QueueView extends ConsumerWidget {
  const QueueView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final playback = ref.watch(playbackProvider);
    final controller = ref.read(playbackProvider.notifier);
    final current = playback.current;
    final upNext = playback.upNext;
    final start = playback.index + 1;
    Widget heading(String text, {Widget? action}) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(text, style: theme.textTheme.titleSmall),
            ),
          ),
          ?action,
        ],
      ),
    );

    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (current != null) ...[
            heading('Now playing'),
            _QueueTile(item: current, playing: true),
          ],
          heading(
            'Up next',
            action: upNext.isEmpty
                ? null
                : TextButton(
                    onPressed: controller.clearUpNext,
                    child: const Text('Clear'),
                  ),
          ),
          if (upNext.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Text(
                'Nothing. "Play next" and "Add to queue", in the menu of a '
                'track or an album, put music here.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
      itemCount: upNext.length,
      // `to` is the place among the rows once the dragged one is lifted
      // out, which is how the controller counts it too.
      onReorderItem: (from, to) =>
          controller.moveInQueue(start + from, start + to),
      itemBuilder: (context, index) {
        final item = upNext[index];
        return Dismissible(
          key: ObjectKey(item),
          direction: DismissDirection.endToStart,
          background: ColoredBox(
            color: theme.colorScheme.errorContainer,
            child: Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(right: 24),
                child: Icon(
                  Icons.remove_circle_outline,
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
          ),
          onDismissed: (_) => controller.removeFromQueue(start + index),
          child: _QueueTile(
            item: item,
            onTap: () => controller.jumpTo(start + index),
            trailing: [
              IconButton(
                tooltip: 'Remove from the queue',
                icon: const Icon(Icons.close),
                onPressed: () => controller.removeFromQueue(start + index),
              ),
              ReorderableDragStartListener(
                index: index,
                child: const Tooltip(
                  message: 'Drag to move',
                  child: Padding(
                    padding: EdgeInsets.all(8),
                    child: Icon(Icons.drag_handle),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _QueueTile extends StatelessWidget {
  const _QueueTile({
    required this.item,
    this.playing = false,
    this.onTap,
    this.trailing = const [],
  });

  final QueueItem item;
  final bool playing;
  final VoidCallback? onTap;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      selected: playing,
      leading: ArtImage(source: item.art, size: 40, icon: Icons.music_note),
      title: Text(
        item.track.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        [
          item.track.artist,
          if (item.albumTitle.isNotEmpty) item.albumTitle,
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: trailing.isEmpty
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: trailing),
      onTap: onTap,
    );
  }
}
