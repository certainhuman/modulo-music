import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/bits.dart';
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

/// What the person picked: one of their playlists, or to make a new one,
/// named there and then where it was asked in place.
sealed class PlaylistChoice {
  const PlaylistChoice();
}

class _Existing extends PlaylistChoice {
  const _Existing(this.playlist);

  final Playlist playlist;
}

class _New extends PlaylistChoice {
  const _New([this.name]);

  /// `null` where it is still to be asked.
  final String? name;
}

/// The songs being added to a playlist: what to call them in what is said,
/// and their IDs, fetched once a playlist is chosen.
typedef Adding = ({String what, FutureOr<List<String>> Function() trackIds});

/// "Add to playlist", as a menu entry: on a desktop, a chooser beside the
/// menu, to find a playlist in or name a new one; on a phone, a sheet.
/// Without the server, what is added is sent once it is back, and a new
/// playlist cannot be made.
MenuChooser addToPlaylistEntry(
  BuildContext context,
  WidgetRef ref,
  Adding adding,
) {
  final acting = actingOf(context);
  return MenuChooser(
    'Add to playlist',
    icon: Icons.playlist_add,
    run: () => showAddToPlaylist(context, adding),
    chooser: (chooserContext, close) => PlaylistChooser(
      onChosen: (choice) {
        close();
        unawaited(_add(acting, context, adding, choice));
      },
    ),
  );
}

/// Asks which playlist to put what is [adding] in, and puts it there.
///
/// A sheet from the bottom of the screen, so the list is under the thumb.
/// Whatever happens is said in a message afterwards.
Future<void> showAddToPlaylist(BuildContext context, Adding adding) async {
  final acting = actingOf(context);
  final choice = await showModalBottomSheet<PlaylistChoice>(
    context: context,
    showDragHandle: true,
    builder: (context) => _PlaylistPicker(what: adding.what),
  );
  if (choice == null || !context.mounted) return;
  await _add(acting, context, adding, choice);
}

/// Puts what is [adding] in the playlist [choice] is of, making it first if
/// it is new, and says how that went. A new one with no name yet is asked
/// for one at [context].
Future<void> _add(
  Acting acting,
  BuildContext context,
  Adding adding,
  PlaylistChoice choice,
) async {
  final (:container, :messenger) = acting;
  final editor = container.read(playlistEditorProvider);
  void say(String message) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  try {
    final Playlist playlist;
    switch (choice) {
      case _Existing(playlist: final chosen):
        playlist = chosen;
      case _New(:final name?):
        playlist = await editor.create(name);
      case _New():
        if (!context.mounted) return;
        final name = await askPlaylistName(
          context,
          title: 'New playlist',
          action: 'Create',
        );
        if (name == null) return;
        playlist = await editor.create(name);
    }
    final sent = await editor.addAll(playlist.id, await adding.trackIds());
    say(
      sent
          ? 'Added "${adding.what}" to "${playlist.name}".'
          : 'Added "${adding.what}" to "${playlist.name}". Sent when your '
                'server is back.',
    );
  } on ServerException catch (error) {
    say(error.message);
  }
}

/// The button that adds what is playing to a playlist: on a desktop the
/// chooser hangs from it, as from a menu; on a phone it opens the sheet.
class AddToPlaylistButton extends ConsumerStatefulWidget {
  const AddToPlaylistButton({
    super.key,
    required this.adding,
    this.iconSize,
    this.color,
  });

  final Adding adding;
  final double? iconSize;
  final Color? color;

  @override
  ConsumerState<AddToPlaylistButton> createState() =>
      _AddToPlaylistButtonState();
}

class _AddToPlaylistButtonState extends ConsumerState<AddToPlaylistButton> {
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) {
    Widget button(VoidCallback onPressed, {bool open = false}) => IconButton(
      tooltip: 'Add to playlist',
      iconSize: widget.iconSize,
      color: widget.color,
      isSelected: open,
      icon: const Icon(Icons.playlist_add),
      onPressed: onPressed,
    );
    if (isPhone(context)) {
      return button(() => showAddToPlaylist(context, widget.adding));
    }
    // Its own node for what assistive technology is told, as the menu
    // that opens from it is read after it: see [MoreButton].
    return Semantics(
      container: true,
      child: MenuAnchor(
        controller: _menu,
        style: DesktopMenu.style,
        menuChildren: [
          PlaylistChooser(
            onChosen: (choice) {
              _menu.close();
              unawaited(
                _add(actingOf(context), context, widget.adding, choice),
              );
            },
          ),
        ],
        builder: (context, menu, _) => button(
          () => menu.isOpen ? menu.close() : menu.open(),
          open: menu.isOpen,
        ),
      ),
    );
  }
}

/// The person's playlists that can be added to, under a field that finds
/// one by its name, with a new one first: beside a desktop's menu, or
/// hanging from a button.
///
/// "New playlist" with something typed makes one of that name; with
/// nothing, it asks for the name in the same field.
class PlaylistChooser extends ConsumerStatefulWidget {
  const PlaylistChooser({super.key, required this.onChosen});

  final ValueChanged<PlaylistChoice> onChosen;

  /// How many playlists show before the rest scroll.
  static const rows = 8;
  static const width = 260.0;

  @override
  ConsumerState<PlaylistChooser> createState() => _PlaylistChooserState();
}

class _PlaylistChooserState extends ConsumerState<PlaylistChooser> {
  final _text = TextEditingController();
  final _field = FocusNode();

