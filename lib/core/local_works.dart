import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'comic_info.dart';
import 'disk.dart';
import 'l10n.dart';
import 'local_pages.dart';
import 'models.dart';
import 'naming.dart';
import 'work.dart';

/// Comic files Hon can't read, which the user may well pick.
const unsupportedComics = {'.cbr', '.rar', '.cb7', '.7z', '.cbt', '.tar', '.pdf', '.epub', '.mobi', '.azw3', '.djvu'};

/// A folder of images or an archive: a title of its own, or one chapter of a series.
class LocalPart {
  final String path;

  /// Its file's name without the extension, with the folders it was in when it's deeper than its
  /// series: a chapter's id and file name in the library.
  final String name;
  final bool folder;
  final int pages, bytes;
  final ComicInfo? comic;

  /// Its own `info.json`: it's one of Hon's downloads.
  final Gallery? hon;

  /// Images picked one by one, in reading order: they make one title.
  final List<String> images;

  /// Already in the library's folder.
  final bool inside;

  /// Whether it was read, and not only its name: without, [pages] and [bytes] are 0, and [comic]
  /// and [hon] are what one beside it says of the series.
  final bool opened;
  const LocalPart(this.path, this.name,
      {required this.folder, required this.pages, required this.bytes, this.comic, this.hon, this.images = const [], this.inside = false, this.opened = true});

  LocalPart named(String name) =>
      LocalPart(path, name, folder: folder, pages: pages, bytes: bytes, comic: comic, hon: hon, images: images, inside: inside, opened: opened);
}

/// A title found in the user's files.
class LocalWork {
  final String title;
  final bool series;

  /// In reading order. One when it isn't a series.
  final List<LocalPart> parts;

  /// Each part's chapter, beside [parts]; empty when it isn't a series.
  final List<Chapter> chapters;

  /// The folder that is this series, with a cover of its own when it has one.
  final String? folder, art;

  /// The series' own `info.json`: it's one of Hon's downloads.
  final Gallery? hon;
  const LocalWork(this.title, this.parts, {this.series = false, this.chapters = const [], this.folder, this.art, this.hon});

  /// Whether its chapters are known by their real ids: one of Hon's downloads says its own inside.
  bool get told => hon == null || parts.every((x) => x.opened);

  int get bytes => parts.fold(0, (n, x) => n + x.bytes);
  ComicInfo? get comic => parts.map((x) => x.comic).nonNulls.firstOrNull;

  /// [parts] as one series, its chapters numbered from their names or their ComicInfo.
  factory LocalWork.ofSeries(String title, List<LocalPart> parts, {String? folder, String? art, Gallery? hon}) {
    final (:order, :chapters) = _chapters(parts);
    return LocalWork(title, order, series: true, chapters: chapters, folder: folder, art: art, hon: hon);
  }

  factory LocalWork.single(LocalPart part) {
    final c = part.comic;
    final title = part.hon?.title ?? (c == null ? '' : c.title.isNotEmpty ? c.title : c.series);
    return LocalWork(title.isEmpty ? part.name : title, [part]);
  }
}

typedef FoundWorks = ({List<LocalWork> works, List<({String name, String why})> refused});

