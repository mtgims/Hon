// Comics as they lie on a user's disk, before Hon ever saw them.
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as im;
import 'package:path/path.dart' as p;

/// A real PNG, different for each [n].
List<int> png(int n) => im.encodePng(im.Image(width: 20, height: 30)..clear(im.ColorRgb8(n * 40 % 256, 90, 160)));

void images(String folder, int n) {
  Directory(folder).createSync(recursive: true);
  for (var i = 1; i <= n; i++) {
    File(p.join(folder, '$i.png')).writeAsBytesSync(png(i));
  }
}

void cbz(String path, {int pages = 1, String? comicInfo, String? info, String comment = ''}) {
  final a = Archive();
  for (var i = 1; i <= pages; i++) {
    a.addFile(ArchiveFile.bytes('page $i.png', png(i)));
  }
  if (comicInfo != null) a.addFile(ArchiveFile.string('ComicInfo.xml', comicInfo));
  if (info != null) a.addFile(ArchiveFile.string('info.json', info));
  if (comment.isNotEmpty) a.comment = comment;
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(a));
}

/// Every file under [root] with its size and date.
Map<String, (int, DateTime)> listing(String root) => {
      for (final f in Directory(root).listSync(recursive: true).whereType<File>()) p.relative(f.path, from: root): (f.lengthSync(), f.lastModifiedSync()),
    };
