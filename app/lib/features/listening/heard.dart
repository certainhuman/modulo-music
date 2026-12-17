import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/listening/heard_words.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// Whether the server says how often things were played, and can be asked
/// now: an older one cannot, and nothing of this shows then.
final listeningAvailableProvider = Provider<bool>(
  (ref) =>
      ref.watch(onlineProvider) &&
      (ref.watch(capabilitiesProvider).value?.listening ?? false),
);

/// Whether [id] is a track of the catalog's, rather than a song not added
/// yet, which stands under a name of its own until it is.
bool _inCatalog(String id) => !id.contains(':');

/// How often the signed-in person played a track, and when. `null` where
/// the server does not say, or could not be asked. Asked again once more
/// plays have reached the server.
final trackHeardProvider = FutureProvider.autoDispose.family<Plays?, String>((
  ref,
  trackId,
) async {
  if (!ref.watch(listeningAvailableProvider) || !_inCatalog(trackId)) {
    return null;
  }
  ref.watch(playsHeardProvider);
  try {
    return await ref.watch(serverApiProvider).trackHeard(trackId);
  } on ServerException {
    return null;
  }
});

/// The same of an album: its songs together, and each.
final albumHeardProvider = FutureProvider.autoDispose
    .family<AlbumPlays?, String>((ref, albumId) async {
      if (!ref.watch(listeningAvailableProvider)) return null;
      ref.watch(playsHeardProvider);
      try {
        return await ref.watch(serverApiProvider).albumHeard(albumId);
      } on ServerException {
        return null;
      }
    });

/// The same of an artist the catalog has, with the person's own most
/// played of theirs.
final artistHeardProvider = FutureProvider.autoDispose
    .family<ArtistPlays?, String>((ref, artistId) async {
      if (!ref.watch(listeningAvailableProvider)) return null;
      ref.watch(playsHeardProvider);
      try {
        return await ref.watch(serverApiProvider).artistHeard(artistId);
      } on ServerException {
        return null;
      }
    });

/// A page header's line of how often what it is of was played, [words].
/// Shown wherever the server counts plays, whether or not they are known
/// yet: its room is there from the first frame, one line at the size its
/// words will have, so nothing in the header moves when they come. It
/// stays empty for what was never played, rather than closing up then.
class HeaderHeardLine extends StatelessWidget {
  const HeaderHeardLine(this.words, {super.key});

  /// `null` until it is known, and for what was never played.
  final String? words;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall!;
    final words = this.words;
    return AnimatedOpacity(
      opacity: words == null ? 0 : 1,
      duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
      curve: Motion.enter,
      // The words are there to be read as soon as they are there.
      alwaysIncludeSemantics: true,
      child: Text(
        words ?? '',
        style: style,
        // As high empty as with its words, whatever their glyphs.
        strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// A song's own line, where the song is named: how often it was played,
/// and when it was [first] heard, or else when it was last played. Nothing
/// for a song never played, or where the server does not say.
class SongHeardLine extends ConsumerWidget {
  const SongHeardLine({
    super.key,
    required this.trackId,
    this.first = false,
    this.style,
    this.textAlign,
    this.padding = EdgeInsets.zero,
  });

  final String trackId;

  /// Whether it says when the song was first heard, as where it plays,
  /// rather than when it was last played, as in its menu.
  final bool first;
  final TextStyle? style;
  final TextAlign? textAlign;

  /// Around the line, where there is one.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final heard = ref.watch(trackHeardProvider(trackId)).value;
    if (heard == null || heard.plays == 0) return const SizedBox.shrink();
    final now = ref.watch(clockProvider)();
    return Padding(
      padding: padding,
      child: Text(
        first ? heardSince(heard, now) : heardLately(heard, now),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: textAlign,
        style:
            style ??
            Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: ModuloColors.of(context).textSecondary),
      ),
    );
  }
}
