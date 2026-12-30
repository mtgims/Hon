import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'catalogue.dart';
import 'image_cache.dart';
import 'image_size.dart';
import 'large_covers.dart';
import 'library_item.dart';
import 'models.dart';
import 'names.dart';
import 'net.dart';
import 'settings.dart';
import 'shelf.dart';
import 'store.dart';
import 'versions.dart';
import 'work.dart';

/// The catalogue's covers for titles whose source has only a small one. An address is given out
/// only once its picture is in and was looked at, and a new one takes its place the same way, so
/// a catalogue that's down or answers nonsense never costs a title the cover it has.
class CatalogueCovers extends ChangeNotifier {
  CatalogueCovers(this._catalogue, this._images, this._shelf, this._settings, this._large, this.file,
      {DateTime Function()? now, this.apart = const Duration(seconds: 2)})
      : _now = now ?? DateTime.now;
  final Catalogue Function() _catalogue;
  final ImageCacheDisk _images;
  final Shelf _shelf;
  final Settings _settings;
  final LargeCovers _large;
  final JsonFile file;
  final DateTime Function() _now;

  /// Between two titles looked up: MangaBaka refuses about ten quick searches in a row.
  final Duration apart;

  /// How long an answer stands, also that it has none.
  static const again = Duration(days: 30);

  /// How long nothing is asked after a failure.
  static const rest = Duration(minutes: 10);

  var _kept = <String, _Kept>{};

  /// Without a good answer; not asked about again in this run.
  final _passed = <String>{};
  final _turns = Pool(1);
  DateTime? _last, _resting;

  bool get _on => _settings.s('detail.largePicture') == 'sharpest' && _settings.b('catalogue.on');

  Future<void> load() async => _kept = await file.readAs(_parse) ?? {};

  static Map<String, _Kept> _parse(Object? j) {
    if (j is! Map) throw const FormatException('Not an object');
    return {for (final MapEntry(:key, :value) in j.entries) '$key': ?_Kept.fromJson(value)};
  }

  void _save() => file.schedule(() => {for (final MapEntry(:key, :value) in _kept.entries) key: value.toJson()});

  /// The address of [g]'s cover from the catalogue; null when there is none to show.
  String? of(Gallery g) => _on ? _kept[g.seriesKey]?.url : null;

  /// The covers of titles in the library, for the image cache to keep.
  Iterable<String> get inLibrary => [for (final MapEntry(:key, :value) in _kept.entries) if (_shelf[key] != null) ?value.url];

  /// Forgets titles seen long ago that aren't in the library.
  void tidy() {
    final before = _kept.length;
    _kept.removeWhere((key, k) => _shelf[key] == null && _now().difference(k.at) > again);
    if (_kept.length != before) _save();
  }

  /// Looks for a sharper cover of [g], drawn [px] pixels wide, when its source's is too small for
  /// that and the user didn't put their own there.
  Future<void> find(Gallery g, LibraryItem? item, double px, {required Stop stop}) async {
    final key = g.seriesKey;
    bool due() {
      final k = _kept[key];
      return _on && !_passed.contains(key) && (k == null || _now().difference(k.at) > again) && !(_resting?.isAfter(_now()) ?? false);
    }

    if (!g.isSeries || g.source == 'local' || !due()) return;
    try {
      if (!await _large.mayReplace(g, item, stop: stop)) return;
      await _turns.run(() async {
        if (!due()) return;
        final has = await _large.width(g, stop: stop);
        if (has >= px * .8) return;
        if (_last case final last?) {
          final wait = apart - _now().difference(last);
          if (wait > Duration.zero) await stop.wait(wait);
        }
        _last = _now();
        await _ask(key, g, has, stop);
      }, stop: stop);
    } on Stopped {
      // Off the screen: asked for when it's back.
    }
  }

