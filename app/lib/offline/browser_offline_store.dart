import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:modulo/offline/shelved_offline_store.dart';
import 'package:web/web.dart' as web;

/// The offline store of a web browser, which has no folder for the app to
/// keep files in: documents are kept in the browser's IndexedDB between
/// visits, and the rest in memory (see [ShelvedOfflineStore]). A picture
/// handed to the browser to show beside what is playing is given a `blob:`
/// address of its own, which lasts until the picture goes.
class BrowserOfflineStore extends ShelvedOfflineStore {
  BrowserOfflineStore({super.owner}) : super(IndexedDbShelf());

  /// The `blob:` address of each picture given one, by key.
  final _addresses = <String, String>{};

  @override
  Future<Uri?> artFile(String key) async {
    final bytes = art[key];
    if (bytes == null) return null;
    final address = _addresses[key] ??= web.URL.createObjectURL(
      web.Blob(<web.BlobPart>[bytes.toJS].toJS),
    );
    return Uri.parse(address);
  }

  @override
  Future<void> writeArt(
    String key,
    Uint8List bytes, {
    bool kept = false,
  }) async {
    // The old address shows the old picture.
    _forget(key);
    await super.writeArt(key, bytes, kept: kept);
  }

  @override
  Future<void> removeArt(String key) async {
    _forget(key);
    await super.removeArt(key);
  }

  @override
  Future<void> trimArt(int maxBytes) async {
    await super.trimArt(maxBytes);
    for (final key in [..._addresses.keys]) {
      if (!art.containsKey(key)) _forget(key);
    }
  }

  @override
  Future<void> clear() async {
    await super.clear();
    for (final key in [..._addresses.keys]) {
      _forget(key);
    }
  }

  @override
  Future<void> removeAllBut(bool Function(String name) keepDocument) async {
    await super.removeAllBut(keepDocument);
    for (final key in [..._addresses.keys]) {
      if (!art.containsKey(key)) _forget(key);
    }
  }

  /// Lets the browser free the picture behind [key]'s address.
  void _forget(String key) {
    final address = _addresses.remove(key);
    if (address != null) web.URL.revokeObjectURL(address);
  }
}

/// A document as IndexedDB holds it.
extension type _Kept._(JSObject _) implements JSObject {
  external factory _Kept({String json, double written});

  /// As read back, checked before it is trusted: a record of another kind
  /// could be there.
  external JSAny? get json;
  external JSAny? get written;
}

/// The store's documents in the browser's IndexedDB: one database for the
/// app's address, with a record for each document by its name, and whose
/// they are in another.
class IndexedDbShelf implements DocumentShelf {
  static const _database = 'modulo-offline';
  static const _documents = 'documents';
  static const _about = 'about';
  static const _owner = 'owner';

  web.IDBDatabase? _open;

  @override
  Future<Shelved> open() async {
    final request = web.window.indexedDB.open(_database, 1);
    request.onupgradeneeded = ((web.Event _) {
      final database = request.result! as web.IDBDatabase;
      for (final name in [_documents, _about]) {
        if (!database.objectStoreNames.contains(name)) {
          database.createObjectStore(name);
        }
      }
    }).toJS;
    final database = (await _answer(request))! as web.IDBDatabase;
    // Another tab of a later version wants it: let go, and keep nothing
    // more here.
    database.onversionchange = ((web.Event _) {
      database.close();
      _open = null;
    }).toJS;
    _open = database;
    final transaction = database.transaction(
      [_documents.toJS, _about.toJS].toJS,
      'readonly',
    );
    final documents = transaction.objectStore(_documents);
    final names = _answer(documents.getAllKeys());
    final values = _answer(documents.getAll());
    final owner = _answer(transaction.objectStore(_about).get(_owner.toJS));
    final keys = (await names)! as JSArray<JSAny?>;
    final kept = (await values)! as JSArray<JSAny?>;
    final said = await owner;
    final found = <String, ShelvedDocument>{};
    for (var index = 0; index < keys.length && index < kept.length; index++) {
      final name = keys[index];
      final value = kept[index];
      if (!name.isA<JSString>() || !value.isA<JSObject>()) continue;
      final document = value as _Kept;
      if (!document.json.isA<JSString>() || !document.written.isA<JSNumber>()) {
        continue;
      }
      found[(name as JSString).toDart] = (
        json: (document.json as JSString).toDart,
        writtenMs: (document.written as JSNumber).toDartDouble,
      );
    }
    return (
      documents: found,
      owner: said.isA<JSString>() ? (said as JSString).toDart : null,
    );
  }

  @override
  Future<void> put(String name, ShelvedDocument document) => _change(
    _documents,
    (store) => store.put(
      _Kept(json: document.json, written: document.writtenMs),
      name.toJS,
    ),
  );

  @override
  Future<void> setOwner(String? owner) => _change(
    _about,
    (store) => owner == null
        ? store.delete(_owner.toJS)
        : store.put(owner.toJS, _owner.toJS),
  );

  @override
  Future<void> remove(String name) =>
      _change(_documents, (store) => store.delete(name.toJS));

  @override
  Future<void> removeAll() async {
    await _change(_documents, (store) => store.clear());
    await _change(_about, (store) => store.clear());
  }

  /// Does [change] to the object store [name], and waits until it is
  /// written: a browser out of room says so only then.
  Future<void> _change(
    String name,
    web.IDBRequest Function(web.IDBObjectStore store) change,
  ) {
    final database = _open;
    if (database == null) {
      return Future.error(StateError('The database was let go.'));
    }
    final transaction = database.transaction(name.toJS, 'readwrite');
    final done = Completer<void>();
    void failed(web.Event _) {
      if (done.isCompleted) return;
      done.completeError(
        StateError(transaction.error?.message ?? 'It was not written.'),
      );
    }

    transaction
      ..oncomplete = ((web.Event _) {
        if (!done.isCompleted) done.complete();
      }).toJS
      ..onerror = failed.toJS
      ..onabort = failed.toJS;
    change(transaction.objectStore(name));
    return done.future;
  }

  /// What [request] gives, once it does.
  static Future<JSAny?> _answer(web.IDBRequest request) {
    final done = Completer<JSAny?>();
    request
      ..onsuccess = ((web.Event _) {
        if (!done.isCompleted) done.complete(request.result);
      }).toJS
      ..onerror = ((web.Event event) {
        // Handled here, rather than passed on to the page.
        event.preventDefault();
        if (!done.isCompleted) {
          done.completeError(
            StateError(request.error?.message ?? 'It could not be read.'),
          );
        }
      }).toJS;
    return done.future;
  }
}
