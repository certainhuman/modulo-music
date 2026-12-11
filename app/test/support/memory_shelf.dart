import 'dart:async';

import 'package:modulo/offline/shelved_offline_store.dart';

/// Stands in for the browser's IndexedDB: what it keeps outlasts the store
/// that wrote it, as a page reloaded finds it again. It can be made to
/// fail as a private window's or a full one does.
class MemoryShelf implements DocumentShelf {
  final documents = <String, ShelvedDocument>{};
  String? owner;

  /// When set, it can't be opened, as where the browser keeps nothing.
  bool unavailable = false;

  /// When set, opening it never finishes.
  bool hangs = false;

  /// When set, nothing more fits: writing fails, as when the browser is
  /// out of room.
  bool full = false;

  /// How many times it was opened.
  int opened = 0;

  @override
  Future<Shelved> open() {
    opened++;
    if (hangs) return Completer<Shelved>().future;
    if (unavailable) {
      return Future.error(StateError('The operation is insecure.'));
    }
    return Future.value((documents: {...documents}, owner: owner));
  }

  @override
  Future<void> put(String name, ShelvedDocument document) async {
    if (full) throw StateError('QuotaExceededError');
    documents[name] = document;
  }

  @override
  Future<void> setOwner(String? owner) async {
    if (full) throw StateError('QuotaExceededError');
    this.owner = owner;
  }

  @override
  Future<void> remove(String name) async => documents.remove(name);

  @override
  Future<void> removeAll() async {
    documents.clear();
    owner = null;
  }
}
