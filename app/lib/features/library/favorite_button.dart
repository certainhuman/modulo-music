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
/// copy of it then, as of every favorite.
class FoundFavoriteButton extends ConsumerStatefulWidget {
  const FoundFavoriteButton({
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
  ConsumerState<FoundFavoriteButton> createState() =>
      _FoundFavoriteButtonState();
}

class _FoundFavoriteButtonState extends ConsumerState<FoundFavoriteButton> {
  bool _busy = false;

  Future<void> _toggle() async {
    final messenger = ScaffoldMessenger.of(context);
    final favorites = ref.read(favoritesProvider.notifier);
    final id = widget.trackId;
    final listed = id == null
        ? null
        : (ref.read(favoritesProvider).value ?? const <ListedTrack>[])
              .where((listed) => listed.track.id == id)
              .firstOrNull;
    setState(() => _busy = true);
    try {
      await favorites.toggle(listed ?? await widget.obtain());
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
    final isFavorite =
        id != null &&
        ref.watch(favoriteIdsProvider.select((ids) => ids.contains(id)));
    if (_busy) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: SmallSpinner(size: 20),
      );
    }
    return RevealOnRowHover(
      always: isFavorite,
      child: IconButton(
        tooltip: isFavorite ? 'Remove from favorites' : 'Add to favorites',
        visualDensity: VisualDensity.compact,
        isSelected: isFavorite,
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

/// A heart that makes a track a favorite, or no longer one.
class FavoriteButton extends ConsumerWidget {
  const FavoriteButton({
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
      await ref.read(favoritesProvider.notifier).toggle(track);
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isFavorite = ref.watch(
      favoriteIdsProvider.select((ids) => ids.contains(track.track.id)),
    );
    // In a row, a heart that is not filled in waits to be pointed at.
    return RevealOnRowHover(
      always: isFavorite,
      child: IconButton(
        tooltip: isFavorite ? 'Remove from favorites' : 'Add to favorites',
        iconSize: iconSize,
        visualDensity: forThumb
            ? VisualDensity.standard
            : VisualDensity.compact,
        isSelected: isFavorite,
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
