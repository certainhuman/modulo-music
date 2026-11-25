import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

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