/// The titles in [picked] files and folders. Found on an isolate, which opens every archive and ends
/// with [stop]. Loose files are named by the folder they're in, unless it's [nameless] (Hon's own,
/// holding copies). [library]: its folder. [onFiles] hears how many files were read, from the first
/// one on and a few times a second.
Future<FoundWorks> findWorks(List<String> picked, {String? nameless, String? library, Stop? stop, void Function(int files)? onFiles}) async {
  stop?.check();
  final port = ReceivePort(), done = Completer<FoundWorks>();
  // Set for the search to end by itself between two files: one ended from outside leaves the file
  // it's reading open, which on Windows nobody can delete then.
  final enough = calloc<Uint8>();
  var ended = false;
  void fail(Object e, [StackTrace? at]) => done.isCompleted ? null : done.completeError(e, at);
  port.listen((m) {
    final stopped = stop?.reason;
    if (m is int) {
      if (!done.isCompleted && stopped == null) onFiles?.call(m);
      return;
    }
    ended = true;
    if (stopped != null) return fail(Stopped(stopped));
    switch (m) {
      case final FoundWorks found:
        if (!done.isCompleted) done.complete(found);
      case [final Object e, final Object? at]:
        fail(Exception('$e'), StackTrace.fromString('$at'));
      default:
        fail(Exception('The search for titles ended without an answer'));
    }
  });
  // A stop can come while the isolate starts, before this is awaited.
  done.future.ignore();
  Isolate? search;
  AwakeTimer? limit;
  final off = stop?.onStop(() {
    enough.value = 1;
    // A file on a drive that doesn't answer.
    limit = Awake.timer(const Duration(seconds: 2), () {
      search?.kill(priority: Isolate.immediate);
      fail(Stopped(stop.reason!));
    });
  });
  try {
    search = await Isolate.spawn(_find, (picked: picked, nameless: nameless, library: library, language: language, enough: enough.address, to: port.sendPort),
        onError: port.sendPort, onExit: port.sendPort, debugName: 'find titles');
    return await done.future;
  } finally {
    off?.call();
    limit?.cancel();
    port.close();
    // One that never ended may still look at it.
    if (ended || search == null) calloc.free(enough);
  }
}

class _Enough implements Exception {}

void _find(({List<String> picked, String? nameless, String? library, String language, int enough, SendPort to}) x) {
  setLanguage(x.language);
  final since = Stopwatch(), enough = Pointer<Uint8>.fromAddress(x.enough);
  final FoundWorks found;
  try {
    found = findWorksSync(x.picked, nameless: x.nameless, library: x.library, onFiles: (n) {
      if (enough.value != 0) throw _Enough();
      if (since.isRunning && since.elapsedMilliseconds < 200) return;
      since
        ..reset()
        ..start();
      x.to.send(n);
    });
  } on _Enough {
    return;
  }
  Isolate.exit(x.to, found);
}

FoundWorks findWorksSync(List<String> picked, {String? nameless, String? library, void Function(int files)? onFiles}) {
  final find = _Finder(library == null ? null : p.canonicalize(library), onFiles);
  final files = <LocalPart>[], images = <String>[];
  for (final path in picked) {
    if (FileSystemEntity.isDirectorySync(path)) {
      final f = find.read(path, 0);
      if (f.empty) {
        find.refuse(path, tr('No images or archives in it'));
      } else {
        find.folder(f);
      }
    } else if (isImage(path)) {
      images.add(path);
    } else if (find.archive(path) case final part?) {
      files.add(part);
    }
  }
  String home(String path) => p.dirname(path) == nameless ? '' : p.basename(p.dirname(path));
  if (images.isNotEmpty) {
    images.sort((a, b) => naturalCompare(p.basename(a), p.basename(b)));
    final name = home(images.first);
    find.works.add(LocalWork.single(LocalPart(images.first, _segment(name.isEmpty ? p.basenameWithoutExtension(images.first) : name),
        folder: true, pages: images.length, bytes: images.fold(0, (n, x) => n + _size(x)), images: images, inside: find.inside(images.first))));
  }
  if (files.isNotEmpty) find.siblings(files, home(files.first.path));
  return (works: find.works, refused: find.refused);
}

int _size(String path) => File(path).statSync().size;

/// What one look at a folder gave, for [walkFolder].
class Branch {
  final String path;

  /// The titles in it.
  final List<LocalWork> works;
  final List<({String name, String why})> refused;

  /// Folders that couldn't be listed.
  final List<String> unread;

  /// Of the names of all files in it. It's as it was [same] as before, so nothing was opened.
  final String digest;
  final bool same;

  /// Too many folders for one look, or only its parent can tell what it is: a chapter, or a volume.
  final List<String> folders;
  final Object? _held;
  const Branch._(this.path, {this.works = const [], this.refused = const [], this.unread = const [], this.digest = '', this.same = false, this.folders = const [], this._held});

  bool get held => _held != null;
}

/// The chapter in the archive, or the folder of pages, at [path]; null when it holds none.
LocalPart? readArchivePart(String path) => _Finder(null, null).archive(path);
LocalPart? readFolderPart(String path) {
  final find = _Finder(null, null, namesFirst: true), f = find.read(path, 0);
  return f.images.isEmpty ? null : find._pages(f..sort());
}

/// More folders than this in one are looked at apart, several at once.
const _apart = 4;

