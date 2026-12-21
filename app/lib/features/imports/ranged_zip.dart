import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Reads the bytes from [start] up to, but excluding, [end].
typedef ReadRange = Future<Uint8List> Function(int start, int end);

/// A ZIP entry whose contents are fetched only when opened.
final class RangedZipEntry {
  RangedZipEntry._(
    this.name,
    this.size,
    this._offset,
    this._compressedSize,
    this._method,
    this._flags,
    this._read,
  );

  final String name;
  final int size;
  final int _offset;
  final int _compressedSize;
  final int _method;
  final int _flags;
  final ReadRange _read;

  Stream<List<int>> open() async* {
    if (_flags & 1 != 0) {
      throw const FormatException('Encrypted ZIP entry.');
    }
    final header = ByteData.sublistView(await _read(_offset, _offset + 30));
    if (_u32(header, 0) != 0x04034b50) {
      throw const FormatException('Invalid ZIP local header.');
    }
    final start = _offset + 30 + _u16(header, 26) + _u16(header, 28);
    // The directory supplies the size even if the writer used a data descriptor.
    final compressed = await _read(start, start + _compressedSize);
    final bytes = switch (_method) {
      0 => compressed,
      8 => const ZLibDecoder().decodeBytes(compressed, raw: true),
      12 => BZip2Decoder().decodeBytes(compressed),
      _ => throw const FormatException('Unsupported ZIP compression.'),
    };
    if (bytes.length != size) {
      throw const FormatException('Incorrect ZIP entry size.');
    }
    yield bytes;
  }
}

/// Reads the directory of a single ZIP or ZIP64 file without fetching its
/// entries. Browsers can supply slices of the original file.
Future<List<RangedZipEntry>> readZipDirectory(
  int length,
  ReadRange readRange,
) async {
  Future<Uint8List> read(int start, int end) async {
    if (start < 0 || end < start || end > length) {
      throw const FormatException('ZIP range outside file.');
    }
    if (start == end) return Uint8List(0);
    final bytes = await readRange(start, end);
    if (bytes.length != end - start) {
      throw const FormatException('Incomplete ZIP range.');
    }
    return bytes;
  }

  const endSize = 22;
  var endOffset = length - endSize;
  var end = ByteData.sublistView(await read(endOffset, length));
  if (_u32(end, 0) != 0x06054b50 || _u16(end, 20) != 0) {
    // A ZIP comment can follow the end record.
    final start = math.max(0, endOffset - 0xffff);
    final tail = await read(start, length);
    final data = ByteData.sublistView(tail);
    var index = tail.length - endSize;
    while (index >= 0 &&
        (_u32(data, index) != 0x06054b50 ||
            index + endSize + _u16(data, index + 20) != tail.length)) {
      index--;
    }
    if (index < 0) throw const FormatException('Missing ZIP end record.');
    endOffset = start + index;
    end = ByteData.sublistView(tail, index, index + endSize);
  }

  if (_u16(end, 4) != 0 || _u16(end, 6) != 0) {
    throw const FormatException('Multi-disk ZIP.');
  }
  var count = _u16(end, 10);
  var directorySize = _u32(end, 12);
  var directoryOffset = _u32(end, 16);
  if (count == 0xffff ||
      directorySize == 0xffffffff ||
      directoryOffset == 0xffffffff) {
    final locator = ByteData.sublistView(await read(endOffset - 20, endOffset));
    if (_u32(locator, 0) != 0x07064b50 ||
        _u32(locator, 4) != 0 ||
        _u32(locator, 16) != 1) {
      throw const FormatException('Invalid ZIP64 locator.');
    }
    final zip64Offset = _u64(locator, 8);
    final zip64 = ByteData.sublistView(
      await read(zip64Offset, zip64Offset + 56),
    );
    if (_u32(zip64, 0) != 0x06064b50 ||
        _u32(zip64, 16) != 0 ||
        _u32(zip64, 20) != 0 ||
        _u64(zip64, 24) != _u64(zip64, 32)) {
      throw const FormatException('Invalid ZIP64 end record.');
    }
    count = _u64(zip64, 32);
    directorySize = _u64(zip64, 40);
    directoryOffset = _u64(zip64, 48);
    endOffset = zip64Offset;
  } else if (_u16(end, 8) != count) {
    throw const FormatException('Multi-disk ZIP.');
  }
  if (directoryOffset + directorySize > endOffset ||
      count > directorySize ~/ 46) {
    throw const FormatException('Invalid ZIP directory size.');
  }
  final bytes = await read(directoryOffset, directoryOffset + directorySize);
  final directory = ByteData.sublistView(bytes);
  final entries = <String, RangedZipEntry>{};
  var cursor = 0;
  for (var i = 0; i < count; i++) {
    if (cursor + 46 > bytes.length || _u32(directory, cursor) != 0x02014b50) {
      throw const FormatException('Invalid ZIP directory entry.');
    }
    final nameStart = cursor + 46;
    final extraStart = nameStart + _u16(directory, cursor + 28);
    final extraEnd = extraStart + _u16(directory, cursor + 30);
    final next = extraEnd + _u16(directory, cursor + 32);
    if (next > bytes.length) {
      throw const FormatException('Incomplete ZIP directory entry.');
    }
    final name = utf8.decode(
      Uint8List.sublistView(bytes, nameStart, extraStart),
      allowMalformed: true,
    );
    if (!name.endsWith('/') && !name.endsWith('\\')) {
      var size = _u32(directory, cursor + 24);
      var compressedSize = _u32(directory, cursor + 20);
      var offset = _u32(directory, cursor + 42);
      var disk = _u16(directory, cursor + 34);
      if (size == 0xffffffff ||
          compressedSize == 0xffffffff ||
          offset == 0xffffffff ||
          disk == 0xffff) {
        final extra = _zip64Extra(bytes, directory, extraStart, extraEnd);
        var field = 0;
        if (size == 0xffffffff) {
          size = _u64(extra, field);
          field += 8;
        }
        if (compressedSize == 0xffffffff) {
          compressedSize = _u64(extra, field);
          field += 8;
        }
        if (offset == 0xffffffff) {
          offset = _u64(extra, field);
          field += 8;
        }
        if (disk == 0xffff) disk = _u32(extra, field);
      }
      if (disk != 0 || offset + 30 + compressedSize > directoryOffset) {
        throw const FormatException('Invalid ZIP entry location.');
      }
      entries.putIfAbsent(
        name,
        () => RangedZipEntry._(
          name,
          size,
          offset,
          compressedSize,
          _u16(directory, cursor + 10),
          _u16(directory, cursor + 8),
          read,
        ),
      );
    }
    cursor = next;
  }
  return entries.values.toList();
}

ByteData _zip64Extra(Uint8List bytes, ByteData directory, int start, int end) {
  for (var cursor = start; cursor + 4 <= end;) {
    final next = cursor + 4 + _u16(directory, cursor + 2);
    if (next > end) break;
    if (_u16(directory, cursor) == 1) {
      return ByteData.sublistView(bytes, cursor + 4, next);
    }
    cursor = next;
  }
  throw const FormatException('Missing ZIP64 extra field.');
}

int _u16(ByteData data, int offset) => data.getUint16(offset, Endian.little);
int _u32(ByteData data, int offset) => data.getUint32(offset, Endian.little);

int _u64(ByteData data, int offset) {
  final high = _u32(data, offset + 4);
  if (high >= 0x200000) {
    throw const FormatException('ZIP64 value outside the supported range.');
  }
  // ByteData.getUint64 is unsupported in Dart compiled to JavaScript.
  return high * 0x100000000 + _u32(data, offset);
}
