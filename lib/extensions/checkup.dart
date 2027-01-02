import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:extension_engine/extension_engine.dart';
import 'package:flutter/foundation.dart' show listEquals;

import '../core/images.dart';
import '../core/doubt.dart';
import '../core/models.dart';
import '../core/query.dart';
import '../core/work.dart';
import '../sources/source.dart';
import 'checkup_look.dart';
import 'extension_source.dart';

/// The same checks for every extension: lists, covers, search, a series, its link, pages that
/// decode on this device, filters, suggestions and the extension's own tests. A browser check
/// that wasn't passed, a site that needs an account, or one that refuses this network (a VPN's,
/// a datacenter's) is [CheckStatus.blocked]: it says nothing about the extension.
enum CheckStatus { pass, warn, fail, blocked, skipped }

class CheckStep {
  final String name;
  CheckStatus status = CheckStatus.skipped;
  String detail = '';
  Duration took = Duration.zero;

  /// `browserCheck`, `login`, `limit` (the site asks to slow down) or `blocked` (it refuses this
  /// network) when blocked.
  String? code;
  String? _warning;
  CheckStep(this.name);

  /// Passes with a remark: the step goes on and keeps what it found.
  void warn(String message) => _warning ??= message;

  Map<String, Object?> toJson() =>
      {'name': name, 'status': status.name, 'detail': detail, 'ms': took.inMilliseconds, if (code != null) 'code': code};
}

class Checkup {
  final String source, name, version;
  final DateTime started = DateTime.now();
  final steps = <CheckStep>[];
  Duration took = Duration.zero;
  bool done = false;

  /// What the site did to this network during the run ([Extension.netTrouble]): a failure next
  /// to refusals, browser checks or timeouts may be the network's, not the extension's.
  Map<String, int> net = const {};

  /// Picks the sampled titles and chapters; the same seed picks the same ones again (replays).
  final int seed;

  /// What it saw, when asked to look ([checkSource]'s `known`); left out of [toJson], as it holds
  /// the site's pictures.
  Look? look;
  Checkup(this.source, this.name, this.version, {required this.seed});

  bool get needsSignIn => steps.any((s) => s.code == 'login');
  bool get refusesNetwork => steps.any((s) => s.code == 'blocked');
  bool get asksToSlowDown => steps.any((s) => s.code == 'limit');

  /// The worst step, ignoring skipped ones.
  CheckStatus get status {
    var worst = CheckStatus.pass;
    for (final s in steps) {
      if (s.status == CheckStatus.skipped) continue;
      if (_rank[s.status]! > _rank[worst]!) worst = s.status;
    }
    return worst;
  }

  static const _rank = {CheckStatus.pass: 0, CheckStatus.warn: 1, CheckStatus.blocked: 2, CheckStatus.fail: 3, CheckStatus.skipped: -1};

  /// With what it saw ([look]), for a person to judge on their own device.
  Map<String, Object?> lookJson() => {'checkup': toJson(), ...?look?.toJson()};

  Map<String, Object?> toJson() => {
        'source': source,
        'name': name,
        'version': version,
        'status': status.name,
        'started': started.toUtc().toIso8601String(),
        'ms': took.inMilliseconds,
        'seed': seed,
        if (!done) 'unfinished': true,
        if (net.isNotEmpty) 'net': net,
        'steps': [for (final s in steps) s.toJson()],
      };
}

class _Skip implements Exception {
  final String message;
  _Skip(this.message);
}

/// An image server's answer was the page a site shows a network it refuses.
class NetworkBlocked implements Exception {
  final String message;
  NetworkBlocked(this.message);
  @override
  String toString() => message;
}

/// The image in an answer for [u], for an [ImageFetch].
Uint8List imageOf(int status, Uint8List bytes, Uri u) {
  final failed = 'HTTP $status for $u';
  if (status == 429) throw SourceException('${u.host} asks to slow down', code: 'limit');
  if (status == 403 && isBlockPage(status, utf8.decode(bytes, allowMalformed: true))) throw NetworkBlocked(failed);
  if (status >= 400 || bytes.isEmpty) throw Exception(failed);
  return bytes;
}