/// Looks at [path] in a folder whose titles are read where they are. [was]: its digest the last
/// time. With [top] nothing is above it to say what it is.
Branch lookAt(String path, {bool top = false, String? was, void Function(int files)? onFiles}) {
  final find = _Finder(null, onFiles, namesFirst: true);
  final List<FileSystemEntity> list;
  try {
    list = Directory(path).listSync(followLinks: false);
  } on FileSystemException {
    return Branch._(path, refused: [(name: p.basename(path), why: tr("Can't be read"))], unread: [path]);
  }
  bool skipped(String path) => p.basename(path).startsWith('.') || p.basename(path) == '__MACOSX';
  final folders = [for (final e in list) if (e is Directory && !skipped(e.path)) e.path];
  if (folders.length > _apart && !list.any((e) => p.basename(e.path) == 'info.json' || p.basename(e.path) == '.incomplete') && (top || !_isVolume(p.basename(path)))) {
    return Branch._(path, folders: folders..sort());
  }
  final f = find.read(path, 0);
  if (f.empty) return Branch._(path, refused: find.refused, unread: find.unread);
  final digest = find.unread.isEmpty ? _digest(f) : '';
  if (!top && (!f.deep || _isVolume(f.name))) return Branch._(path, refused: find.refused, unread: find.unread, digest: digest, held: f);
  return _titles(find, f, digest, was);
}

/// [path], whose folders were looked at apart: [held] are those that are its to tell, and [others]
/// whether there were more. [was]: its digest the last time.
Branch lookAround(String path, List<Branch> held, {required bool others, String? was, void Function(int files)? onFiles}) {
  final find = _Finder(null, onFiles, namesFirst: true);
  final f = _Folder(path);
  try {
    for (final e in Directory(path).listSync(followLinks: false)) {
      if (e is File && !p.basename(e.path).startsWith('.')) find.file(f, e.path);
    }
  } on FileSystemException {
    return Branch._(path, unread: [path]);
  }
  f.folders.addAll([for (final x in held) x._held! as _Folder]);
  find.settle(f);
  if (f.empty) return Branch._(path, refused: find.refused);
  return _titles(find, f, held.any((x) => x.digest.isEmpty) ? '' : _digest(f, others: others), was, others: others);
}

Branch _titles(_Finder find, _Folder f, String digest, String? was, {bool others = false}) {
  if (digest.isNotEmpty && digest == was) return Branch._(f.path, refused: find.refused, digest: digest, same: true);
  f.sort();
  find.folder(f, others: others);
  return Branch._(f.path, works: [for (final w in find.works) find.shown(w)], refused: find.refused, unread: find.unread, digest: digest);
}

String _digest(_Folder f, {bool others = false}) {
  final names = <String>[if (others) '/'];
  void add(_Folder x, String at) {
    for (final path in [...x.images, ...x.archives, ?x.art, ?x.info, ?x.comic]) {
      names.add('$at${p.basename(path)}');
    }
    for (final y in x.folders) {
      add(y, '$at${y.name}/');
    }
  }

  add(f, '');
  return sha1.convert(utf8.encode((names..sort()).join('\n'))).toString();
}

/// `#` ends a series' key before its chapter.
String _segment(String name) => safeSegment(name.replaceAll('#', '_'));

class _Folder {
  final String path;
  final images = <String>[], archives = <String>[], folders = <_Folder>[];
  String? art, info, comic;
  _Folder(this.path);

  String get name => p.basename(path);
  bool get empty => images.isEmpty && art == null && archives.isEmpty && folders.isEmpty;

  /// Holds chapters rather than being one.
  bool get deep => archives.isNotEmpty || folders.isNotEmpty;

  void sort() {
    int byName(String a, String b) => naturalCompare(p.basename(a), p.basename(b));
    images.sort(byName);
    archives.sort(byName);
    folders.sort((a, b) => naturalCompare(a.name, b.name));
    for (final x in folders) {
      x.sort();
    }
  }
}

class _Finder {
  _Finder(this.library, this.onFiles, {this.namesFirst = false});
  final String? library;

  /// Opens only the first of files whose names already say they're one series.
  final bool namesFirst;

