import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/collections/collections_state.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/skeleton.dart';

/// An album or a playlist being put in a collection: its name, to say what
/// happened, and which it is.
typedef Collecting = ({String what, String? albumId, String? playlistId});

/// What the person picked: one of the collections they may change, or to
/// make a new one, named there and then or still to be asked.
sealed class CollectionChoice {
  const CollectionChoice();
}

class _Existing extends CollectionChoice {
  const _Existing(this.collection);

  final Collection collection;
}

class _New extends CollectionChoice {
  const _New([this.name]);

  final String? name;
}

/// "Add to collection", as a menu entry: on a desktop, a chooser beside
/// the menu; on a phone, a sheet. Needs the server.
MenuChooser addToCollectionEntry(
  BuildContext context,
  WidgetRef ref,
  Collecting collecting,
) {
  final acting = actingOf(context);
  return MenuChooser(
    'Add to collection',
    icon: collectionIcon,
    enabled: ref.read(onlineProvider),
    run: () => showAddToCollection(context, collecting),
    chooser: (chooserContext, close) => CollectionChooser(
      collecting: collecting,
      onChosen: (choice) {
        close();
        unawaited(_add(acting, context, collecting, choice));
      },
    ),
  );
}

/// Asks which collection to put what is [collecting] in, from the bottom
/// of the screen, and puts it there.
Future<void> showAddToCollection(
  BuildContext context,
  Collecting collecting,
) async {
  final acting = actingOf(context);
  final choice = await showModalBottomSheet<CollectionChoice>(
    context: context,
    showDragHandle: true,
    builder: (context) => _CollectionPicker(collecting: collecting),
  );
  if (choice == null || !context.mounted) return;
  await _add(acting, context, collecting, choice);
}

Future<void> _add(
  Acting acting,
  BuildContext context,
  Collecting collecting,
  CollectionChoice choice,
) async {
  final (:container, :messenger) = acting;
  final editor = container.read(collectionEditorProvider);
  void say(String message) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  try {
    final Collection collection;
    switch (choice) {
      case _Existing(collection: final chosen):
        collection = chosen;
      case _New(:final name?):
        collection = await editor.create(name);
      case _New():
        if (!context.mounted) return;
        final name = await askPlaylistName(
          context,
          title: 'New collection',
          action: 'Create',
        );
        if (name == null) return;
        collection = await editor.create(name);
    }
    await editor.add(
      collection.id,
      albumId: collecting.albumId,
      playlistId: collecting.playlistId,
    );
    say('Added "${collecting.what}" to "${collection.name}".');
  } on ServerException catch (error) {
    say(error.message);
  }
}

/// Those of [collections] the person may put what is [collecting] in:
/// those they may change, and that do not have it already.
List<Collection> _changeable(
  List<Collection>? collections,
  Collecting collecting,
) => [
  for (final collection in collections ?? const <Collection>[])
    if (collection.canEdit &&
        !collection.holds(
          albumId: collecting.albumId,
          playlistId: collecting.playlistId,
        ))
      collection,
];

/// The collections that can be added to, under a field that finds one by
/// its name, with a new one first: beside a desktop's menu.
class CollectionChooser extends ConsumerStatefulWidget {
  const CollectionChooser({
    super.key,
    required this.collecting,
    required this.onChosen,
  });

  final Collecting collecting;
  final ValueChanged<CollectionChoice> onChosen;

  @override
  ConsumerState<CollectionChooser> createState() => _CollectionChooserState();
}

class _CollectionChooserState extends ConsumerState<CollectionChooser> {
  final _text = TextEditingController();
  final _field = FocusNode();

  /// Whether the field is for a new collection's name, rather than finding.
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

  List<Collection> _found(List<Collection> mine, String typed) =>
      _naming || typed.isEmpty
      ? mine
      : [
          for (final collection in mine)
            if (collection.name.toLowerCase().contains(typed.toLowerCase()))
              collection,
        ];

  void _submit() {
    final typed = _text.text.trim();
    if (typed.isEmpty) return;
    final found = _found(
      _changeable(ref.read(collectionsProvider).value, widget.collecting),
      typed,
    );
    widget.onChosen(
      _naming || found.isEmpty ? _New(typed) : _Existing(found.first),
    );
  }

  void _newCollection(String typed) {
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
    final collections = ref.watch(collectionsProvider);
    final mine = _changeable(collections.value, widget.collecting);
    final found = _found(mine, typed);
    final taken = mine.any(
      (collection) =>
          collection.isOwner &&
          collection.name.toLowerCase() == typed.toLowerCase(),
    );
    final none = OutlineInputBorder(
      borderRadius: BorderRadius.circular(Radii.cover),
      borderSide: BorderSide.none,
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
            hintText: _naming ? 'Name the new collection' : 'Find a collection',
            prefixIcon: Icon(
              _naming ? Icons.edit_outlined : Icons.search,
              size: DesktopMenu.iconSize,
            ),
            prefixIconConstraints: const BoxConstraints(minWidth: 36),
            filled: true,
            fillColor: colors.raised,
            contentPadding: const EdgeInsets.symmetric(vertical: Space.sm),
            border: none,
            enabledBorder: none,
            focusedBorder: none,
          ),
        ),
      ),
    );

    final rows = [
      for (final collection in found)
        DesktopMenuItem(
          leadingIcon: CollectionArtView(
            art: collection.art,
            size: DesktopMenu.iconSize + 4,
          ),
          onPressed: () => widget.onChosen(_Existing(collection)),
          child: Text(
            collection.name,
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
            onPressed: _naming && typed.isEmpty
                ? null
                : () => _newCollection(typed),
            child: Text(
              typed.isEmpty || taken
                  ? 'New collection'
                  : 'New collection "$typed"',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (!_naming) ...[
            if (rows.isNotEmpty ||
                collections.isLoading ||
                collections.hasError)
              const Divider(
                height: Space.sm + 1,
                thickness: 1,
                color: Palette.line,
              ),
            if (collections.hasError && rows.isEmpty)
              Padding(
                padding: const EdgeInsets.all(Space.md),
                child: Text(
                  '${collections.error}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              )
            else if (collections.isLoading && rows.isEmpty)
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

/// On a phone: the collections, and a new one last, nearest the thumb.
class _CollectionPicker extends ConsumerWidget {
  const _CollectionPicker({required this.collecting});

  final Collecting collecting;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final collections = ref.watch(collectionsProvider);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Add "${collecting.what}" to',
              style: theme.textTheme.titleMedium,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                ...switch (collections) {
                  AsyncValue(value: final collections?) => [
                    for (final collection in _changeable(
                      collections,
                      collecting,
                    ))
                      ListTile(
                        leading: CollectionArtView(
                          art: collection.art,
                          size: 44,
                        ),
                        title: Text(
                          collection.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(collection.detail),
                        onTap: () =>
                            Navigator.of(context).pop(_Existing(collection)),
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
                  title: const Text('New collection'),
                  onTap: () => Navigator.of(context).pop(const _New()),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
