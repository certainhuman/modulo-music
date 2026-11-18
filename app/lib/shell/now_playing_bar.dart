import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/favourite_button.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/linked_text.dart';

/// Who made what is playing and the album it is on, each opening its page.
List<LinkPart> playingParts(QueueItem item) => joinParts([
  creditParts(item.track.artists, printed: item.track.artist),
  if (item.albumTitle.isNotEmpty)
    [
      LinkPart(
        item.albumTitle,
        item.albumId != null || item.albumMusicbrainzId != null
            ? AlbumPlace(
                catalogId: item.albumId,
                musicbrainzId: item.albumMusicbrainzId,
              )
            : null,
      ),
    ],
]);

/// What is playing, with controls.
///
/// The default is the desktop bar: track, transport and seek bar side by
/// side. [compact] is the mobile mini player, which shows the essentials and
/// opens the full player when tapped.
class NowPlayingBar extends ConsumerWidget {
  const NowPlayingBar({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final hasTrack = ref.watch(
      playbackProvider.select((state) => state.current != null),
    );

    final content = SizedBox(
      height: compact ? 56 : 80,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: compact
            ? const Row(
                children: [
                  Expanded(child: _TrackSummary(artSize: 40, links: false)),
                  TransportControls(showPrevious: false),
                ],
              )
            : const Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: _TrackSummary(artSize: 56, links: true),
                  ),
                  TransportControls(),
                  SizedBox(width: 16),
                  Expanded(flex: 4, child: SeekBar()),
                  _OpenPlayer(),
                ],
              ),
      ),
    );

    return Material(
      color: theme.colorScheme.surfaceContainer,
      child: compact
          ? InkWell(
              onTap: hasTrack ? () => showFullPlayer(context) : null,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [const _ProgressLine(), content],
              ),
            )
          : content,
    );
  }
}

/// Cover, title and artist of the current track.
class _TrackSummary extends ConsumerWidget {
  const _TrackSummary({required this.artSize, required this.links});

  final double artSize;

  /// Whether the artist and album open their pages. Not in the mini player,
  /// which opens the full one wherever it is tapped.
  final bool links;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final current = ref.watch(
      playbackProvider.select((state) => state.current),
    );
    final error = ref.watch(playbackProvider.select((state) => state.error));
    final muted = theme.colorScheme.onSurfaceVariant;

    // In the bar on a desktop, the cover opens the full player; in the mini
    // player all of it does.
    final art = ArtImage(
      source: current?.art,
      size: artSize,
      icon: Icons.music_note,
    );
    return Row(
      children: [
        if (links && current != null)
          Tooltip(
            message: 'Open the player',
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => showFullPlayer(context),
              child: art,
            ),
          )
        else
          art,
        const SizedBox(width: 12),
        Expanded(
          child: current == null
              ? Text(
                  'Nothing playing',
                  style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      current.track.title,
                      style: theme.textTheme.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (error != null)
                      Text(
                        'Could not play: $error',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )
                    else if (links)
                      LinkedText(
                        playingParts(current),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                      )
                    else
                      Text(
                        current.track.artist,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
        ),
        // Always in the same place whatever is on screen, so favouriting
        // what is playing is one press away.
        if (current != null) FavouriteButton(track: current.listed),
      ],
    );
  }
}

/// A hairline of progress across the top of the mini player.
class _ProgressLine extends ConsumerWidget {
  const _ProgressLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final duration = ref.watch(
      playbackProvider.select((state) => state.duration),
    );
    final position = ref.watch(playbackPositionProvider).value ?? Duration.zero;
    final progress = duration > Duration.zero
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    return LinearProgressIndicator(value: progress, minHeight: 2);
  }
}

/// Opens the full player, with what is up next.
class _OpenPlayer extends ConsumerWidget {
  const _OpenPlayer();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasTrack = ref.watch(
      playbackProvider.select((state) => state.current != null),
    );
    return IconButton(
      tooltip: 'Up next',
      icon: const Icon(Icons.queue_music),
      onPressed: hasTrack ? () => showFullPlayer(context) : null,
    );
  }
}
