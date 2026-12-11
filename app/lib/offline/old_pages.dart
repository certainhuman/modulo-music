import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/playback_controller.dart' show clockProvider;

/// How long the copy of a page looked at but not saved stays on the
/// device. Online, every page is asked for again when it opens, so the
/// copy only serves without the server.
const pagesKeptFor = Duration(days: 7);

/// Removes the copies of pages (albums, playlists and lyrics) last written
/// [pagesKeptFor] or more before [now], but for those of the library's
/// albums, of the playlists listed, of what is downloaded, and the lyrics
/// of the songs kept to play next. Returns how many went.
Future<int> removeOldPages(OfflineStore store, DateTime now) async {
  final kept = {
    ...await LibraryRepository.savedPages(store),
    ...await Downloads.keptDocuments(store),
    ...await SongCache.keptDocuments(store),
  };
  var removed = 0;
  for (final MapEntry(key: name, value: written)
      in (await store.documentDates()).entries) {
    if (!LibraryRepository.isPage(name) || kept.contains(name)) continue;
    if (now.difference(written) < pagesKeptFor) continue;
    await store.removeDocument(name);
    removed++;
  }
  return removed;
}

/// Removes old copies of pages, see [removeOldPages]: when it is made, as
/// the app's shell does once signed in, and once a day from then on while
/// the app runs.
class OldPages {
  OldPages(this._ref) {
    unawaited(_run());
  }

  static const every = Duration(days: 1);

  final Ref _ref;
  Timer? _next;
  bool _disposed = false;

  Future<void> _run() async {
    try {
      final removed = await removeOldPages(
        _ref.read(offlineStoreProvider),
        _ref.read(clockProvider)(),
      );
      if (removed > 0) {
        log('Removed $removed old pages', name: 'modulo.offline');
      }
    } on Object catch (error) {
      log('Could not remove old pages', name: 'modulo.offline', error: error);
    }
    if (_disposed) return;
    _next = Timer(every, () => unawaited(_run()));
  }

  void dispose() {
    _disposed = true;
    _next?.cancel();
  }
}

/// Created while signed in, by the app's shell.
final oldPagesProvider = Provider<OldPages>((ref) {
  final pages = OldPages(ref);
  ref.onDispose(pages.dispose);
  return pages;
});
