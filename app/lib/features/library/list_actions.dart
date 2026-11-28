import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart' show canStreamProvider;
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/play_button.dart' show ArtColorsScope;
import 'package:modulo/widgets/actions_menu.dart';

/// What the actions on an album or a playlist need, taken from a page as
/// they start, so that they carry on if it goes: an album's page gives way
/// to the library's once the album is added.
typedef Acting = ({
  ProviderContainer container,
  ScaffoldMessengerState messenger,
});

/// The [Acting] of the page at [context].
Acting actingOf(BuildContext context) => (
  container: ProviderScope.containerOf(context, listen: false),
  messenger: ScaffoldMessenger.of(context),
);

/// The row at the top of an album's or a playlist's page, the same on
/// every one, whether it is in the library or not: play, shuffle, whether
/// it is saved, download, and a menu of the rest, in that order. [status]
/// follows them while the server is getting audio.
List<Widget> listActions({
  required Widget play,
  required VoidCallback? onShuffle,
  Widget? save,
  Widget? download,
  required Widget menu,
  Widget? status,
}) => [
  play,
  IconButton(
    tooltip: 'Shuffle',
    iconSize: 28,
    onPressed: onShuffle,
    icon: const Icon(Icons.shuffle),
  ),
  ?save,
  ?download,
  menu,
  ?status,
];

/// Whether an album is in the library, or a playlist among the person's:
/// a plus that saves it, a tick that takes it out again, and a spinner
/// while either is under way.
class SaveButton extends StatelessWidget {
  const SaveButton({
    super.key,
    required this.saved,
    required this.tooltip,
    required this.onPressed,
    this.busy = false,
  });

  final bool saved;
  final String tooltip;

  /// `null` while it cannot be changed, as without the server.
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    if (busy) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: SmallSpinner(size: 24, label: tooltip),
      );
    }
    return IconButton(
      tooltip: tooltip,
      iconSize: 28,
      onPressed: onPressed,
      icon: saved
          ? Icon(
              Icons.check_circle,
              color:
                  ArtColorsScope.of(context)?.accent ??
                  ModuloColors.of(context).accent,
            )
          : const Icon(Icons.add_circle_outline),
    );
  }
}

/// Saves an album's or a playlist's audio to this device, shows how that
/// is going, and removes it again. Takes no space where nothing can be
/// saved, as in a web browser.
class DownloadButton extends ConsumerWidget {
  const DownloadButton({
    super.key,
    required this.status,
    required this.noun,
    required this.onDownload,
    required this.onRemove,
  });

  final AlbumDownload status;

  /// "album" or "playlist", for its tooltip.
  final String noun;

  /// `null` while it cannot be downloaded, as without the server.
  final VoidCallback? onDownload;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(downloadsAvailableProvider)) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final status = this.status;
    if (status.inProgress) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Wraps rather than runs off a phone's screen.
          Flexible(
            child: Text(
              status.waitingForRoom
                  ? 'Saved ${status.saved} of ${status.wanted}, '
                        'the download limit is reached'
                  : status.waitingForWiFi
                  ? 'Saved ${status.saved} of ${status.wanted}, '
                        'the rest on Wi-Fi'
                  : status.paused
                  ? 'Saved ${status.saved} of ${status.wanted}, '
                        'the rest when the server is back'
                  : 'Saving ${status.saved + 1} of ${status.wanted}',
              style: theme.textTheme.bodySmall,
            ),
          ),
          const SizedBox(width: 12),
          if (status.waitingForRoom)
            const Icon(Icons.sd_storage_outlined, size: 20)
          else if (status.waitingForWiFi)
            const Icon(Icons.wifi_off, size: 20)
          else if (status.paused)
            const Icon(Icons.cloud_off, size: 20)
          else
            SmallSpinner(value: ref.watch(downloadsProvider).progress),
          IconButton(
            tooltip: 'Stop and remove download',
            icon: const Icon(Icons.close),
            onPressed: onRemove,
          ),
        ],
      );
    }
    if (status.isComplete) {
      return IconButton(
        tooltip: 'Remove download',
        iconSize: 28,
        icon: Icon(
          Availability.downloaded.icon,
          color:
              ArtColorsScope.of(context)?.accent ?? theme.colorScheme.primary,
        ),
        onPressed: onRemove,
      );
    }
    // A download that stopped part-way is offered again rather than started
    // over.
    return IconButton(
      tooltip: status.isWanted ? 'Finish download' : 'Download $noun',
      iconSize: 28,
      icon: Icon(
        status.isWanted ? Icons.sync_problem : Icons.arrow_circle_down,
      ),
      onPressed: onDownload,
    );
  }
}

/// How many tracks the server is still getting audio for, while it is:
/// kept short, as on a phone it shares a line with the buttons. The rows
/// below say which is waiting and which is being fetched.
class FetchProgress extends StatelessWidget {
  const FetchProgress({super.key, required this.fetch});

  final AlbumFetch? fetch;

  @override
  Widget build(BuildContext context) {
    final waiting = fetch?.waiting ?? 0;
    if (waiting == 0) return const SizedBox.shrink();
    return Tooltip(
      message: waiting == 1
          ? 'The server is getting audio for 1 track'
          : 'The server is getting audio for $waiting tracks',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$waiting to go',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(width: 12),
            const SmallSpinner(),
          ],
        ),
      ),
    );
  }
}

/// The "…" at the end of the row, with the rest of what can be done.
class ListMenuButton extends StatelessWidget {
  const ListMenuButton({super.key, required this.tooltip, required this.items});

  final String tooltip;

  /// Built as it opens, so each says what is so then.
  final MenuEntries items;

  @override
  Widget build(BuildContext context) =>
      MoreButton(tooltip: tooltip, iconSize: 28, entries: items);
}

/// "Play next" and "Add to queue", for [what]: its songs, as [items] gives
/// them once asked for. Either says if none of it can be played now. Not
/// [enabled], they are grayed out, as where the songs are the server's.
List<MenuEntry> queueEntries(
  BuildContext context,
  WidgetRef ref, {
  required String what,
  required FutureOr<List<QueueItem>> Function() items,
  bool enabled = true,
}) {
  Future<void> queue({required bool next}) async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String message) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
    final List<QueueItem> songs;
    try {
      songs = await items();
    } on ServerException catch (error) {
      say(error.message);
      return;
    }
    await ref
        .read(playbackProvider.notifier)
        .enqueueAndSay(songs, next: next, what: what, say: say);
  }

  return [
    MenuAction(
      'Play next',
      () => unawaited(queue(next: true)),
      icon: playNextIcon,
      enabled: enabled,
    ),
    MenuAction(
      'Add to queue',
      () => unawaited(queue(next: false)),
      icon: addToQueueIcon,
      enabled: enabled,
    ),
  ];
}

/// The icons of "Play next" and "Add to queue", wherever they are offered.
const playNextIcon = Icons.playlist_play;
const addToQueueIcon = Icons.queue_music;

/// The entry that has the server keep a copy of what streams, or get
/// audio for what has none where it cannot stream: [keep] asks it to.
MenuAction keepOnServerEntry(
  WidgetRef ref, {
  required bool enabled,
  required Future<void> Function() keep,
}) => MenuAction(
  ref.read(canStreamProvider) ? 'Keep on server' : 'Get audio',
  () => unawaited(keep()),
  icon: Icons.cloud_download_outlined,
  enabled: enabled,
);

/// Says [error]'s message, as the server put it.
void sayRefusal(ScaffoldMessengerState messenger, ServerException error) =>
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(error.message)));
