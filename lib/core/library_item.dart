import 'dart:io';

import 'package:path/path.dart' as p;

import 'local_pages.dart';
import 'models.dart';

class LibraryItem {
  final Gallery gallery;
  final String path; // folder or .cbz/.zip
  final DateTime added;
  final ZipPage? first; // an archive's page 1, found while scanning
  final File? art; // a series' own cover, saved in its folder

  /// A series' saved chapters in reading order; empty otherwise.
  final List<LibraryItem> chapters;

  /// What the files looked like when read, so a scan can tell they're the same; empty for
  /// items that are always read again.
  final String stamp;

  /// From a scan: the same as the item already known at [path].
  final bool unchanged;

  /// An archive, not a folder.
  final bool isArchive;

  /// In a folder of the user's that Hon only reads. A series' [chapters] are there once it's opened
  /// ([Library.open]).
  final bool linked;
  LibraryItem(this.gallery, this.path, this.added, {this.first, this.art, this.chapters = const [], this.stamp = '', bool? isArchive, this.linked = false})
      : unchanged = false,
        isArchive = isArchive ?? isArchiveFile(path) {
    for (final c in chapters) {
      c.gallery.shareWith(gallery);
    }
  }
  LibraryItem.unchanged(this.path, this.added, this.stamp)
      : gallery = Gallery(source: '', id: '', title: ''),
        first = null,
        art = null,
        chapters = const [],
        linked = false,
        isArchive = isArchiveFile(path),
        unchanged = true;
  bool get isSeries => gallery.isSeries;
  bool get managed => gallery.source != 'local';
}

/// [listed], a series' chapters in order, with each of [others] after the last whose number is up
/// to its own; last when it has none. On their own, [others] stay as they are: numbers of the
/// user's own files can start over with each volume.
List<T> withOthers<T>(List<T> listed, List<T> others, double? Function(T) number) {
  if (listed.every((e) => number(e) == null)) return [...listed, ...others];
  final out = [...listed];
  for (final x in others) {
    final n = number(x);
    n == null ? out.add(x) : out.insert(out.lastIndexWhere((e) => switch (number(e)) { null => false, final m => m <= n }) + 1, x);
  }
  return out;
}

/// The chapters [series] lists, by number when all have one, else in its order; the ones it
/// doesn't list (dropped by its site, or added by hand) at their numbers, else last, by name.
void sortChapters(List<LibraryItem> chapters, Gallery series) {
  final order = {for (final (i, c) in series.chapters.indexed) c.id: i};
  bool listed(LibraryItem c) => order.containsKey(c.gallery.chapter);
  final numbered = chapters.where(listed).every((c) => c.gallery.chapterNumber != null);
  chapters.sort((a, b) {
    if (listed(a) != listed(b)) return listed(a) ? -1 : 1;
    if (!listed(a)) return naturalCompare(p.basename(a.path), p.basename(b.path));
    final n = numbered ? a.gallery.chapterNumber!.compareTo(b.gallery.chapterNumber!) : 0;
    return n != 0 ? n : order[a.gallery.chapter]!.compareTo(order[b.gallery.chapter]!);
  });
  final n = chapters.where(listed).length;
  chapters.setAll(0, withOthers(chapters.sublist(0, n), chapters.sublist(n), (c) => c.gallery.chapterNumber));
}
