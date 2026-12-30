import 'package:flutter/foundation.dart';

import 'folder_walk.dart';
import 'library.dart';
import 'linked_folders.dart';
import 'local_works.dart';
import 'shelf.dart';
import 'work.dart';

/// A title found in a folder that's to be read in place.
class FoundTitle {
  FoundTitle._(this.work, {required this.there, required this.on}) : title = work.title;
  final LocalWork work;
  String title;

  /// Unticked ones are left out, and stay out.
  bool on;

  /// The library has it from this folder.
  final bool there;
}

/// What's in a folder that's to be read in place, for the user to look over while it's found.
class FolderSearch extends ChangeNotifier {
  FolderSearch(this._linked, this._shelf, this._library, this.path) {
    _walk = _run();
  }
  final LinkedFolders _linked;
  final Shelf _shelf;
  final Library _library;
  final String path;

  final titles = <FoundTitle>[];
  final refused = <({String name, String why})>[];
  var files = 0;
  var over = false;
  String? error;

  final _stop = Stop();
  late final Future<void> _walk;
  late final _tell = Batch(const Duration(milliseconds: 100), notifyListeners);

  // What was found before the user chose to add it.
  final _found = <Branch>[];
  LinkedIntake? _into;
  Future<void> _taking = Future.value();

  late final _folder = _linked.at(path);

  // Titles copied into the library before: the same ones again are the user's to tick.
  late final _copied = {for (final i in _library.items) if (!i.linked && i.gallery.source == 'local' && _shelf.contains(i.gallery)) i.gallery.title.trim().toLowerCase()};

  Iterable<FoundTitle> get chosen => titles.where((t) => t.on);

  /// Whether the library has [t], from this folder or as a copy.
  bool has(FoundTitle t) => t.there || _copied.contains(t.title.trim().toLowerCase());

  Future<void> _run() async {
    error = _linked.refusal(path);
    try {
      if (error == null) {
        await walkFolder(path, stop: _stop, onBranch: _take, onFiles: (n) {
          files = n;
          _tell.mark();
        });
      }
    } on Stopped {
      return;
    } on Exception catch (e) {
      error = '$e';
    }
    over = true;
    _tell.mark();
  }

  Future<void> _take(Branch b) async {
    if (_into case final into?) return _put(into, b);
    _found.add(b);
    refused.addAll(b.refused);
    titles.addAll(b.works.map(_title));
    _tell.mark();
  }

  // One after another, in the order they were found.
  Future<void> _put(LinkedIntake into, Branch b) => _taking = _taking.then((_) => into.take(b));

  FoundTitle _title(LocalWork w) {
    final key = _folder == null ? w.hon?.seriesKey : _linked.keyOf(_folder, w) ?? w.hon?.seriesKey;
    final there = key != null && _shelf.entries.containsKey(key);
    final out = key != null && !there && _linked.knows(key);
    return FoundTitle._(w, there: there, on: !there && !out && !_copied.contains(w.title.trim().toLowerCase()));
  }

  void toggle(FoundTitle t) {
    t.on = !t.on;
    notifyListeners();
  }

  void rename(FoundTitle t, String title) {
    t.title = title.trim();
    notifyListeners();
  }

  /// A series that is really several titles.
  void split(FoundTitle t) {
    final i = titles.indexOf(t);
    titles
      ..removeAt(i)
      ..insertAll(i, [for (final x in t.work.parts) _title(LocalWork.single(x))]);
    _split.add(t.work);
    notifyListeners();
  }

  final _split = Set<LocalWork>.identity();

  /// Puts what's chosen in the library, and what else is found from here on, also once this page
  /// closed. The number is of those found so far.
  Future<int> add(List<String> categories) async {
    final f = await _linked.add(path, categories);
    final chosen = Map<Object, FoundTitle>.identity();
    for (final t in titles) {
      chosen[_id(t.work)] = t;
    }
    final into = _into = await _linked.intake(f, (w) {
      if (_split.contains(w)) return (on: true, title: w.title, split: true);
      final t = chosen[_id(w)] ?? _title(w);
      return (on: t.on, title: t.title, split: false);
    });
    _linked.goesOn(f, _stop, _finish(into));
    return this.chosen.length;
  }

  static Object _id(LocalWork w) => w.series ? w : w.parts.single;

  Future<void> _finish(LinkedIntake into) async {
    for (final b in _found) {
      _put(into, b).ignore();
    }
    _found.clear();
    await _walk;
    await _taking;
    // What wasn't come across is only gone when everything was looked at.
    await (_stop.stopped || error != null ? into.stopped() : into.end());
  }

  /// The page closed: a search whose titles weren't added ends.
  @override
  void dispose() {
    _tell.close();
    if (_into == null) _stop.stop();
    super.dispose();
  }
}