/// Downloads [url] the way the app does for an image, through the extension's [Source.fixPage].
typedef ImageFetch = Future<Uint8List> Function(Uri url);

Future<void> _decodes(Uint8List bytes, String what) async {
  final ui.Codec codec;
  try {
    codec = await decodeImageBuffer(await imageBuffer(bytes));
  } on Exception {
    throw Exception("$what doesn't decode on this device (${_kind(bytes)}, ${bytes.length} bytes)");
  }
  try {
    (await codec.getNextFrame()).image.dispose();
  } finally {
    codec.dispose();
  }
}

String _kind(Uint8List b) {
  bool at(int i, List<int> sig) => b.length >= i + sig.length && [for (var k = 0; k < sig.length; k++) b[i + k]].join() == sig.join();
  if (at(0, [0xff, 0xd8])) return 'JPEG';
  if (at(0, [0x89, 0x50, 0x4e, 0x47])) return 'PNG';
  if (at(0, [0x47, 0x49, 0x46])) return 'GIF';
  if (at(8, [0x57, 0x45, 0x42, 0x50])) return 'WebP';
  if (at(4, [0x66, 0x74, 0x79, 0x70, 0x61, 0x76, 0x69, 0x66])) return 'AVIF';
  if (at(0, [0xff, 0x0a]) || at(4, [0x4a, 0x58, 0x4c, 0x20])) return 'JPEG XL';
  if (at(0, [0x3c])) return 'HTML, not an image';
  return 'unknown format';
}

/// A few plain words from [title] a site's search should find it by: no [circle] or (event)
/// tags, which some sites search as tags or not at all.
String searchWords(String title) {
  final plain = title.replaceAll(RegExp(r'[\[(\{【][^\])\}】]*[\])\}】]'), ' ');
  final words = (plain.trim().isEmpty ? title : plain)
      .split(RegExp(r'\s+'))
      .map((w) => w.replaceAll(RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true), ''))
      .where((w) => w.length > 1);
  return words.take(3).join(' ');
}

/// Why later steps can't learn anything from the site, or null: once it asks for a browser check
/// or an account or to slow down, or doesn't answer at all, every later request would only wait to
/// meet it again.
String? _ends(String? code) => switch (code) {
      'browserCheck' => 'blocked by the browser check',
      'login' => 'blocked: needs an account',
      'limit' => 'the site asks to slow down',
      'blocked' => 'the site refuses this network',
      'network' => 'the site did not answer',
      'timeout' => 'an earlier step timed out',
      _ => null,
    };

void _failed(CheckStep st, String? code, String message) {
  final blocked = const {'browserCheck', 'login', 'blocked', 'limit'}.contains(code);
  st
    ..status = blocked ? CheckStatus.blocked : CheckStatus.fail
    ..code = blocked ? code : null
    ..detail = message;
}

/// Inside a step that tries several things, an error the whole checkup stops on.
bool _ending(SourceException e) => _ends(e.code) != null;