  /// Whether the field is for a new playlist's name, rather than finding.
  bool _naming = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    _field.dispose();
    super.dispose();
  }

  /// Those of [playlists] that can be added to.
  static List<Playlist> _mine(List<Playlist>? playlists) => [
    for (final playlist in playlists ?? const <Playlist>[])
      if (playlist.canEdit) playlist,
  ];

  /// Those of [mine] whose names have [typed] in them, while finding.
  List<Playlist> _found(List<Playlist> mine, String typed) =>
      _naming || typed.isEmpty
      ? mine
      : [
          for (final playlist in mine)
            if (playlist.name.toLowerCase().contains(typed.toLowerCase()))
              playlist,
        ];

  /// Enter: what is named is made, and what is found is the first found;
  /// where nothing is found, a playlist of that name is made.
  void _submit() {
    final typed = _text.text.trim();
    if (typed.isEmpty) return;
    final found = _found(_mine(ref.read(playlistsProvider).value), typed);
    // Without the server, only one there is.
    if (!ref.read(onlineProvider) && (_naming || found.isEmpty)) return;
    widget.onChosen(
      _naming || found.isEmpty ? _New(typed) : _Existing(found.first),
    );
  }

  void _newPlaylist(String typed) {
    if (typed.isNotEmpty) {
      widget.onChosen(_New(typed));
      return;
    }
    setState(() => _naming = true);
    _field.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final typed = _text.text.trim();
    final playlists = ref.watch(playlistsProvider);
    // Making a playlist is the server's doing.
    final online = ref.watch(onlineProvider);
    final mine = _mine(playlists.value);
    final found = _found(mine, typed);
    final taken = mine.any(
      (playlist) => playlist.name.toLowerCase() == typed.toLowerCase(),
    );

    final field = Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.sm,
        Space.xs,
        Space.sm,
        Space.xs,
      ),
      child: Shortcuts(
        // The caret moves in the field, rather than the menu closing.
        shortcuts: const {
          SingleActivator(
            LogicalKeyboardKey.arrowLeft,
          ): ExtendSelectionByCharacterIntent(
            forward: false,
            collapseSelection: true,
          ),
          SingleActivator(
            LogicalKeyboardKey.arrowRight,
          ): ExtendSelectionByCharacterIntent(
            forward: true,
            collapseSelection: true,
          ),
        },
        child: TextField(
          controller: _text,
          focusNode: _field,
          autofocus: true,
          maxLength: _naming ? 200 : null,
          style: theme.textTheme.bodyMedium,
          textInputAction: TextInputAction.done,
          textCapitalization: _naming
              ? TextCapitalization.sentences
              : TextCapitalization.none,
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(
            isDense: true,
            counterText: '',
            hintText: _naming ? 'Name the new playlist' : 'Find a playlist',
            prefixIcon: Icon(
              _naming ? Icons.edit_outlined : Icons.search,
              size: DesktopMenu.iconSize,
            ),
            prefixIconConstraints: const BoxConstraints(minWidth: 36),
            filled: true,
            fillColor: colors.raised,
            contentPadding: const EdgeInsets.symmetric(vertical: Space.sm),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Radii.cover),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Radii.cover),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Radii.cover),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
    );

    final rows = [
      for (final playlist in found)
        DesktopMenuItem(
          leadingIcon: CollectionArtView(
            art: playlist.art,
            size: DesktopMenu.iconSize + 4,
          ),
          onPressed: () => widget.onChosen(_Existing(playlist)),
          child: Text(
            playlist.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
    ];

    return SizedBox(
      width: PlaylistChooser.width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          field,
          DesktopMenuItem(
            leadingIcon: const Icon(Icons.add),
            closeOnActivate: false,
            onPressed: !online || (_naming && typed.isEmpty)
                ? null
                : () => _newPlaylist(typed),
            child: Text(
              !online
                  ? _newNeedsServer
                  : typed.isEmpty || taken
                  ? 'New playlist'
                  : 'New playlist "$typed"',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (!_naming) ...[
            if (rows.isNotEmpty || playlists.isLoading || playlists.hasError)
              const Divider(
                height: Space.sm + 1,
                thickness: 1,
                color: Palette.line,
              ),
            if (playlists.hasError && rows.isEmpty)
              Padding(
                padding: const EdgeInsets.all(Space.md),
                child: Text(
                  _failure(playlists.error),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              )
            else if (playlists.isLoading && rows.isEmpty)
              const SkeletonRows(count: 3, trailing: false)
            else if (rows.length <= PlaylistChooser.rows)
              ...rows
            else
              SizedBox(
                height: PlaylistChooser.rows * DesktopMenu.rowHeight,
                child: ListView(
                  primary: false,
                  padding: EdgeInsets.zero,
                  children: rows,
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _PlaylistPicker extends ConsumerWidget {
  const _PlaylistPicker({required this.what});

  final String what;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final playlists = ref.watch(playlistsProvider);
    // Making a playlist is the server's doing.
    final online = ref.watch(onlineProvider);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Add "$what" to',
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
                  title: Text(online ? 'New playlist' : _newNeedsServer),
                  enabled: online,
                  onTap: () => Navigator.of(context).pop(const _New()),
                ),
                ...switch (playlists) {
                  AsyncValue(value: final playlists?) => [
                    for (final playlist in playlists.where(
                      (playlist) => playlist.canEdit,
                    ))
                      ListTile(
                        leading: CollectionArtView(art: playlist.art, size: 44),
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
                        _failure(error),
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

/// What "New playlist" says without the server.
const _newNeedsServer = 'New playlist needs the server';

/// Why the playlists to choose from are not there.
String _failure(Object? error) => switch (error) {
  ServerUnreachableException() => 'Your playlists are not saved for offline.',
  ServerException(:final message) => message,
  _ => '$error',
};

/// "No tracks", "1 track", "12 tracks".
String trackCount(int count) => switch (count) {
  0 => 'No tracks',
  1 => '1 track',
  _ => '$count tracks',
};
