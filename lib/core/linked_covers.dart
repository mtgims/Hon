import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'images.dart';
import 'local_pages.dart';
import 'work.dart';

/// Small copies of the covers of titles whose files stay where they are: the library shows them
/// without waiting for a drive, or without the drive.
class LinkedCovers {
  LinkedCovers(this.dir);
  final Directory dir;
  static const width = 480;

  Future<Set<String>>? _names;
  Future<Set<String>> get _have => _names ??= () async {
        try {
          return {await for (final f in dir.list()) p.basename(f.path)};
        } on FileSystemException {
          return <String>{};
        }
      }();

  static String _name(String key) => '${sha1.convert(key.codeUnits)}.jpg';
  File _file(String key) => File(p.join(dir.path, _name(key)));

  Future<bool> has(String key) async => (await _have).contains(_name(key));

  final _pool = Pool(2);
  final _making = Shared<String, LocalPage?>(keep: Duration.zero);

  /// [key]'s cover, made from the page [first] finds when there's none yet.
  Future<LocalPage?> of(String key, Future<LocalPage?> Function() first) async {
    if (await has(key)) return FilePage(_file(key));
    return _making.get(key, () => _pool.run(() => _make(key, first)));
  }

  Future<LocalPage?> _make(String key, Future<LocalPage?> Function() first) async {
    try {
      final page = await first();
      if (page == null) return null;
      final small = await _small(await page.read());
      await dir.create(recursive: true);
      final part = File('${_file(key).path}.part');
      await part.writeAsBytes(small);
      await part.rename(_file(key).path);
      (await _have).add(_name(key));
      return FilePage(_file(key));
    } on Exception {
      // Its drive went, or it's no picture: asked for again when it's shown next.
      return null;
    }
  }

  static Future<Uint8List> _small(Uint8List bytes) async {
    final buffer = await imageBuffer(bytes);
    final codec = await decodeImageBuffer(buffer,
        getTargetSize: await inShape(buffer, (w, h) => w <= width ? ui.TargetImageSize(width: w, height: h) : ui.TargetImageSize(width: width, height: math.max(1, (h * width / w).round()))));
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    try {
      final pixels = await image.toByteData();
      if (pixels == null) throw const FormatException('No pixels');
      return await _jpeg(pixels.buffer.asUint8List(), image.width, image.height);
    } finally {
      image.dispose();
    }
  }

  /// Drops [key]'s: its first page is another one now.
  Future<void> drop(String key) async {
    if (!(await _have).remove(_name(key))) return;
    try {
      await _file(key).delete();
    } on FileSystemException {
      // Gone already.
    }
  }

  /// Drops all but those of [keys].
  Future<void> keep(Iterable<String> keys) async {
    final names = {for (final k in keys) _name(k)}, have = await _have;
    for (final n in [for (final n in have) if (!names.contains(n)) n]) {
      have.remove(n);
      try {
        await File(p.join(dir.path, n)).delete();
      } on FileSystemException {
        continue;
      }
    }
  }
}

// A strip of pages glued together is cut: a cover shows its top.
Future<Uint8List> _jpeg(Uint8List rgba, int w, int h) => Isolate.run(() {
      final tall = h > w * 2 ? w * 2 : h;
      final page = img.Image.fromBytes(width: w, height: tall, bytes: Uint8List.sublistView(rgba, 0, w * tall * 4).buffer, bytesOffset: 0, numChannels: 4);
      return img.encodeJpg(page, quality: 85);
    });