/// Runs every check on [s]. [onChange] hears after each step; [cancelled] stops between steps.
/// [samples] titles from the listing get one chapter each opened, picked by [seed] (random
/// when not given). [quick]: whether the site answers and its pages show, for comparing
/// networks or builds: no sampled chapters, and one feed and one filter.
/// [known]: also look closely at two titles and keep what was seen ([Checkup.look]). The known
/// answers for this extension are opened again and compared; with none yet, two of the listed
/// titles that opened are looked at.
Future<Checkup> checkSource(ExtensionSource s,
    {required ImageFetch fetch, void Function(Checkup)? onChange, bool Function()? cancelled, int? seed, int samples = 4, bool quick = false, List<SeenTitle>? known}) async {
  if (quick) samples = 0;
  final c = Checkup(s.id, s.name, '${s.ext.manifest['version'] ?? ''}', seed: seed ?? Random().nextInt(1 << 31));
  final clock = Stopwatch()..start();
  final trouble = {...s.ext.netTrouble};
  String? ended;
  final look = known == null ? null : c.look = Look();
  final opened = <({Gallery title, Gallery chapter})>[];
  final misnamed = <String>[];
  var named = 0;

  /// Whether the title opened is the one the list showed.
  void checkName(Gallery listed, Gallery g) {
    named++;
    if (!sameTitle(listed.title, g.title, [g.titleAlt, listed.titleAlt, for (final n in g.names) n.title])) {
      misnamed.add('“${listed.title}” opens “${g.title}”');
    }
  }

  // A server that gave one image and then the block page turned that request away, not the network.
  final served = <String>{};
  Future<Uint8List> image(Uri u) async {
    try {
      final bytes = await fetch(u);
      served.add(u.host);
      return bytes;
    } on NetworkBlocked catch (e) {
      if (served.contains(u.host)) throw Exception(e.message);
      rethrow;
    }
  }

  Future<T?> step<T>(String name, Future<T> Function(CheckStep) run) async {
    final st = CheckStep(name);
    c.steps.add(st);
    if (ended != null || (cancelled?.call() ?? false)) {
      st.detail = ended ?? 'stopped';
      return null;
    }
    final sw = Stopwatch()..start();
    int walls() => s.ext.netTrouble['blocked'] ?? 0;
    final before = walls();
    // Only the first list says it of the network: a site that gave one and blocks a later request
    // turns away what the extension asked.
    void failed(String? code, String message) {
      if (c.steps.length == 1 && walls() > before && _ends(code) == null) code = 'blocked';
      _failed(st, code, message);
      ended = _ends(code);
    }

    T? out;
    try {
      out = await run(st);
      st.status = st._warning == null ? CheckStatus.pass : CheckStatus.warn;
      if (st._warning != null) st.detail = st._warning!;
    } on _Skip catch (e) {
      st.detail = e.message;
    } on SourceException catch (e) {
      failed(e.code, e.message);
    } on ExtensionException catch (e) {
      failed(e.code, e.message);
    } on NetworkBlocked catch (e) {
      _failed(st, 'blocked', e.message);
    } catch (e) {
      failed(null, '$e'.replaceFirst('Exception: ', ''));
    }
    st.took = sw.elapsed;
    onChange?.call(c);
    return out;
  }

  final first = await step('Listing', (st) async {
    final p1 = await s.search(SearchQuery());
    if (p1.items.isEmpty) throw Exception('the first page is empty');
    st.detail = '${p1.items.length} on the first page';
    look?.listing.addAll([for (final g in p1.items.take(12)) (title: g.title, cover: null)]);
    // Different ids under one name: what a site shows a visitor it takes for a bot.
    final names = <String, Set<String>>{};
    for (final g in p1.items) {
      (names[g.title] ??= {}).add(g.id);
    }
    final most = names.entries.reduce((a, b) => b.value.length > a.value.length ? b : a);
    if (most.value.length >= 3 && most.value.length * 2 > p1.items.length) {
      throw Exception('${most.value.length} of ${p1.items.length} titles are called “${most.key}”');
    }
    if (p1.next != null) {
      final p2 = await s.search(SearchQuery(), cursor: p1.next);
      if (p2.items.isEmpty) {
        st.warn('${st.detail}; the second page is empty');
      } else if (p2.items.first.id == p1.items.first.id) {
        st.warn('${st.detail}; the second page repeats the first');
      } else {
        st.detail += ', ${p2.items.length} on the second';
      }
    }
    return p1.items;
  });

  await step('Feeds', (st) async {
    if (s.feeds.isEmpty) throw _Skip('none');
    final bad = <String>[], mine = <String>[];
    final feeds = s.feeds.entries.take(quick ? 1 : s.feeds.length).toList();
    for (final MapEntry(:key, :value) in feeds) {
      if (cancelled?.call() ?? false) break;
      try {
        if ((await s.search(SearchQuery(feed: key))).items.isEmpty) {
          // An account's own list (watched, followed) can just be empty.
          (s.accountFeeds.contains(key) ? mine : bad).add('$value: empty');
        }
      } on SourceException catch (e) {
        if (_ending(e)) rethrow;
        bad.add('$value: ${e.message}');
      }
    }
    if (bad.isNotEmpty) throw Exception(bad.join('; '));
    st.detail = feeds.length == s.feeds.length ? '${feeds.length} lists' : '${feeds.length} of ${s.feeds.length} lists';
    if (mine.isNotEmpty) st.warn('${st.detail}; ${mine.join('; ')}');
  });

  await step('Covers', (st) async {
    if (first == null) throw _Skip('no listing');
    final withCover = first.where((g) => g.thumb.isNotEmpty).take(3).toList();
    if (withCover.isEmpty) throw Exception('no item has a cover');
    final bad = <String>[];
    var walled = 0;
    for (final g in withCover) {
      try {
        final bytes = await image(Uri.parse(g.thumb));
        await _decodes(bytes, 'cover');
        final at = look?.listing.indexWhere((l) => l.title == g.title) ?? -1;
        if (at >= 0) look!.listing[at] = (title: g.title, cover: await SeenPicture.of(-1, bytes));
      } catch (e) {
        if (e is SourceException && _ending(e)) rethrow;
        if (e is NetworkBlocked) walled++;
        bad.add('${g.title}: ${'$e'.replaceFirst('Exception: ', '')}');
      }
    }
    if (walled == withCover.length) throw NetworkBlocked(bad.first);
    if (bad.length == withCover.length) throw Exception(bad.first);
    st.detail = '${withCover.length} decoded';
    if (bad.isNotEmpty) st.warn(bad.join('; '));
  });

  await step('Search', (st) async {
    if (first == null) throw _Skip('no listing');
    // One title can be one a site's search doesn't match (mixed scripts, odd words): it fails
    // only when none of three is found.
    final tried = <String>[];
    for (final g in first.take(3)) {
      if (cancelled?.call() ?? false) break;
      final words = searchWords(g.title);
      if (words.isEmpty || tried.any((t) => t.startsWith('"$words"'))) continue;
      final r = await s.search(SearchQuery(text: words));
      // The title is in the plain list too. On a small site the words may fit every title.
      if (first.length >= 10 && listEquals([for (final x in r.items) x.id], [for (final x in first) x.id])) {
        throw Exception('"$words" gives the plain list: the search ignores what is typed');
      }
      if (r.items.any((x) => x.id == g.id)) {
        st.detail = '"$words": ${r.items.length}';
        if (tried.isNotEmpty) st.warn('${st.detail}; ${tried.join('; ')}');
        return;
      }
      tried.add(r.items.isEmpty ? '"$words" found nothing' : '"$words": ${r.items.length}, without the title it came from');
    }
    if (tried.isEmpty) throw _Skip('no title to search for');
    if (tried.every((t) => t.endsWith('found nothing'))) throw Exception(tried.join('; '));
    st.warn(tried.join('; '));
  });

  final series = await step('Title page', (st) async {
    if (first == null) throw _Skip('no listing');
    // A title the site lists before it has chapters, or after taking it out, is the site's doing:
    // the next of the first ten, and a failure only when none opens.
    final empty = <String>[];
    Gallery? listed;
    late Gallery g;
    for (final item in first.take(10)) {
      if (empty.isNotEmpty && (cancelled?.call() ?? false)) break;
      try {
        g = await s.detail(item);
      } on SourceException catch (e) {
        if (e.code != 'notFound') rethrow;
        empty.add('${item.title}: ${e.message}');
        continue;
      }
      if (g.title.isEmpty) throw Exception('no title');
      if (g.isSeries && g.chapters.isEmpty) {
        empty.add('${g.title}: no chapters');
        continue;
      }
      listed = item;
      break;
    }
    if (listed == null) throw Exception(empty.join('; '));
    checkName(listed, g);
    if (empty.isNotEmpty) st.warn('${g.title}: ${g.isSeries ? '${g.chapters.length} chapters' : '${g.pages} pages'}; ${empty.join('; ')}');
    if (g.isSeries) {
      st.detail = '${g.title}: ${g.chapters.length} chapters';
      final n = [for (final ch in g.chapters) if (ch.number != null) ch.number!];
      for (var i = 1; i < n.length; i++) {
        if (n[i] < n[i - 1]) {
          st.warn('${st.detail}, not in reading order (${n[i - 1]} before ${n[i]})');
          break;
        }
      }
    } else {
      st.detail = '${g.title}: ${g.pages} pages';
    }
    // The title page shows its own cover, not the list's.
    if (g.thumb.isEmpty) {
      if (listed.thumb.isNotEmpty) st.warn('${st.detail}, but no cover (the list has one)');
    } else if (g.thumb != listed.thumb) {
      try {
        await _decodes(await image(Uri.parse(g.thumb)), 'cover');
      } catch (e) {
        if (e is SourceException && _ending(e)) rethrow;
        st.warn('${st.detail}, but its cover: ${'$e'.replaceFirst('Exception: ', '')}');
      }
    }
    if (g.cover.isNotEmpty && g.cover != g.thumb) {
      try {
        await _decodes(await image(Uri.parse(g.cover)), 'large cover');
      } catch (e) {
        if (e is SourceException && _ending(e)) rethrow;
        st.warn('${st.detail}, but its large cover: ${'$e'.replaceFirst('Exception: ', '')}');
      }
    }
    return g;
  });

  await step('Link', (st) async {
    if (series == null) throw _Skip('no title page');
    final url = s.webUrl(series).toString();
    if (url.isEmpty) return st.warn('the title page gives no link');
    final back = s.parseLink(url);
    if (back == null) throw Exception("its own link isn't recognised: $url");
    if (back.id != series.id) throw Exception('$url reads as ${back.id}, not ${series.id}');
  });

  await step('Pages', (st) async {
    if (series == null) throw _Skip('no title page');
    // A chapter the extension says the site lost isn't the extension's fault: try another. Old
    // chapters are lost together, so the last and the middle one next.
    final all = series.chapters;
    final chapters = series.isSeries ? {all.first, all.last, all[all.length ~/ 2]}.toList() : [null];
    final explained = <String>[];
    for (final ch in chapters) {
      try {
        final g = ch == null ? series : await s.chapter(series, ch.id);
        if (g.pages <= 0) throw Exception('${g.chapter.isEmpty ? g.title : 'chapter ${g.chapter}'}: no pages');
        for (final i in {0, g.pages - 1}) {
          await _decodes(await image(await s.pageUrl(g, i)), 'page ${i + 1}');
        }
        st.detail = '${g.pages} pages, first and last decoded';
        opened.add((title: series, chapter: g));
        if (explained.isNotEmpty) st.warn('${st.detail}; ${explained.join('; ')}');
        return;
      } on SourceException catch (e) {
        if (_ending(e)) rethrow;
        explained.add('${ch?.label ?? series.title}: ${e.message}');
      }
    }
    st.warn(explained.join('; '));
  });

  // One title's first chapter says little about the rest: a site's image hosts drop chapters
  // here and there. A few random ones, each from another title. A title that breaks is the
  // site's as often as the extension's, so another takes its place: two broken, or none that
  // opens, is a failure. One without chapters yet says nothing once others open.
  await step('Chapters', (st) async {
    if (first == null) throw _Skip('no listing');
    if (samples <= 0) throw _Skip('not asked for');
    final random = Random(c.seed);
    final titles = first.skip(1).toList()..shuffle(random);
    if (titles.isEmpty) throw _Skip('only one title listed');
    final broken = <String>[], empty = <String>[], explained = <String>[];
    var good = 0, walled = 0;
    for (var i = 0; i < titles.length && i < samples + broken.length + empty.length && broken.length < 2 && empty.length <= samples; i++) {
      if (cancelled?.call() ?? false) break;
      final item = titles[i];
      var what = item.title;
      try {
        final g = await s.detail(item);
        checkName(item, g);
        var chapter = g;
        if (g.isSeries) {
          if (g.chapters.isEmpty) {
            empty.add('$what: no chapters');
            continue;
          }
          final ch = g.chapters[random.nextInt(g.chapters.length)];
          what = '${g.title}, ${ch.label}';
          chapter = await s.chapter(g, ch.id);
        }
        if (chapter.pages <= 0) throw Exception('no pages');
        await _decodes(await image(await s.pageUrl(chapter, 0)), 'page 1');
        opened.add((title: g, chapter: chapter));
        good++;
      } on SourceException catch (e) {
        if (_ending(e)) rethrow;
        // The extension knew and said why (a site's lost upload): the reader shows that.
        explained.add('$what: ${e.message}');
      } catch (e) {
        if (e is NetworkBlocked) walled++;
        broken.add('$what: ${'$e'.replaceFirst('Exception: ', '')}');
      }
    }
    final wrong = [...broken, ...empty, ...explained];
    if (broken.length > 1 || (good == 0 && (broken.isNotEmpty || (empty.isNotEmpty && explained.isEmpty)))) {
      throw walled > 0 && walled == broken.length + empty.length ? NetworkBlocked(wrong.join('; ')) : Exception(wrong.join('; '));
    }
    st.detail = '$good of ${good + wrong.length} opened, first page decoded';
    if (wrong.isNotEmpty) st.warn('${st.detail}; ${wrong.join('; ')}');
  });

  await step('Names', (st) async {
    if (named == 0) throw _Skip('no title opened');
    if (misnamed.length * 2 > named) throw Exception(misnamed.join('; '));
    st.detail = '$named opened under the name listed';
    if (misnamed.isNotEmpty) st.warn(misnamed.join('; '));
  });

  /// The title as it is now, with its cover and some pages of [chapter]: [at], the ones a known
  /// answer has, and those [SeenTitle.pagesToSee] picks.
  Future<SeenTitle> see(Gallery g, Gallery chapter, {List<int> at = const [], bool closely = false}) async {
    SeenPicture? cover;
    if (g.thumb.isNotEmpty) {
      try {
        cover = await SeenPicture.of(-1, await image(Uri.parse(g.thumb)));
      } catch (e) {
        // Covers that don't load are the steps' above.
        if (e is SourceException && _ending(e)) rethrow;
      }
    }
    final pictures = <SeenPicture>[];
    final usual = SeenTitle.pagesToSee(chapter.pages);
    for (final i in {...usual, ...at.where((i) => i < chapter.pages), if (closely) ...SeenTitle.pagesToSee(chapter.pages, closely: true)}) {
      final Uint8List bytes;
      try {
        bytes = await image(await s.pageUrl(chapter, i));
      } on SourceException catch (e) {
        // The site asked to slow down: what it was asked for beyond the usual pages can wait.
        if (e.code == 'limit' && !usual.contains(i)) break;
        rethrow;
      }
      await _decodes(bytes, '${g.title}, page ${i + 1}');
      pictures.add(await SeenPicture.of(i, bytes));
    }
    pictures.sort((a, b) => a.page - b.page);
    return SeenTitle(
      id: g.id,
      title: g.title,
      url: '${s.webUrl(g)}',
      series: g.isSeries,
      chapters: g.chapters.length,
      numbers: [for (final ch in g.chapters) ?ch.number],
      cover: cover,
      chapter: chapter.chapter,
      chapterLabel: chapter.chapterTitle,
      chapterNumber: chapter.chapterNumber,
      pages: chapter.pages,
      pictures: pictures,
    );
  }

  int shortest(List<int> pages) => pages.isEmpty ? -1 : pages.indexOf(pages.reduce(min));

  if (look != null) {
    await step('Known titles', (st) async {
      final wrong = <String>[], changed = <String>[];
      if (known!.isEmpty) {
        // The longest list is the one a site cuts short, so it says most.
        final picked = {for (final o in opened) o.title.id: o}.values.toList()
          ..sort((a, b) => b.title.chapters.length.compareTo(a.title.chapters.length));
        if (picked.isEmpty) throw _Skip('no title opened');
        final two = picked.take(2).toList(), short = shortest([for (final o in two) o.chapter.pages]);
        for (final (i, o) in two.indexed) {
          look.titles.add(await see(o.title, o.chapter, closely: i == short));
        }
      }
      var gone = 0;
      final short = shortest([for (final k in known) k.pages]);
      for (final (i, k) in known.indexed) {
        if (cancelled?.call() ?? false) break;
        final Gallery g;
        try {
          g = await s.detail(Gallery(source: s.id, id: k.id, title: k.title, kind: k.series ? 'series' : 'gallery'));
        } on SourceException catch (e) {
          if (e.code != 'notFound') rethrow;
          gone++;
          changed.add('${k.title}: ${e.message}');
          continue;
        }
        final ch = k.series ? k.chapterIn(g) : null;
        final chapter = ch != null ? await s.chapter(g, ch.id) : g;
        final now = await see(g, chapter, at: chapter.pages == k.pages ? [for (final p in k.pictures) p.page] : const [], closely: i == short);
        look.titles.add(now);
        final d = k.compare(now);
        wrong.addAll([for (final x in d.wrong) '${k.title}: $x']);
        changed.addAll([for (final x in d.changed) '${k.title}: $x']);
      }
      if (known.isNotEmpty && gone == known.length) wrong.add('none of the known titles is there any more');
      for (final t in look.titles) {
        final p = t.pictures;
        if (p.length > 2 && !p.first.print.blank && p.skip(1).every((x) => x.print.same(p.first.print))) {
          wrong.add('${t.title}: the same picture on pages ${[for (final x in p) x.page + 1].join(', ')}');
        }
      }
      // First and last pages are often a group's credits; the middle one is the title's own.
      if (look.titles case [final a, final b] when a.pictures.length > 2 && b.pictures.length > 2) {
        final x = a.middle.print, y = b.middle.print;
        if (!x.blank && x.same(y)) wrong.add('${a.title} and ${b.title} have the same page');
      }
      if (wrong.isNotEmpty) throw Exception([...wrong, ...changed].join('; '));
      st.detail = known.isEmpty ? 'none yet: looked at ${look.titles.length}' : '${known.length} as known';
      if (changed.isNotEmpty) st.warn(changed.join('; '));
    });
  }

  await step('Suggestions', (st) async {
    final tag = series?.tags.where((t) => t.name.length >= 3).firstOrNull;
    if (tag == null) throw _Skip('no tag to type');
    final r = await s.suggest(tag.name.substring(0, 3));
    st.detail = r.isEmpty ? 'none offered' : '${r.length} for "${tag.name.substring(0, 3)}"';
  });

  await step('Updated titles', (st) async {
    if (!await s.listsUpdates) throw _Skip('none');
    final r = await s.updated(DateTime.now().subtract(const Duration(days: 7)));
    if (r.items.isEmpty) throw Exception('the list is empty');
    st.detail = '${r.items.length} on the first page';
    final dates = [for (final i in r.items) ?i.updated];
    if (dates.isEmpty) return st.warn('${st.detail}, none dated: Hon can only use the list when it ends');
    // A title edited lately can come early with an old date; Hon allows for a few.
    var newer = 0;
    for (var i = 1; i < dates.length; i++) {
      if (dates[i].isAfter(dates[i - 1].add(const Duration(days: 1)))) newer++;
    }
    if (newer * 4 > dates.length) return st.warn('${st.detail}, not newest first');
  });

  await step('Filters', (st) async {
    final fs = s.filters.take(quick ? 1 : 12).toList();
    if (fs.isEmpty) throw _Skip('none');
    final bad = <String>[], idle = <String>[];
    bool plain(ResultPage r) => first != null && first.length >= 10 && listEquals([for (final x in r.items) x.id], [for (final x in first) x.id]);
    for (final f in fs) {
      if (cancelled?.call() ?? false) break;
      final v = switch (f.type) {
        'toggle' => !(f.fallback == true),
        'select' => f.options.map((o) => o.value).where((o) => o != f.fallback).firstOrNull,
        'multiselect' => f.options.isEmpty ? null : [f.options.first.value],
        _ => null,
      };
      if (v == null) continue;
      try {
        final r = await s.search(SearchQuery(filters: {f.key: v}));
        // One option can fit a whole page ("Ongoing" and the latest updates), three hardly.
        if (look == null || !plain(r) || !const {'select', 'multiselect'}.contains(f.type)) continue;
        final others = [for (final o in f.options) if (o.value != f.fallback && o.value != v && !(v is List && v.contains(o.value))) o.value];
        if (others.length < 2) continue;
        var changes = false;
        for (final o in [others.last, others[(others.length - 1) ~/ 2]]) {
          changes = changes || !plain(await s.search(SearchQuery(filters: {f.key: f.type == 'select' ? o : [o]})));
        }
        if (!changes) idle.add(f.label);
      } on SourceException catch (e) {
        if (_ending(e)) rethrow;
        bad.add('${f.label}: ${e.message}');
      }
    }
    if (bad.isNotEmpty) throw Exception(bad.join('; '));
    st.detail = '${fs.length} tried';
    if (idle.isNotEmpty) st.warn('${st.detail}; the list stays the same whatever is picked in ${idle.join(', ')}');
  });

  await step('Self-tests', (st) async {
    final r = await s.ext.selfTest();
    if (r.isEmpty) throw _Skip('none');
    final failed = [for (final t in r) if (!t.passed) '${t.name}: ${t.error?.message}'];
    for (final code in ['login', 'browserCheck', 'limit']) {
      if (r.any((t) => t.error?.code == code)) throw SourceException(failed.join('; '), code: code);
    }
    if (failed.isNotEmpty) throw Exception(failed.join('; '));
    st.detail = '${r.length} passed';
  });

  c
    ..took = clock.elapsed
    ..net = {
      for (final MapEntry(:key, :value) in s.ext.netTrouble.entries)
        if (value > (trouble[key] ?? 0)) key: value - (trouble[key] ?? 0),
    }
    ..done = true;
  onChange?.call(c);
  return c;
}

