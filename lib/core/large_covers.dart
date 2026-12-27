import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'image_cache.dart';
import 'library_item.dart';
import 'models.dart';
import 'work.dart';

/// Whether a title's larger picture ([Gallery.cover]) may be drawn in place of its usual one.
class LargeCovers {
  LargeCovers(this._images);
  final ImageCacheDisk _images;
  final _answers = <String, bool>{};

  /// Not when a saved title has a cover of its own that isn't a copy of the site's small one: the
  /// user may have put it there. Without one it shows its first page, already full size.
  FutureOr<bool> mayShow(Gallery g, LibraryItem? item, {Stop? stop}) {
    if (g.cover.isEmpty || g.cover == g.thumb) return false;
    if (item == null) return true;
    final art = item.art;
    if (art == null || g.thumb.isEmpty) return false;
    return _copied(art, g, stop);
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
