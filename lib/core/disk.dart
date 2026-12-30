import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';

// Files for work on an isolate. While dart:io's readIntoSync, readAsBytesSync, writeFromSync and
// what is built on them (readAsStringSync, the archive package's own file streams) wait for the
// disk, the VM can't pause their isolate, and the UI waits with them at its next garbage
// collection: seconds, with a hard drive that has to spin up. readSync and dart:io's async calls
// don't hold up anyone else.

/// The whole of [f].
Uint8List readFile(File f) {
  final file = f.openSync();
  try {
    final out = BytesBuilder(copy: false);
    for (var want = file.lengthSync();; want = 1 << 16) {
      final b = file.readSync(want == 0 ? 1 << 16 : want);
      if (b.isEmpty) return out.takeBytes();
      out.add(b);
    }
  } finally {
    file.closeSync();
  }
}

/// [f] as text. Fails as dart:io does on one that isn't UTF-8.
String readText(File f) {
  final bytes = readFile(f);
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw FileSystemException("Failed to decode data using encoding 'utf-8'", f.path);
  }
}

/// The archive at [path], for the archive package to read. The caller closes it.
InputFileStream openArchive(String path) => InputFileStream.withFileHandle(_Source(File(path).openSync()));

class _Source extends AbstractFileHandle {
  _Source(this._file) : length = _file.lengthSync();
  final RandomAccessFile _file;
  int _position = 0;

  @override
  final int length;

  @override
  bool isOpen = true;

  @override
  int get position => _position;

  @override
  set position(int p) {
    if (p == _position || !isOpen) return;
    _file.setPositionSync(p);
    _position = p;
  }

  @override
  int readInto(Uint8List buffer, [int? length]) {
    final b = _file.readSync(length ?? buffer.length);
    buffer.setAll(0, b);
    _position += b.length;
    return b.length;
  }

  @override
  void closeSync() {
    if (!isOpen) return;
    isOpen = false;
    _file.closeSync();
  }

  @override
  Future<void> close() async => closeSync();

  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) => throw UnsupportedError('Only for reading');
}

/// Makes the archive [path] of what [fill] adds, each file as it is, without compressing it.
Future<void> writeArchive(String path, Future<void> Function(Future<void> Function(ArchiveFile file) add) fill) async {
  final f = await File(path).open(mode: FileMode.write);
  try {
    final held = _Kept(), zip = ZipFileEncoder()..createWithStream(OutputFileStream.withFileHandle(held, bufferSize: 1 << 16));
    Future<void> write() async {
      for (final b in held.take()) {
        await f.writeFrom(b);
      }
    }

    await fill((file) {
      zip.addArchiveFile(file..compression = CompressionType.none);
      return write();
    });
    zip.closeSync();
    await write();
  } finally {
    await f.close();
  }
}

/// Keeps what the encoder writes until it can be written without holding up other isolates.
class _Kept extends AbstractFileHandle {
  var _pieces = <Uint8List>[];

  List<Uint8List> take() {
    final now = _pieces;
    _pieces = [];
    return now;
  }

  @override
  int length = 0;

  @override
  bool isOpen = true;

  @override
  int get position => length;

  @override
  set position(int p) => throw UnsupportedError('Only written front to back');

  // The encoder uses its buffer again.
  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) {
    final part = buffer.sublist(start, end), b = part is Uint8List ? part : Uint8List.fromList(part);
    _pieces.add(b);
    length += b.length;
  }

  @override
  int readInto(Uint8List buffer, [int? length]) => throw UnsupportedError('Only for writing');

  @override
  void closeSync() => isOpen = false;

  @override
  Future<void> close() async => closeSync();
}
