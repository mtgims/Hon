import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'image_cache.dart';
import 'image_size.dart';
import 'library_item.dart';
import 'models.dart';
import 'shelf.dart';
import 'work.dart';

/// Titles' larger pictures ([Gallery.cover]): whether one may be drawn in place of the usual one,
/// and getting its address for a title in the library that has none.
class LargeCovers with ChangeNotifier {
  LargeCovers(this._images, this._shelf, this._sources);
  final ImageCacheDisk _images;
  final Shelf _shelf;
  final Map<String, Source> _sources;

  /// By source: an updated extension is a new [Source], asked anew.
  final _asking = Expando<_Asking>();

  /// Reads [g] from its source again when the library has it without a larger picture: its source
  /// may give one by now, and a check for new chapters passes over titles that haven't changed.
  /// A source that had none for one title, or any other in the library, isn't asked again.
  Future<void> find(Gallery g, {required Stop stop}) async {
    final key = g.seriesKey, src = _sources[g.source];
    if (src == null) return;
    final a = _asking[src] ??= _Asking();
    try {
      await a.turns.run(() async {
        final e = _shelf[key];
        if (e == null || e.gallery.cover.isNotEmpty || a.none || !a.asked.add(key)) return;
        try {
          final d = await stop.step(src.latest(e.gallery, stop: stop));
          if (identical(_shelf[key], e)) await _shelf.refresh(d);
          a.none = d.cover.isEmpty && !_gives(src);
        } on Stopped {
          a.asked.remove(key);
        }
      }, stop: stop);
    } on Exception {
      // Stopped, or out of reach: the small one stays.
    }
  }

  bool _gives(Source src) => _shelf.entries.values.any((e) => e.gallery.source == src.id && e.gallery.cover.isNotEmpty);
  final _answers = <String, bool>{};

  final _drawn = <String, bool>{};

  /// Whether [g]'s source's larger picture was drawn before, so that small covers show it too: it
  /// may be other artwork.
  bool drawn(Gallery g) => g.cover.isNotEmpty && g.cover != g.thumb && (_drawn[g.cover] ??= _images.has(g.cover));

  void drew(Gallery g) {
    if (drawn(g)) return;
    _drawn[g.cover] = true;
    notifyListeners();
  }

  /// Whether [g]'s source has a larger picture that may be drawn for it.
  FutureOr<bool> mayShow(Gallery g, LibraryItem? item, {Stop? stop}) =>
      g.cover.isNotEmpty && g.cover != g.thumb ? mayReplace(g, item, stop: stop) : false;

  /// Not when a saved title has a cover of its own that isn't a copy of the site's small one: the
  /// user may have put it there. Without one it shows its first page, already full size.
  FutureOr<bool> mayReplace(Gallery g, LibraryItem? item, {Stop? stop}) {
    if (item == null) return true;
    final art = item.art;
    if (art == null || g.thumb.isEmpty) return false;
    return _copied(art, g, stop);
  }

  /// How many pixels wide the best picture [g]'s source has is; 0 when none can be had.
  Future<int> width(Gallery g, {required Stop stop}) async {
    for (final url in {g.cover, g.thumb}) {
      if (url.isEmpty) continue;
      try {
        final size = imageSize(await _images.get(url, (_) async => Uri.parse(url), source: g.source, stop: stop, tries: const Retry(1)));
        if (size != null) return size.width;
      } on Stopped {
        rethrow;
      } on Exception {
        continue;
      }
    }
    return 0;
  }

  Future<bool> _copied(File art, Gallery g, Stop? stop) async {
    try {
      final s = await art.stat(), key = '${art.path}\n${s.modified.microsecondsSinceEpoch}\n${s.size}\n${g.thumb}';
      if (_answers[key] case final known?) return known;
      final small = await _images.get(g.thumb, (_) async => Uri.parse(g.thumb), source: g.source, stop: stop, tries: const Retry(1));
      return _answers[key] = small.length == s.size && listEquals(small, await art.readAsBytes());
    } on Exception {
      return false; // out of reach, or stopped: the cover it has stays
    }
  }
}

class _Asking {
  final asked = <String>{};
  final turns = Pool(1);
  var none = false;
}
