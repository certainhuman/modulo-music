import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';

/// Plays a playlist, or the favourite songs at [place], from the first of
/// its songs that can be played, without opening it: as its cover's button
/// does. [name] is what it is called, to say if none of it can be.
Future<void> playPlaylist(
  BuildContext context,
  WidgetRef ref,
  Place place, {
  required String name,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final List<ListedTrack> songs;
  try {
    songs = switch (place) {
      PlaylistPlace(:final id) => [
        for (final entry in (await ref.read(
          playlistProvider(id).future,
        )).entries)
          entry.listed,
      ],
      _ => await ref.read(favouritesProvider.future),
    };
  } on ServerException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(error.message)));
    return;
  }
  final played = await ref.read(playbackProvider.notifier).playFromStart([
    for (final listed in songs)
      QueueItem.listed(listed, playedFrom: playedFromTag(place)),
  ]);
  if (!played) {
    messenger.showSnackBar(
      SnackBar(content: Text('Nothing in "$name" can be played now.')),
    );
  }
}

/// Downloads the playlist to this device: what of it the server has audio
/// for now, and the rest as it arrives, the server being asked to get it.
/// A playlist the person sees is theirs or shared with them, so kept on the
/// server already.
Future<void> downloadPlaylist(Acting acting, PlaylistDetail playlist) async {
  final downloads = acting.container.read(downloadsProvider.notifier);
  await downloads.keepPlaylist(playlist);
  if (playlist.entries.every((entry) => entry.listed.track.isPlayable)) return;
  if (await keepPlaylistOnServer(acting, playlist.playlist.id)) {
    downloads.followFetch(playlistId: playlist.playlist.id);
  }
}

/// Has the server keep copies of the playlist's tracks that stream, or get
/// audio for those without any where it cannot stream. Says why not, and
/// returns `false`, if it will not.
Future<bool> keepPlaylistOnServer(Acting acting, String playlistId) async {
  try {
    await acting.container
        .read(serverApiProvider)
        .requestPlaylistFetch(playlistId);
  } on ServerException catch (error) {
    sayRefusal(acting.messenger, error);
    return false;
  }
  acting.container.invalidate(playlistFetchProvider(playlistId));
  return true;
}
