import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// How often the server is asked how a fetch is going, while one is.
const fetchPollInterval = Duration(seconds: 2);

/// How long to leave it after the server could not say.
const _pauseAfterTrouble = Duration(seconds: 10);

/// How the server's fetching of audio stands for an album.
///
/// While any of the album's tracks is waiting for audio this asks again
/// every [fetchPollInterval], so whatever watches it sees the fetch move
/// along. It stops asking when nothing is waiting, and when nothing watches.
final albumFetchProvider = FutureProvider.autoDispose
    .family<AlbumFetch, String>((ref, albumId) async {
      void askAgainIn(Duration delay) {
        // Whatever was watching may have gone while the server answered.
        if (!ref.mounted) return;
        final timer = Timer(delay, ref.invalidateSelf);
        ref.onDispose(timer.cancel);
      }

      final AlbumFetch fetch;
      try {
        fetch = await ref.watch(serverApiProvider).albumFetch(albumId);
      } on SignedOutException {
        rethrow;
      } on ServerException {
        // One missed answer should not stop a fetch being followed.
        askAgainIn(_pauseAfterTrouble);
        rethrow;
      }
      if (fetch.waiting > 0) askAgainIn(fetchPollInterval);
      return fetch;
    });

/// How the server's fetching of audio stands for a playlist's tracks, as
/// [albumFetchProvider] for an album's.
final playlistFetchProvider = FutureProvider.autoDispose
    .family<AlbumFetch, String>((ref, playlistId) async {
      void askAgainIn(Duration delay) {
        if (!ref.mounted) return;
        final timer = Timer(delay, ref.invalidateSelf);
        ref.onDispose(timer.cancel);
      }

      final AlbumFetch fetch;
      try {
        fetch = await ref.watch(serverApiProvider).playlistFetch(playlistId);
      } on SignedOutException {
        rethrow;
      } on ServerException {
        askAgainIn(_pauseAfterTrouble);
        rethrow;
      }
      if (fetch.waiting > 0) askAgainIn(fetchPollInterval);
      return fetch;
    });