  /// Folders that couldn't be listed: what's in them may still be there.
  final unread = <String>[];
  final void Function(int files)? onFiles;
  int files = 0;

  bool inside(String path) => library != null && p.isWithin(library!, p.canonicalize(path));

  final works = <LocalWork>[];
  final refused = <({String name, String why})>[];

  void refuse(String path, String why) => refused.add((name: p.basename(path), why: why));

  _Folder read(String path, int depth) {
    final f = _Folder(path);
    final List<FileSystemEntity> list;
    try {
      list = Directory(path).listSync(followLinks: false);
    } on FileSystemException {
      unread.add(path);
      refuse(path, tr("Can't be read"));
      return f;
    }
    if (!namesFirst) list.sort((a, b) => naturalCompare(p.basename(a.path), p.basename(b.path)));
    for (final e in list) {
      final name = p.basename(e.path);
      // `.incomplete` is a download that isn't finished, `__MACOSX` holds a Mac's own notes.
      if (name == '.incomplete') return _Folder(path);
      if (name.startsWith('.') || name == '__MACOSX') continue;
      if (e is Directory && depth < 8) {
        final inside = read(e.path, depth + 1);
        if (!inside.empty) f.folders.add(inside);
      } else if (e is File) {
        file(f, e.path);
      }
    }
    settle(f);
    return f;
  }

  void file(_Folder f, String path) {
    final name = p.basename(path);
    onFiles?.call(++files);
    if (isImage(name)) {
      isSeriesArt(name) ? f.art = path : f.images.add(path);
    } else if (isArchiveFile(name)) {
      f.archives.add(path);
    } else if (name == 'info.json') {
      f.info = path;
    } else if (name.toLowerCase() == 'comicinfo.xml') {
      f.comic = path;
    } else if (unsupportedComics.contains(p.extension(name).toLowerCase())) {
      refuse(path, tr('{format} files aren\'t supported', {'format': p.extension(name).substring(1).toUpperCase()}));
    }
  }

  /// Once all of [f]'s files are in: a cover beside pages, or alone, is a page.
  void settle(_Folder f) {
    if (f.art case final art? when f.images.isNotEmpty || !f.deep) {
      f.images.add(art);
      if (!namesFirst) f.images.sort((a, b) => naturalCompare(p.basename(a), p.basename(b)));
      f.art = null;
    }
  }

  /// [w] with its first chapter opened: its cover is there.
  LocalWork shown(LocalWork w) {
    final first = w.parts.first;
    if (first.opened) return w;
    final read = archive(first.path)?.named(first.name);
    if (read == null) return w;
    return LocalWork.ofSeries(w.title, [read, ...w.parts.skip(1)], folder: w.folder, art: w.art, hon: w.hon);
  }

  /// The archives at [paths], which lie beside each other.
  List<LocalPart> archives(List<String> paths) {
    if (!namesFirst || paths.length < 2) return [for (final x in paths) ?archive(x)];
    String name(String path) => _segment(p.basenameWithoutExtension(path));
    if (readNumbers([for (final x in paths) name(x)]) != null) return _alike(paths);
    final byStem = <String, List<String>>{}, out = <String, LocalPart>{};
    for (final x in paths) {
      final stem = readNumbers([name(x)])?.stem.toLowerCase() ?? '';
      (byStem[stem.isEmpty ? '\u0000$x' : stem] ??= []).add(x);
    }
    for (final list in byStem.values) {
      final one = list.length > 1 && readNumbers([for (final x in list) name(x)]) != null;
      for (final x in one ? _alike(list) : [for (final x in list) ?archive(x)]) {
        out[x.path] = x;
      }
    }
    return [for (final x in paths) ?out[x]];
  }

  /// [paths], one series by their names: what the first says holds for the others, unless it's a
  /// download of Hon's that is no chapter.
  List<LocalPart> _alike(List<String> paths) {
    for (final (i, path) in paths.indexed) {
      final first = archive(path);
      if (first == null) continue;
      if (first.hon case final own? when own.chapter.isEmpty) return [first, for (final x in paths.skip(i + 1)) ?archive(x)];
      final c = first.comic;
      final shared = c == null ? null : ComicInfo(series: c.series, summary: c.summary, web: c.web, tags: c.tags, rightToLeft: c.rightToLeft);
      return [
        first,
        for (final x in paths.skip(i + 1))
          LocalPart(x, _segment(p.basenameWithoutExtension(x)), folder: false, pages: 0, bytes: 0, comic: shared, hon: first.hon, inside: inside(x), opened: false),
      ];
    }
    return const [];
  }

