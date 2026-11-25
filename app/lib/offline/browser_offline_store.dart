import 'dart:js_interop';
import 'dart:typed_data';

import 'package:modulo/offline/offline_store.dart';
import 'package:web/web.dart' as web;

/// Keeps everything in memory, since a web browser has no folder for the
/// app to keep files in. A picture handed to the browser to show beside
/// what is playing is given a `blob:` address of its own, which lasts until
/// the picture goes.
class BrowserOfflineStore extends MemoryOfflineStore {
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
