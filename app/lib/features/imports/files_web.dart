/// In a browser there are no paths: a chosen file is read from memory, and
/// nothing is unpacked to disk.
library;

Stream<List<int>> openPath(String path) =>
    throw UnsupportedError('A browser reads no file by its path.');

int? sizeOfPath(String path) => null;

String? newScratchPath(String name) => null;

void removeScratch(String path) {}