  LocalPart? archive(String path) {
    if (!isArchiveFile(path)) {
      final ext = p.extension(path);
      refuse(path, ext.isEmpty ? tr('Not a comic') : tr('{format} files aren\'t supported', {'format': ext.substring(1).toUpperCase()}));
      return null;
    }
    onFiles?.call(files);
    try {
      final c = archiveContents(path);
      if (c.files == 0) {
        refuse(path, _isRar(path) ? tr('It\'s a RAR archive, which isn\'t supported') : tr('This archive is damaged'));
      } else if (c.pages.isEmpty) {
        refuse(path, tr('No images in it'));
      } else if (c.pages.any((x) => x.flags & 1 != 0)) {
        refuse(path, tr('It has a password'));
      } else {
        return LocalPart(path, _segment(p.basenameWithoutExtension(path)),
            folder: false,
            pages: c.pages.length,
            bytes: _size(path),
            comic: c.comicInfo == null ? null : ComicInfo.parse(c.comicInfo!),
            hon: c.info == null ? null : _own(c.info!),
            inside: inside(path));
      }
    } on Object {
      refuse(path, tr('This archive is damaged'));
    }
    return null;
  }

  /// Many archives named .cbz are RAR inside.
  static bool _isRar(String path) {
    final f = File(path).openSync();
    try {
      return String.fromCharCodes(f.readSync(4)) == 'Rar!';
    } finally {
      f.closeSync();
    }
  }

  static Gallery? _own(String json) {
    final g = Gallery.decode(json);
    return g == null || g.id.isEmpty || g.title.isEmpty ? null : g;
  }

  static String? _text(String? path) {
    if (path == null || _size(path) > 8 << 20) return null;
    try {
      return readText(File(path));
    } on FileSystemException {
      return null;
    }
  }

  LocalPart _pages(_Folder f) {
    final info = _text(f.info), comic = _text(f.comic);
    return LocalPart(f.path, _segment(f.name),
        folder: true,
        pages: f.images.length,
        // Only a copy needs every page's, and asking takes longer than all the rest.
        bytes: namesFirst ? _size(f.images.first) : f.images.fold(0, (n, x) => n + _size(x)),
        comic: comic == null ? null : ComicInfo.parse(comic),
        hon: info == null ? null : _own(info),
        inside: inside(f.path));
  }

  /// [others]: folders beside the ones in [f] that are titles by themselves, already found.
  void folder(_Folder f, {bool others = false}) {
    if (f.images.isNotEmpty) works.add(LocalWork.single(_pages(f)));
    if (!f.deep) return;
    final here = [
      for (final x in f.folders) if (!x.deep) _pages(x),
      ...archives(f.archives),
    ];
    final deeper = [for (final x in f.folders) if (x.deep) x];
    final own = switch (_text(f.info)) { final t? => _own(t), null => null };
    if (own != null && own.isSeries && f.images.isEmpty) {
      if (here.isNotEmpty) works.add(LocalWork.ofSeries(own.title, here, folder: f.path, art: f.art, hon: own));
      return;
    }
    // Chapters kept by volume: one series, not one per volume.
    if (!others && deeper.isNotEmpty && deeper.every((x) => _isVolume(x.name))) {
      final parts = [...here, for (final v in deeper) ..._under(v, v.name)];
      if (parts.isNotEmpty) works.add(LocalWork.ofSeries(f.name, parts, folder: f.path, art: f.art));
      return;
    }
    for (final x in deeper) {
      folder(x);
    }
    if (here.isEmpty) return;
    if (f.art != null) {
      works.add(LocalWork.ofSeries(f.name, here, folder: f.path, art: f.art));
    } else {
      siblings(here, f.name, folder: f.path);
    }
  }

  Iterable<LocalPart> _under(_Folder f, String name) sync* {
    if (f.images.isNotEmpty) yield _pages(f).named(_segment(name));
    for (final x in f.folders) {
      yield* _under(x, '$name ${x.name}');
    }
    for (final x in archives(f.archives)) {
      yield x.named(_segment('$name ${p.basenameWithoutExtension(x.path)}'));
    }
  }

