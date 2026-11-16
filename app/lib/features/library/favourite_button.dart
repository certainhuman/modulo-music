import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';

/// A heart that makes a track a favourite, or no longer one.
class FavouriteButton extends ConsumerWidget {
  const FavouriteButton({super.key, required this.track, this.iconSize});

  final ListedTrack track;
  final double? iconSize;

  Future<void> _toggle(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(favouritesProvider.notifier).toggle(track);
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isFavourite = ref.watch(
      favouriteIdsProvider.select((ids) => ids.contains(track.track.id)),
    );
    final online = ref.watch(onlineProvider);
    return IconButton(
      tooltip: isFavourite ? 'Remove from favourites' : 'Add to favourites',
      iconSize: iconSize,
      visualDensity: VisualDensity.compact,
      isSelected: isFavourite,
      icon: const Icon(Icons.favorite_border),
      selectedIcon: Icon(
        Icons.favorite,
        color: Theme.of(context).colorScheme.primary,
      ),
      // Favourites are kept on the server, so changing them needs it.
      onPressed: online ? () => _toggle(context, ref) : null,
    );
  }
}
