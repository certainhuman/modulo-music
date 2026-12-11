import 'dart:async';
import 'dart:convert';

import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart' show Json;

/// A document as it is kept between visits: its JSON, and when it was last
/// written, in milliseconds since the epoch.
typedef ShelvedDocument = ({String json, double writtenMs});

/// What was kept between visits: the documents, by name, and whose they
/// are, if that was said.
typedef Shelved = ({Map<String, ShelvedDocument> documents, String? owner});

/// Where a web browser keeps the offline store's documents between visits.
/// Any of it may fail, as where the browser keeps nothing (a private window)
/// or has no room left.
abstract interface class DocumentShelf {
  /// Everything kept.
  Future<Shelved> open();

  /// Keeps [document] under [name], in place of what was there.
  Future<void> put(String name, ShelvedDocument document);

  /// Notes whose the documents are.
  Future<void> setOwner(String? owner);

  Future<void> remove(String name);

  /// Removes every document, and whose they are.
  Future<void> removeAll();
}

/// Keeps everything in memory, as [MemoryOfflineStore] does, and its
/// documents on a [DocumentShelf] as well, so that they are there again
/// the next time the app is opened: copies of pages, the queue, and what
/// waits to be sent to the server. Audio and pictures stay in memory only.
///
/// The documents are an account's, as [owner] says, which is asked as each
/// is written: those another account kept are dropped as the store opens,
/// as another account signing in drops them on a device. With nobody to
/// say, they stay.
///
/// Where the shelf can't be opened, or fails, the store carries on in
/// memory alone, saying so only in the log. Old copies of pages go as they
/// do elsewhere (see `removeOldPages`), so what is kept stays bounded.
class ShelvedOfflineStore extends MemoryOfflineStore {
  ShelvedOfflineStore(
    DocumentShelf? shelf, {
    String? Function()? owner,
    super.now,
    Duration openWait = const Duration(seconds: 5),
  }) : _owner = owner ?? _nobody {
    _ready = _open(shelf, openWait);
  }

  static String? _nobody() => null;

  final String? Function() _owner;

  /// Done once what was kept has been read, or could not be.
  late final Future<void> _ready;

  /// `null` until it is open, and for good where it could not be.
  DocumentShelf? _shelf;

  /// Whose the documents on the shelf were last said to be.
  String? _shelvedOwner;

  /// What is being written to the shelf, in order.
  Future<void> _writes = Future<void>.value();

  /// Whether a failure to write has been logged already.
  bool _failed = false;

  /// Done once everything asked of the shelf so far is done, or failed.
  Future<void> get settled async {
    await _ready;
    await _writes;
  }

  Future<void> _open(DocumentShelf? shelf, Duration wait) async {
    if (shelf == null) return;
    final Shelved kept;
    try {
      kept = await shelf.open().timeout(wait);
    } on Object catch (error) {
      log(
        'Nothing is kept between visits: the browser has nowhere to keep it',
        name: 'modulo.offline',
        error: error,
      );
      return;
    }
    _shelf = shelf;
    final owner = _owner();
    if (kept.owner != null && owner != null && kept.owner != owner) {
      // Another account's: not for this one to see.
      _write((shelf) => shelf.removeAll());
      return;
    }
    _shelvedOwner = kept.owner;
    for (final MapEntry(key: name, value: document) in kept.documents.entries) {
      final Object? json;
      try {
        json = jsonDecode(document.json);
      } on FormatException {
        continue;
      }
      if (json is! Json) continue;
      documents[name] = json;
      written[name] = DateTime.fromMillisecondsSinceEpoch(
        document.writtenMs.round(),
      );
    }
  }

  /// Has [write] done on the shelf after what was asked of it before, if
  /// there is one. A failure is logged, once, and otherwise passed over:
  /// the store goes on in memory.
  void _write(Future<void> Function(DocumentShelf shelf) write) {
    final shelf = _shelf;
    if (shelf == null) return;
    _writes = _writes
        .then((_) => write(shelf))
        .then<void>(
          (_) {},
          onError: (Object error) {
            if (_failed) return;
            _failed = true;
            log(
              'Could not keep a document between visits',
              name: 'modulo.offline',
              error: error,
            );
          },
        );
  }

  void _shelve(String name) {
    final document = documents[name];
    if (document == null) return;
    final owner = _owner();
    if (owner != null && owner != _shelvedOwner) {
      _shelvedOwner = owner;
      _write((shelf) => shelf.setOwner(owner));
    }
    final json = jsonEncode(document);
    final at = (written[name] ?? DateTime.now()).millisecondsSinceEpoch;
    _write((shelf) => shelf.put(name, (json: json, writtenMs: at.toDouble())));
  }

  @override
  Future<void> writeDocument(String name, Json document) async {
    await _ready;
    await super.writeDocument(name, document);
    _shelve(name);
  }

  @override
  Future<Json?> readDocument(String name) async {
    await _ready;
    return super.readDocument(name);
  }

  @override
  Future<void> removeDocument(String name) async {
    await _ready;
    await super.removeDocument(name);
    _write((shelf) => shelf.remove(name));
  }

  @override
  Future<Map<String, DateTime>> documentDates() async {
    await _ready;
    return super.documentDates();
  }

  @override
  Future<void> clear() async {
    await _ready;
    await super.clear();
    _shelvedOwner = null;
    _write((shelf) => shelf.removeAll());
  }

  @override
  Future<void> removeAllBut(bool Function(String name) keepDocument) async {
    await _ready;
    final before = {...documents.keys};
    await super.removeAllBut(keepDocument);
    for (final name in before.difference({...documents.keys})) {
      _write((shelf) => shelf.remove(name));
    }
  }
}
