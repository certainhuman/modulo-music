import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/collections/collections_state.dart';
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/skeleton.dart';

/// Everyone else on the server, and who may do what with a collection.
final _sharingProvider = FutureProvider.autoDispose
    .family<(List<Person>, CollectionShares), String>((ref, id) async {
      final api = ref.watch(serverApiProvider);
      final (people, shares) = await (
        api.people(),
        api.collectionShares(id),
      ).wait;
      return (people, shares);
    });

/// "Shared with everyone", "Shared with 2 people", or nothing.
String? sharingLine(Collection collection) {
  if (collection.everyone != CollectionLevel.none) {
    return 'Shared with everyone';
  }
  return switch (collection.people) {
    0 => null,
    1 => 'Shared with 1 person',
    final people => 'Shared with $people people',
  };
}

/// What [level] for everyone means, in a line.
String _meaning(CollectionLevel level) => switch (level) {
  CollectionLevel.none => 'Only you, and whoever you choose below.',
  CollectionLevel.listen =>
    'They can play it, and the playlists of yours in it.',
  CollectionLevel.change => 'They can also add, remove and move what’s in it.',
};

/// Who may see one of the person's collections and what they may do, set
/// in place on its page: one level for everyone, and anyone's own over it.
class CollectionSharing extends ConsumerStatefulWidget {
  const CollectionSharing({
    super.key,
    required this.collection,
    required this.onDone,
  });

  final Collection collection;
  final VoidCallback onDone;

  @override
  ConsumerState<CollectionSharing> createState() => _CollectionSharingState();
}

class _CollectionSharingState extends ConsumerState<CollectionSharing> {
  /// The person whose choices are open, if anyone's.
  String? _open;

  String get _id => widget.collection.id;

  Future<void> _change(Future<void> Function(CollectionEditor editor) change) {
    final messenger = ScaffoldMessenger.of(context);
    return attemptCollectionChange(messenger, () async {
      try {
        await change(ref.read(collectionEditorProvider));
      } finally {
        ref.invalidate(_sharingProvider(_id));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final sharing = ref.watch(_sharingProvider(_id));
    final body = switch (sharing) {
      AsyncData(value: (final people, final shares)) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.groups_outlined, size: 22),
              const SizedBox(width: Space.md),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 72),
                child: Text('Everyone', style: theme.textTheme.bodyMedium),
              ),
              const SizedBox(width: Space.sm),
              Expanded(
                child: _Levels(
                  chosen: shares.everyone,
                  onChosen: (level) =>
                      _change((editor) => editor.shareWithEveryone(_id, level)),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(34, Space.xs, 0, Space.xs),
            child: Text(
              _meaning(shares.everyone),
              style: theme.textTheme.bodySmall,
            ),
          ),
          if (people.isEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 34, top: Space.xs),
              child: Text(
                'Nobody else has an account on this server yet.',
                style: theme.textTheme.bodySmall,
              ),
            ),
          for (final person in people)
            _PersonRow(
              person: person,
              own: shares.people[person.id],
              everyone: shares.everyone,
              open: _open == person.id,
              onToggle: () =>
                  setState(() => _open = _open == person.id ? null : person.id),
              onChosen: (level) => _change(
                (editor) => editor.share(
                  _id,
                  person.id,
                  // The same as everyone's is everyone's.
                  level == shares.everyone ? null : level,
                ),
              ),
            ),
        ],
      ),
      AsyncError(:final error) => Text(
        '$error',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.error,
        ),
      ),
      _ => const SkeletonRows(
        count: 2,
        leading: SkeletonLeading.photo,
        trailing: false,
      ),
    };
    return Container(
      // As wide as its choices need, not the page.
      constraints: const BoxConstraints(maxWidth: 560),
      alignment: Alignment.topLeft,
      margin: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, Space.sm),
      padding: const EdgeInsets.fromLTRB(
        Space.lg,
        Space.xs,
        Space.sm,
        Space.md,
      ),
      decoration: BoxDecoration(
        color: colors.raised,
        borderRadius: BorderRadius.circular(Radii.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Who can see it',
                  style: theme.textTheme.titleSmall,
                ),
              ),
              TextButton(onPressed: widget.onDone, child: const Text('Done')),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: Space.sm),
            child: body,
          ),
        ],
      ),
    );
  }
}

/// A color for [name], the same each time and on every device: the one a
/// listen party shows them in.
Color _colorOf(String name) {
  var hash = 0;
  for (final unit in name.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return HSLColor.fromAHSL(1, (hash % 360).toDouble(), 0.45, 0.72).toColor();
}

/// Not shared, Listen or Change, side by side.
class _Levels extends StatelessWidget {
  const _Levels({required this.chosen, required this.onChosen});

  final CollectionLevel chosen;
  final ValueChanged<CollectionLevel> onChosen;

  @override
  Widget build(BuildContext context) => SegmentedButton<CollectionLevel>(
    showSelectedIcon: false,
    style: const ButtonStyle(
      visualDensity: VisualDensity.compact,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    segments: [
      for (final level in CollectionLevel.values)
        ButtonSegment(
          value: level,
          label: Text(level.label, maxLines: 1, overflow: TextOverflow.fade),
        ),
    ],
    selected: {chosen},
    onSelectionChanged: (chosen) => onChosen(chosen.single),
  );
}

/// Someone else on the server: their name and what they may do, which a
/// tap opens to change. A level of their own, over everyone's, is in the
/// accent.
class _PersonRow extends StatelessWidget {
  const _PersonRow({
    required this.person,
    required this.own,
    required this.everyone,
    required this.open,
    required this.onToggle,
    required this.onChosen,
  });

  final Person person;
  final CollectionLevel? own;
  final CollectionLevel everyone;
  final bool open;
  final VoidCallback onToggle;
  final ValueChanged<CollectionLevel> onChosen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final level = own ?? everyone;
    final color = own != null ? colors.accent : colors.textSecondary;
    final name = person.username;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.circular(Radii.cover),
            child: SizedBox(
              height: 40,
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 11,
                    backgroundColor: _colorOf(name),
                    child: Text(
                      name.isEmpty ? '?' : name.characters.first.toUpperCase(),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: Palette.onAccent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                  Text(
                    level.label,
                    style: theme.textTheme.bodySmall?.copyWith(color: color),
                  ),
                  Icon(
                    open ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: color,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.only(left: 34, bottom: Space.sm),
            child: _Levels(chosen: level, onChosen: onChosen),
          ),
      ],
    );
  }
}
