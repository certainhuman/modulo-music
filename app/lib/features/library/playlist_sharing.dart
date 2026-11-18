import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/widgets/skeleton.dart';

/// How a playlist is shared with one person.
enum ShareLevel {
  none('Not shared'),
  listen('Can listen'),
  change('Can change');

  const ShareLevel(this.label);

  final String label;
}

/// Everyone else on the server, and how the playlist is shared with each.
final _sharingProvider = FutureProvider.autoDispose
    .family<List<(Person, ShareLevel)>, String>((ref, playlistId) async {
      final api = ref.watch(serverApiProvider);
      final people = await api.people();
      final shares = {
        for (final share in await api.playlistShares(playlistId))
          share.accountId: share.canEdit
              ? ShareLevel.change
              : ShareLevel.listen,
      };
      return [
        for (final person in people)
          (person, shares[person.id] ?? ShareLevel.none),
      ];
    });

/// Lets the owner of a playlist choose who else may listen to it, or change
/// it too.
Future<void> showShareDialog(BuildContext context, Playlist playlist) =>
    showDialog<void>(
      context: context,
      builder: (_) => _ShareDialog(playlist: playlist),
    );

class _ShareDialog extends ConsumerWidget {
  const _ShareDialog({required this.playlist});

  final Playlist playlist;

  Future<void> _set(
    BuildContext context,
    WidgetRef ref,
    Person person,
    ShareLevel level,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(playlistEditorProvider)
          .share(playlist.id, person.id, level);
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    }
    ref.invalidate(_sharingProvider(playlist.id));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sharing = ref.watch(_sharingProvider(playlist.id));
    return AlertDialog(
      title: Text('Share "${playlist.name}"'),
      content: SizedBox(
        width: 420,
        child: switch (sharing) {
          AsyncData(:final value) when value.isEmpty => const Text(
            'Nobody else has an account on this server yet.',
          ),
          AsyncData(:final value) => ListView(
            shrinkWrap: true,
            children: [
              const Text(
                'Those who can change it can add, remove and move tracks. '
                'Only you can rename or delete it.',
              ),
              const SizedBox(height: 8),
              for (final (person, level) in value)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.person),
                  title: Text(person.username),
                  trailing: DropdownButton<ShareLevel>(
                    value: level,
                    items: [
                      for (final choice in ShareLevel.values)
                        DropdownMenuItem(
                          value: choice,
                          child: Text(choice.label),
                        ),
                    ],
                    onChanged: (choice) {
                      if (choice != null && choice != level) {
                        _set(context, ref, person, choice);
                      }
                    },
                  ),
                ),
            ],
          ),
          AsyncError(:final error) => Text('$error'),
          _ => const SkeletonRows(
            count: 2,
            leading: SkeletonLeading.photo,
            trailing: false,
          ),
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