  /// Files or folders beside each other: one series, several, or titles of their own. [home] is
  /// the name of the folder they're in, when it says something.
  void siblings(List<LocalPart> parts, String home, {String? folder}) {
    final bySeries = <String, List<LocalPart>>{};
    final rest = <LocalPart>[];
    for (final x in parts) {
      // Hon's own downloads are what they say they are.
      if (x.hon case final own?) {
        if (own.chapter.isEmpty) {
          works.add(LocalWork.single(x));
        } else {
          (bySeries[own.seriesKey] ??= []).add(x);
        }
      } else if (x.comic case final c? when c.series.isNotEmpty) {
        (bySeries['comic ${c.series.toLowerCase()}'] ??= []).add(x);
      } else {
        rest.add(x);
      }
    }
    final whole = bySeries.length == 1 && rest.isEmpty && works.isEmpty;
    for (final list in bySeries.values) {
      final own = list.first.hon, one = list.first.comic;
      if (own != null) {
        works.add(LocalWork.ofSeries(own.title, list, hon: own.series));
      } else if (list.length > 1 || one!.number != null) {
        works.add(LocalWork.ofSeries(one!.series, list, folder: whole ? folder : null));
      } else {
        works.add(LocalWork.single(list.single));
      }
    }
    if (rest.isEmpty) return;
    final all = readNumbers([for (final x in rest) x.name]);
    if (all != null && (rest.length > 1 || all.chapter)) {
      works.add(LocalWork.ofSeries(_named(home, all.stem, rest), rest, folder: rest.length == parts.length ? folder : null));
      return;
    }
    final byStem = <String, List<LocalPart>>{};
    for (final x in rest) {
      final stem = readNumbers([x.name])?.stem ?? '';
      (byStem[stem.isEmpty ? '\u0000${x.path}' : stem.toLowerCase()] ??= []).add(x);
    }
    for (final list in byStem.values) {
      final numbers = list.length < 2 ? null : readNumbers([for (final x in list) x.name]);
      if (numbers != null) {
        works.add(LocalWork.ofSeries(numbers.stem, list));
      } else {
        works.addAll(list.map(LocalWork.single));
      }
    }
  }

  static String _named(String home, String stem, List<LocalPart> parts) =>
      stem.isNotEmpty ? stem : home.isNotEmpty ? home : parts.first.name;
}

const _num = r'(\d+(?:\.\d+)?)';
final _chapter = RegExp('(?:(?:^|[\\s.,-])(?:chapter|chap|ch|cap[ií]tulo|cap|episode|ep|issue|c)[.\\s-]*|#\\s*|第)$_num(?![\\d])', caseSensitive: false);
final _volume = RegExp('(?:^|[\\s.,-])(?:volume|vol|tomo|v)[.\\s-]*$_num(?![\\d])', caseSensitive: false);
final _seasonOnly = RegExp('^(?:season|temporada|part|parte|book|libro|arc|arco)[.\\s-]*$_num\$', caseSensitive: false);
final _leading = RegExp('^$_num(?=\$|[\\s.,-])');
final _trailing = RegExp('^(.*?)[\\s.,-]+$_num\$');
final _brackets = RegExp(r'\[[^\]]*\]|\([^)]*\)|\{[^}]*\}');

bool _isVolume(String folder) => _volume.hasMatch(_clean(folder)) || _seasonOnly.hasMatch(_clean(folder));