  Future<void> _ask(String key, Gallery g, int has, Stop stop) async {
    final had = _kept[key]?.url;
    try {
      final (match, sure) = await _match(g, stop);
      if (!sure) {
        _passed.add(key);
        return;
      }
      final url = match?.coverAt(CatalogueTitle.coverWidths.last) ?? '';
      // Taken off the catalogue: the one it had stays.
      if (url.isEmpty || url == had) return _keep(key, had);
      if (match!.coverWidth > 0 && match.coverWidth < has * _better) return _keep(key, had);
      final bytes = await _images.get(url, (_) async => Uri.parse(url), stop: stop, tries: const Retry(1));
      stop.check();
      final size = imageSize(bytes);
      if (size == null || cutOff(bytes) || size.width < has * _better) {
        _passed.add(key);
        await _images.forget(url);
        return;
      }
      _keep(key, url);
    } on Stopped {
      rethrow;
    } on AskedToWait catch (e) {
      _resting = e.until;
    } on NetException catch (e) {
      e.status == 404 ? _passed.add(key) : _resting = _now().add(rest);
    } on Exception {
      _resting = _now().add(rest);
    }
  }

  /// How much wider than the source's it has to be to be worth other artwork.
  static const _better = 1.25;

  void _keep(String key, String? url) {
    final before = _kept[key]?.url;
    _kept[key] = _Kept(_now(), url);
    _save();
    if (url != before) notifyListeners();
  }

  /// [g] in the catalogue, and whether that answer is worth keeping: not when too little is known
  /// of [g] to tell titles of one name apart.
  Future<(CatalogueTitle?, bool)> _match(Gallery g, Stop stop) async {
    if (g.catalogue.split(':') case ['mangabaka', final id] when int.tryParse(id) != null) {
      return (await stop.step(_catalogue().title(int.parse(id), stop: stop)), true);
    }
    final chapters = g.chapters.isNotEmpty ? g.chapters : await stop.step(_shelf.chaptersOf(g.seriesKey));
    final last = chapters.fold(0.0, (n, c) => math.max(n, c.number ?? 0));
    final found = await stop.step(_catalogue().page(CatalogueQuery(text: g.title), 1, stop: stop));
    final match = sameTitle(g, last, found.items);
    return (match, match != null || last > 0);
  }

  /// The one of [found] that is [g], which reaches chapter [last]; null when none or several may
  /// be. Names alone tell too little: a remake or a pilot often has the same one, by the same
  /// author.
  @visibleForTesting
  static CatalogueTitle? sameTitle(Gallery g, double last, List<CatalogueTitle> found) {
    final names = NameList(g), authors = authorWords(g);
    double end(CatalogueTitle t) => double.tryParse(t.chapters) ?? 0;
    bool near(CatalogueTitle t) => last > 0 && end(t) > 0 && (last - end(t)).abs() <= math.max(3, math.max(last, end(t)) * .1);
    final may = <CatalogueTitle>[];
    for (final t in found) {
      if (!names.matches(t.gallery)) continue;
      final theirs = authorWords(t.gallery);
      // Sites credit pen names or real ones, so other authors only count against a title that
      // doesn't end where this one does.
      if (authors.isNotEmpty && theirs.isNotEmpty && !authors.any(theirs.contains) && !(near(t) && last >= 20)) continue;
      may.add(t);
    }
    if (may.length < 2) return may.firstOrNull;
    final close = may.where(near).toList();
    return close.length == 1 ? close.first : null;
  }
}

class _Kept {
  const _Kept(this.at, this.url);

  /// When the catalogue was last asked.
  final DateTime at;

  /// Null when it has none that's better.
  final String? url;

  Map<String, Object?> toJson() => {'at': at.millisecondsSinceEpoch, 'url': ?url};

  static _Kept? fromJson(Object? j) => j is Map && j['at'] is int
      ? _Kept(DateTime.fromMillisecondsSinceEpoch(j['at'] as int), j['url'] is String ? j['url'] as String : null)
      : null;
}
