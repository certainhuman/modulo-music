/// In a browser there are no local paths or temporary files.
library;

Stream<List<int>> openPath(String path) =>
    throw UnsupportedError('A browser reads no file by its path.');

int? sizeOfPath(String path) => null;

String? newScratchPath(String name) => null;

void removeScratch(String path) {}
