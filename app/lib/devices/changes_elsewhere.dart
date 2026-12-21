import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/features/artist/artist_screen.dart';
import 'package:modulo/features/collections/collections_state.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/sidebar_pins.dart';

/// What changed elsewhere in what this device shows of the library: on the
/// account's other devices, or, for a playlist or collection shared, by
/// someone else. The server tells of each over the devices channel, which
/// [PlaybackSync] passes on, and as the channel opens again, of what
/// changed while it was closed, as on a phone at rest. What each changes is
/// asked of the server again, where it is shown, in place.
///
/// The changes it tells of are the favorites, the library's albums and the
/// artists followed, a playlist, a collection, and the pins. A server from
/// before tells of none, and the lists are as fresh as when last looked at.
class ChangesElsewhere {
  ChangesElsewhere(this._ref);

  /// How long changes are gathered before what they change is asked for
  /// again: many told of at once, as when songs dropped on the favorites
  /// elsewhere are each sent, are asked for once.
  static const gather = Duration(milliseconds: 300);

  final Ref _ref;

  /// Where the changes told of are up to, as the server last said: given
  /// back as the channel opens again (see [since]), for it to say what
  /// was missed meanwhile. `null` until a server that tells of them says.
  String? _at;

  /// What changed, gathered for [gather].
  final _gathered = <({String what, String? id})>{};

  /// The server could not say what was missed, as one started again since
  /// cannot: everything is asked for again.
  bool _everything = false;

  Timer? _soon;
  bool _disposed = false;

  /// Where the changes this device was told of are up to, for the server
  /// to say what it missed as the channel opens again: unless the server
  /// is known to tell of none.
  String? get since {
    final capabilities = _ref.read(capabilitiesProvider).value;
    if (capabilities != null && !capabilities.changes) return null;
    return _at;
  }

  /// The server welcomed this device with where the changes are up to,
  /// [changes], and what it missed since it last said, if it can say.
  void welcomed(Object? changes) {
    if (changes is! Json) {
      // A server from before, which tells of none.
      _at = null;
      return;
    }
    _at = changes['at'] as String?;
    if (changes['everything'] == true) {
      _everything = true;
      _gatherSoon();
      return;
    }
    for (final missed in changes['missed'] as List<dynamic>? ?? const []) {
      _note(missed);
    }
  }

  /// The server told of a change, in [frame].
  void heard(Json frame) {
    if (frame['at'] case final String at) _at = at;
    _note(frame);
  }

  void _note(Object? change) {
    if (change is! Json) return;
    final what = change['what'];
    if (what is! String) return;
    _gathered.add((what: what, id: change['id'] as String?));
    _gatherSoon();
  }

  void _gatherSoon() => _soon ??= Timer(gather, _askAgain);

  void _askAgain() {
    _soon = null;
    if (_disposed) return;
    final changes = {..._gathered};
    final everything = _everything;
    _gathered.clear();
    _everything = false;
    if (everything) {
      // As when the app comes back online: all that is shown from the
      // library is asked for again as it is next shown.
      _ref.invalidate(libraryRepositoryProvider);
      _libraryChanged();
      return;
    }
    for (final (:what, :id) in changes) {
      switch (what) {
        case 'favorites':
          if (_ref.read(favoritesProvider.exists)) {
            _ref.read(favoritesProvider.notifier).changedElsewhere();
          }
        case 'library':
          _libraryChanged();
        case 'pins':
          _ref.invalidate(sidebarPinsProvider);
        case 'playlist':
          _ref
            ..invalidate(playlistsProvider)
            // Collections show their playlists' names and covers.
            ..invalidate(collectionProvider);
          if (id != null) {
            _ref.invalidate(playlistProvider(id));
            _pinned(Pin(PinKind.playlist, id));
          }
        case 'collection':
          _ref.invalidate(collectionsProvider);
          if (id != null) {
            _ref.invalidate(collectionProvider(id));
            _pinned(Pin(PinKind.collection, id));
          }
        // Something a newer server tells of.
        default:
      }
    }
  }

  /// The albums, and so the songs, and the artists followed changed.
  void _libraryChanged() {
    final marks = _ref.read(libraryChangesProvider);
    _ref
      ..invalidate(albumsProvider)
      ..invalidate(songsProvider)
      ..invalidate(songPagesProvider)
      ..invalidate(libraryArtistsProvider)
      // An artist's page says whether they are followed.
      ..invalidate(artistPageProvider);
    if (marks.isEmpty) return;
    // What was changed here counts until the library is fetched again,
    // which has it: after that, the library as fetched counts, with what
    // was changed elsewhere since.
    unawaited(
      _ref.read(albumsProvider.future).then((_) {
        if (!_disposed) {
          _ref.read(libraryChangesProvider.notifier).forget(marks);
        }
      }, onError: (Object _) {}),
    );
  }

  /// Has the pins asked for again if [pin] is among them: taken away with
  /// what it is of, or shown with a new name.
  void _pinned(Pin pin) {
    if (!_ref.read(sidebarPinsProvider.exists)) return;
    if (_ref.read(sidebarPinsProvider).value?.contains(pin) ?? false) {
      _ref.invalidate(sidebarPinsProvider);
    }
  }

  void dispose() {
    _disposed = true;
    _soon?.cancel();
  }
}

/// What changed elsewhere, as [PlaybackSync] hears of it. Made again for
/// whoever signs in, as where the changes are up to is theirs.
final changesElsewhereProvider = Provider<ChangesElsewhere>((ref) {
  ref.watch(serverApiProvider);
  final changes = ChangesElsewhere(ref);
  ref.onDispose(changes.dispose);
  return changes;
});
