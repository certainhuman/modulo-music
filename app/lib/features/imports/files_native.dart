/// Files on this device, for reading an export: where a file is read from
/// by its path, and where a large one inside a zip is unpacked to be read
/// as a stream.
library;

import 'dart:io';

/// The file at [path], read as it comes.
Stream<List<int>> openPath(String path) => File(path).openRead();

/// How large the file at [path] is, if it can be told.
int? sizeOfPath(String path) {
  try {
    return File(path).lengthSync();
  } on FileSystemException {
    return null;
  }
}

var _scratch = 0;

/// A path nothing is at yet, in the system's temporary folder, to unpack
/// something called [name] to. `null` where files cannot be made.
String? newScratchPath(String name) {
  final safe = name.replaceAll(RegExp('[^A-Za-z0-9._-]'), '_');
  return '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'modulo-import-$pid-${_scratch++}-$safe';
}

/// Removes what [newScratchPath] gave a place to, if it is there.
void removeScratch(String path) {
  try {
    File(path).deleteSync();
  } on FileSystemException {
    // Still open, or gone already: the system clears its temporary folder.
  }
}
