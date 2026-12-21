import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:modulo/features/imports/export_reader.dart';
import 'package:web/web.dart' as web;

Future<List<ChosenFile>> chooseExport() async {
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = '.zip,.json,.csv'
    ..multiple = true
    ..setAttribute('hidden', '');
  final picked = Completer<void>();
  void finish(web.Event _) => picked.complete();
  input.addEventListener('change', finish.toJS);
  input.addEventListener('cancel', finish.toJS);
  input.addEventListener(
    'error',
    ((web.Event _) {
      picked.completeError(StateError('Could not choose an export.'));
    }).toJS,
  );
  web.document.body!.appendChild(input);
  try {
    input.click();
    await picked.future;
    final files = input.files!;
    return [for (var i = 0; i < files.length; i++) _chosen(files.item(i)!)];
  } finally {
    input.remove();
  }
}

ChosenFile _chosen(web.File file) {
  // Keep the original File for slicing. The server's content security policy
  // blocks the blob: URL request that file_selector uses to reopen a selection.
  Future<Uint8List> readRange(int start, int end) async {
    final buffer = await file.slice(start, end).arrayBuffer().toDart;
    return buffer.toDart.asUint8List();
  }

  return ChosenFile(
    name: file.name,
    size: file.size,
    readRange: readRange,
    open: () => Stream.fromFuture(readRange(0, file.size)),
  );
}
