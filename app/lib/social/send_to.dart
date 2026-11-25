import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/social/people.dart';

/// Whether [trackId] is a track of the catalog, which can be sent: a song
/// not yet added (`recording:`, `link:`) cannot.
bool canSendTrack(String trackId) => !trackId.contains(':');

/// The menu entry that sends [title], the [kind] with [id], to someone.
PopupMenuItem<VoidCallback> sendToMenuItem(
  BuildContext context,
  WidgetRef ref, {
  required SendKind kind,
  required String id,
  required String title,
}) => PopupMenuItem(
  enabled: ref.read(onlineProvider),
  value: () => showSendTo(context, kind: kind, id: id, title: title),
  child: const Text('Send to…'),
);

/// Asks whom to send [title] to, from everyone else on the server, and
/// sends it to whoever is tapped, saying so. A playlist sent is shared
/// with them too.
Future<void> showSendTo(
  BuildContext context, {
  required SendKind kind,
  required String id,
  required String title,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final api = ProviderScope.containerOf(context).read(serverApiProvider);
  void say(String message) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  final person = await showModalBottomSheet<Person>(
    context: context,
    showDragHandle: true,
    builder: (context) => _PersonPicker(title: title),
  );
  if (person == null) return;
  try {
    await api.send(kind, id, [person.id]);
    say('Sent "$title" to ${person.username}.');
  } on ServerException catch (error) {
    say(error.message);
  }
}

class _PersonPicker extends ConsumerWidget {
  const _PersonPicker({required this.title});

  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final people = ref.watch(peopleProvider);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Send "$title" to',
              style: theme.textTheme.titleMedium,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: switch (people) {
                AsyncData(value: []) => const [
                  ListTile(
                    title: Text('Nobody else has an account on this server.'),
                  ),
                ],
                AsyncData(value: final people) => [
                  for (final person in people)
                    ListTile(
                      leading: const Icon(Icons.person_outline),
                      title: Text(person.username),
                      onTap: () => Navigator.of(context).pop(person),
                    ),
                ],
                AsyncError() => const [
                  ListTile(
                    title: Text("Who is on the server can't be found now."),
                  ),
                ],
                _ => const [
                  Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                ],
              },
            ),
          ),
        ],
      ),
    );
  }
}
