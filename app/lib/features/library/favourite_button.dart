import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/widgets/track_row.dart';

/// A heart for a song found in a search, which the catalog may not have
/// yet: hearting it first brings it in as [obtain] does. The server keeps a
/// copy of it then, as of every favourite.
class FoundFavouriteButton extends ConsumerStatefulWidget {
  const FoundFavouriteButton({
    super.key,
    required this.trackId,
    required this.title,
    required this.obtain,
  });

  /// The catalog's track, if it has the song already.
  final String? trackId;

  /// The song's title, for messages.
  final String title;

  /// Brings the song into the catalog, if it is not there, and lists it.
  final Future<ListedTrack> Function() obtain;

  @override
  ConsumerState<FoundFavouriteButton> createState() =>
      _FoundFavouriteButtonState();
}

class _FoundFavouriteButtonState extends ConsumerState<FoundFavouriteButton> {
  bool _busy = false;

  Future<void> _toggle() async {
    final messenger = ScaffoldMessenger.of(context);
    final favourites = ref.read(favouritesProvider.notifier);
    final id = widget.trackId;
    final listed = id == null
        ? null
        : (ref.read(favouritesProvider).value ?? const <ListedTrack>[])
              .where((listed) => listed.track.id == id)
              .firstOrNull;
    setState(() => _busy = true);
    try {
      await favourites.toggle(listed ?? await widget.obtain());
    } on ServerException catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Could not change "${widget.title}". ${error.message}'),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.trackId;
    final isFavourite =
        id != null &&
        ref.watch(favouriteIdsProvider.select((ids) => ids.contains(id)));
    if (_busy) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: SmallSpinner(size: 20),
      );
    }
    return RevealOnRowHover(
      always: isFavourite,
      child: IconButton(
        tooltip: isFavourite ? 'Remove from favourites' : 'Add to favourites',
        visualDensity: VisualDensity.compact,
        isSelected: isFavourite,
        icon: const Icon(Icons.favorite_border),
        selectedIcon: Icon(
          Icons.favorite,
          color:
              ArtColorsScope.of(context)?.accent ??
              Theme.of(context).colorScheme.primary,
        ),
        onPressed: _toggle,
      ),
    );
  }
}

/// A heart that makes a track a favourite, or no longer one.
class FavouriteButton extends ConsumerWidget {
  const FavouriteButton({
    super.key,
    required this.track,
    this.iconSize,
    this.forThumb = false,
  });

  final ListedTrack track;
  final double? iconSize;

  /// As large as a thumb needs, as in a phone's player, rather than as
  /// close as a row's.
  final bool forThumb;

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
    // In a row, a heart that is not filled in waits to be pointed at.
    return RevealOnRowHover(
      always: isFavourite,
      child: IconButton(
        tooltip: isFavourite ? 'Remove from favourites' : 'Add to favourites',
        iconSize: iconSize,
        visualDensity: forThumb
            ? VisualDensity.standard
            : VisualDensity.compact,
        isSelected: isFavourite,
        icon: const Icon(Icons.favorite_border),
        selectedIcon: Icon(
          Icons.favorite,
          color:
              ArtColorsScope.of(context)?.accent ??
              Theme.of(context).colorScheme.primary,
        ),
        // Without the server, the change waits on the device until it can
        // be sent.
        onPressed: () => _toggle(context, ref),
      ),
    );
  }
}