/// Readable text of a run, for a report or an issue.
String checkupText(List<Checkup> runs, {required String hon, required String platform}) {
  final b = StringBuffer('Hon $hon on $platform, ${DateTime.now().toUtc().toIso8601String()}\n');
  for (final c in runs) {
    b.writeln('\n${c.name} ${c.version}: ${c.done ? '' : 'unfinished, '}${c.status.name} (${(c.took.inMilliseconds / 1000).toStringAsFixed(1)} s)');
    for (final s in c.steps) {
      b.writeln('  ${s.status.name.padRight(7)} ${s.name}${s.detail.isEmpty ? '' : ': ${s.detail}'}'
          '${s.status == CheckStatus.skipped ? '' : ' (${s.took.inMilliseconds} ms)'}');
    }
    if (c.net.isNotEmpty) b.writeln('  The site\'s answers: ${[for (final MapEntry(:key, :value) in c.net.entries) '$value $key'].join(', ')}');
  }
  return b.toString();
}

/// What a checkup of the extension with manifest [m] reaches: its `hosts` and `fetchHosts`, a
/// wildcard as its domain.
Set<String> checkupHosts(Map<String, Object?> m) => {
      for (final key in const ['hosts', 'fetchHosts'])
        if (m[key] case final List l)
          for (final h in l)
            if ('$h'.replaceFirst('*.', '') case final x when x.contains('.') && !x.endsWith('.')) x,
    };

bool _shareHost(Set<String> a, Set<String> b) => a.any((x) => b.any((y) => x == y || x.endsWith('.$y') || y.endsWith('.$x')));

/// Runs [check] over [items], [jobs] at a time, never two whose [hosts] are shared, so sites on
/// the same servers (a shared image host) never get two checkups at once. [check] is told its
/// worker's number, below [jobs], for what each worker keeps (an app, a proxy). A [stop] starts
/// no more.
Future<void> checkApart<T>(List<T> items,
    {required Set<String> Function(T item) hosts,
    required Future<void> Function(T item, int worker) check,
    int jobs = 4,
    Stop? stop}) async {
  final pool = Pool(jobs.clamp(1, max(1, items.length)), clash: _shareHost);
  final free = [for (var w = pool.limit - 1; w >= 0; w--) w];
  await Future.wait([
    for (final item in items)
      pool.run(() async {
        final w = free.removeLast();
        try {
          await check(item, w);
        } finally {
          free.add(w);
        }
      }, stop: stop, apart: hosts(item)).catchError((Object _) {}, test: (e) => e is Stopped),
  ]);
}
