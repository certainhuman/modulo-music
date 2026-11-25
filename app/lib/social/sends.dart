import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/page_stack.dart';

/// What others on the server sent the signed-in person, the newest first:
/// from the server when it can be reached, and as each arrives over the
/// devices channel. Nothing while offline.
class SendsNotifier extends AsyncNotifier<List<Send>> {
  @override
  Future<List<Send>> build() async {
    final signedIn = ref.watch(
      sessionProvider.select((session) => session.value?.identity),
    );
    final online = ref.watch(onlineProvider);
    if (signedIn == null || !online) return const [];
    try {
      return await ref.watch(serverApiProvider).sends();
    } on ServerException {
      // A server from before sending, or one that refused: nothing sent.
      return const [];
    }
  }

  List<Send> get _now => state.value ?? const [];

  /// Takes in one just sent, as the devices channel tells of it. Returns
  /// it, or `null` for something this app cannot show.
  Send? heard(Object? json) {
    if (json is! Json) return null;
    final send = Send.fromJson(json);
    if (send == null) return null;
    state = AsyncData([
      send,
      for (final other in _now)
        if (other.id != send.id) other,
    ]);
    return send;
  }

  /// Opens what was sent: an album's or a playlist's page, or plays a
  /// song; and notes that it was opened.
  void open(Send send) {
    _seen(send);
    final Place? place = switch (send.kind) {
      SendKind.album => switch (send.album) {
        final album? => AlbumPlace(
          catalogId: album.id,
          musicbrainzId: album.musicbrainzId,
        ),
        null => null,
      },
      SendKind.playlist => switch (send.playlist) {
        final playlist? => PlaylistPlace(playlist.id),
        null => null,
      },
      SendKind.track => null,
    };
    if (place != null) {
      final section = ref.read(selectedDestinationProvider);
      ref.read(pageStacksProvider.notifier).push(section, place);
      return;
    }
    if (send.track case final track?) {
      unawaited(
        ref.read(playbackProvider.notifier).playList([
          QueueItem.listed(track),
        ], startAt: 0),
      );
    }
  }

  /// Puts away what was sent.
  Future<void> dismiss(Send send) async {
    state = AsyncData([
      for (final other in _now)
        if (other.id != send.id) other,
    ]);
    try {
      await ref.read(serverApiProvider).dismissSend(send.id);
    } on ServerException {
      // It goes on its own a month after it was sent.
    }
  }

  void _seen(Send send) {
    if (send.seen) return;
    state = AsyncData([
      for (final other in _now) other.id == send.id ? other.seenNow() : other,
    ]);
    unawaited(
      ref
          .read(serverApiProvider)
          .sendSeen(send.id)
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }
}

final sendsProvider = AsyncNotifierProvider<SendsNotifier, List<Send>>(
  SendsNotifier.new,
);
