import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/artist/artist_screen.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/shell/sidebar_pins.dart';

/// The popular songs of [artist], as their page has them, as the queue
/// holds them.
Future<List<QueueItem>> _popularSongs(
  ProviderContainer container,
  ArtistPlace artist,
) async {
  final musicbrainzId = artist.musicbrainzId;
  final songs = musicbrainzId != null
      ? (await container.read(artistPageProvider(musicbrainzId).future)).popular
      : (await container.read(
          artistOnYoutubeMusicProvider(artist.catalogId!).future,
        )).popular;
  // Played from their page, as far as the player can tell.
  final playedFrom =
      'artist:${artist.musicbrainzId ?? artist.catalogId ?? artist.name}';
  return [
    for (final listed in songs)
      QueueItem.listed(listed, playedFrom: playedFrom),
  ];
}

/// What can be done with an artist where they are listed, without opening
/// their page: playing their popular songs, queueing them, radio of those
/// like them, and following them where whether they are followed is known.
List<MenuEntry> artistMenu(
  BuildContext context,
  WidgetRef ref,
  ArtistPlace artist, {
  bool? following,
}) {
  // Their songs and following are the server's doing.
  final online = ref.read(onlineProvider);
  final container = ProviderScope.containerOf(context, listen: false);
  final musicbrainzId = artist.musicbrainzId;
  final catalogId = artist.catalogId;
  return [
    MenuAction(
      'Play their popular songs',
      () async {
        final (:container, :messenger) = actingOf(context);
        try {
          final songs = await _popularSongs(container, artist);
          final played = await container
              .read(playbackProvider.notifier)
              .playFromStart(songs);
          if (!played) {
            messenger.showSnackBar(
              SnackBar(
                content: Text('Nothing by ${artist.name} can be played now.'),
              ),
            );
          }
        } on ServerException catch (error) {
          sayRefusal(messenger, error);
        }
      },
      icon: Icons.play_arrow_outlined,
      enabled: online,
    ),
    const MenuDivider(),
    ...queueEntries(
      context,
      ref,
      what: 'Popular songs by ${artist.name}',
      items: () => _popularSongs(container, artist),
      enabled: online,
    ),
    // Their radio is of those like them, whom MusicBrainz names.
    if (musicbrainzId != null)
      radioMenuItem(
        context,
        ref,
        ArtistSeed(musicbrainzId: musicbrainzId),
        title: artist.name,
      ),
    // One the catalog has: those the sidebar can list.
    if (catalogId != null)
      ...pinEntries(context, ref, Pin(PinKind.artist, catalogId)),
    if (following != null && (catalogId != null || musicbrainzId != null)) ...[
      const MenuDivider(),
      MenuAction(
        following ? 'Unfollow' : 'Follow',
        () async {
          final messenger = ScaffoldMessenger.of(context);
          final editor = container.read(libraryEditorProvider);
          try {
            if (following) {
              await editor.unfollow(catalogId!, musicbrainzId: musicbrainzId);
            } else {
              await editor.follow(
                catalogId: catalogId,
                musicbrainzId: musicbrainzId,
              );
            }
          } on ServerException catch (error) {
            sayRefusal(messenger, error);
          }
        },
        icon: following
            ? Icons.person_remove_outlined
            : Icons.person_add_alt_outlined,
        // One followed is in the catalog, by which they are let go.
        enabled: online && (!following || catalogId != null),
      ),
    ],
  ];
}
