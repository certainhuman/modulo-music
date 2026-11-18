import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/collection_page.dart';

/// Asks for a playlist's name. Returns it without space around it, or
/// `null` if the person thought better of it.
Future<String?> askPlaylistName(
  BuildContext context, {
  required String title,
  required String action,
  String initial = '',
}) => showDialog<String>(
  context: context,
  builder: (context) =>
      _NameDialog(title: title, action: action, initial: initial),
);

class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.action,
    required this.initial,
  });

  final String title;
  final String action;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _name,
        autofocus: true,
        maxLength: 200,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _done(),
        decoration: const InputDecoration(labelText: 'Name'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ListenableBuilder(
          listenable: _name,
          builder: (context, _) => FilledButton(
            onPressed: _name.text.trim().isEmpty ? null : _done,
            child: Text(widget.action),
          ),
        ),
      ],
    );
  }
}

/// What the person picked in the sheet: one of their playlists, or to make
/// a new one.
sealed class _Choice {
  const _Choice();
}

class _Existing extends _Choice {
  const _Existing(this.playlist);

  final Playlist playlist;
}

class _New extends _Choice {
  const _New();
}

/// Asks which playlist to put [track] in, and puts it there.
///
/// A sheet from the bottom of the screen, so the list is under the thumb.
/// Whatever happens is said in a message afterwards.
Future<void> showAddToPlaylist(
  BuildContext context, {
  required ListedTrack track,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final editor = ProviderScope.containerOf(context)
      .read(playlistEditorProvider);
  void say(String message) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));

  final choice = await showModalBottomSheet<_Choice>(
    context: context,
    showDragHandle: true,
    builder: (context) => _PlaylistPicker(trackTitle: track.track.title),
  );
  if (choice == null || !context.mounted) return;

  try {
    final Playlist playlist;
    switch (choice) {
      case _Existing(playlist: final chosen):
        playlist = chosen;
      case _New():
        final name = await askPlaylistName(
          context,
          title: 'New playlist',
          action: 'Create',
        );
        if (name == null) return;
        playlist = await editor.create(name);
    }
    await editor.add(playlist.id, track.track.id);
    say('Added "${track.track.title}" to "${playlist.name}".');
  } on ServerException catch (error) {
    say(error.message);
  }
}

class _PlaylistPicker extends ConsumerWidget {
  const _PlaylistPicker({required this.trackTitle});

  final String trackTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final playlists = ref.watch(playlistsProvider);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Add "$trackTitle" to',
              style: theme.textTheme.titleMedium,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                ListTile(
                  leading: SizedBox.square(
                    dimension: 44,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: ModuloColors.of(context).selected,
                        borderRadius: BorderRadius.circular(Radii.cover),
                      ),
                      child: const Icon(Icons.add),
                    ),
                  ),
                  title: const Text('New playlist'),
                  onTap: () => Navigator.of(context).pop(const _New()),
                ),
                ...switch (playlists) {
                  AsyncValue(value: final playlists?) => [
                    for (final playlist in playlists.where(
                      (playlist) => playlist.canEdit,
                    ))
                      ListTile(
                        leading: const CollectionArtView(
                          art: MosaicArt([]),
                          size: 44,
                        ),
                        title: Text(
                          playlist.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(trackCount(playlist.trackCount)),
                        onTap: () =>
                            Navigator.of(context).pop(_Existing(playlist)),
                      ),
                  ],
                  AsyncValue(hasError: true, :final error) => [
                    ListTile(
                      title: Text(
                        '$error',
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ],
                  _ => const [SkeletonRows(count: 3, trailing: false)],
                },
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "No tracks", "1 track", "12 tracks".
String trackCount(int count) => switch (count) {
  0 => 'No tracks',
  1 => '1 track',
  _ => '$count tracks',
};