String _clean(String name) => name.replaceAll('_', ' ').replaceAll(_brackets, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

/// [name] without the volume it starts with: its folder's, before a file name that may have it too.
String _inVolume(String name) => _edges(name.replaceFirst(_volumeFirst, ''));
final _volumeFirst = RegExp('^${_volume.pattern}(?=\$|[\\s.,:-])', caseSensitive: false);

String _edges(String s) => s.replaceAll(RegExp(r'^[\s.,:-]+|[\s.,:-]+$'), '');

/// What [names] beside each other share, and each one's number. Null when they aren't numbered
/// alike. Numbers that repeat (each volume starts over) are all left out: Hon would take the
/// repeats for other copies of one chapter. [chapter]: they say they are chapters or volumes.
({String stem, List<double?> numbers, bool chapter, bool volumes})? readNumbers(List<String> names) {
  final clean = [for (final n in names) _clean(n)];
  double of(RegExpMatch m, [int group = 1]) => double.parse(m[group]!);
  for (final (mark, volumes) in [(_chapter, false), (_volume, true)]) {
    final at = [for (final n in clean) mark.firstMatch(n)];
    if (at.any((m) => m == null)) continue;
    final stems = [
      for (final (i, m) in at.indexed) _edges(_inVolume(clean[i].substring(0, m!.start)).replaceFirst(RegExp('${_volume.pattern}.*\$', caseSensitive: false), '')),
    ];
    if (stems.map((s) => s.toLowerCase()).toSet().length > 1) continue;
    return (stem: stems.first, numbers: _distinct([for (final m in at) of(m!)]) ?? [for (final _ in names) null], chapter: true, volumes: volumes);
  }
  final leads = [for (final n in clean) _leading.firstMatch(n)];
  if (names.length > 1 && leads.every((m) => m != null)) {
    if (_distinct([for (final m in leads) of(m!)]) case final numbers?) return (stem: '', numbers: numbers, chapter: false, volumes: false);
  }
  final trails = [for (final n in clean) _trailing.firstMatch(n)];
  if (trails.every((m) => m != null) && trails.map((m) => _edges(m![1]!).toLowerCase()).toSet().length == 1) {
    if (_distinct([for (final m in trails) of(m!, 2)]) case final numbers?) {
      return (stem: _edges(trails.first![1]!), numbers: numbers, chapter: false, volumes: false);
    }
  }
  return null;
}

List<double>? _distinct(List<double> l) => l.toSet().length == l.length ? l : null;

({List<LocalPart> order, List<Chapter> chapters}) _chapters(List<LocalPart> parts) {
  final names = <String>{};
  final sorted = [...parts]..sort((a, b) => naturalCompare(a.name, b.name));
  final units = [
    for (final x in sorted)
      () {
        var name = x.name;
        for (var i = 2; !names.add(name.toLowerCase()); i++) {
          name = '${x.name} ($i)';
        }
        return name == x.name ? x : x.named(name);
      }(),
  ];
  final read = readNumbers([for (final x in units) x.name]);
  final said = [for (final x in units) x.comic?.number];
  final numbers = said.contains(null) ? null : _distinct([for (final n in said) n!]);
  final all = [
    for (final (i, x) in units.indexed) (x, _chapterOf(x, numbers?[i] ?? read?.numbers[i], read?.stem ?? '', read?.volumes ?? false)),
  ];
  if (all.every((c) => c.$2.number != null)) {
    all.sort((a, b) => a.$2.number!.compareTo(b.$2.number!));
  }
  return (order: [for (final (x, _) in all) x], chapters: [for (final (_, c) in all) c]);
}

String _plain(double n) => n == n.truncateToDouble() ? '${n.truncate()}' : '$n';

Chapter _chapterOf(LocalPart x, double? number, String stem, bool volumes) {
  if (x.hon case final own? when x.opened && own.chapter.isNotEmpty) return Chapter(id: own.chapter, title: own.chapterTitle, number: own.chapterNumber, posted: own.posted, pages: x.pages);
  var title = _clean(x.name);
  if (number != null && !volumes) title = _inVolume(title);
  if (stem.isNotEmpty && title.toLowerCase().startsWith(stem.toLowerCase())) title = _edges(title.substring(stem.length));
  if (number != null && !volumes) title = _inVolume(title);
  final own = x.comic?.title ?? '';
  if (number != null) {
    if (own.isNotEmpty) {
      title = '${_plain(number)}. $own';
    } else if (volumes && _volume.stringMatch(title)?.length == title.length) {
      title = 'Vol. ${_plain(number)}';
    } else if (double.tryParse(title) == number || _chapter.stringMatch(title)?.length == title.length) {
      // "Chapter 3", in the user's language (Chapter.label).
      title = '';
    }
  } else if (own.isNotEmpty) {
    title = own;
  }
  if (title.isEmpty && number == null) title = x.name;
  return Chapter(id: x.name, title: title, number: number, posted: x.comic?.date, pages: x.pages, language: x.comic?.language ?? '');
}
