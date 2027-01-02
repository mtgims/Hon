import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

import '../core/doubt.dart';
import '../core/images.dart';
import '../core/models.dart';

/// What a picture looks like, in 16×16 levels of brightness: the same for a picture saved again
/// at another size or quality, and another for another page.
class PicturePrint {
  static const _side = 16;

  /// The most two copies of one picture differ by, on average, out of 255.
  static const _copies = 6.0;
  final Uint8List light;
  PicturePrint(this.light);

  static PicturePrint? parse(Object? s) {
    if (s is! String) return null;
    try {
      final light = base64Decode(s);
      return light.length == _side * _side ? PicturePrint(light) : null;
    } on FormatException {
      return null;
    }
  }

  factory PicturePrint.of(Uint8List rgba, int width, int height) {
    final light = Uint8List(_side * _side);
    for (var y = 0; y < _side; y++) {
      final top = y * height ~/ _side, bottom = max(top + 1, (y + 1) * height ~/ _side);
      for (var x = 0; x < _side; x++) {
        final left = x * width ~/ _side, right = max(left + 1, (x + 1) * width ~/ _side);
        var sum = 0;
        for (var j = top; j < bottom; j++) {
          for (var i = left; i < right; i++) {
            final at = (j * width + i) * 4;
            sum += rgba[at] * 3 + rgba[at + 1] * 6 + rgba[at + 2];
          }
        }
        light[y * _side + x] = sum ~/ ((bottom - top) * (right - left) * 10);
      }
    }
    return PicturePrint(light);
  }

  double differs(PicturePrint o) {
    var sum = 0;
    for (var i = 0; i < light.length; i++) {
      sum += (light[i] - o.light[i]).abs();
    }
    return sum / light.length;
  }

  bool same(PicturePrint o) => differs(o) <= _copies;

  /// A blank page is like any other blank page, so being the same says nothing.
  bool get blank => light.reduce(max) - light.reduce(min) < 24;

  String toJson() => base64Encode(light);
}

class SeenPicture {
  /// 0-based; -1 for a cover.
  final int page;
  final PicturePrint print;

  /// Small, for a person to look at; never kept with a known answer.
  final Uint8List? jpeg;
  SeenPicture(this.page, this.print, [this.jpeg]);

  static SeenPicture? parse(Object? j) {
    if (j is! Map) return null;
    final print = PicturePrint.parse(j['print']);
    return print == null || j['page'] is! int ? null : SeenPicture(j['page'] as int, print);
  }

  Map<String, Object?> toJson() => {'page': page, 'print': print.toJson(), if (jpeg != null) 'jpeg': base64Encode(jpeg!)};

  static const _width = 240, _tallest = 480;

  /// Throws what the decoder throws when [bytes] isn't a picture.
  static Future<SeenPicture> of(int page, Uint8List bytes) async {
    final codec = await decodeImageBuffer(await imageBuffer(bytes), getTargetSize: (w, h) {
      final k = min(1.0, _width / w);
      return ui.TargetImageSize(width: max(1, (w * k).round()), height: max(1, (h * k).round()));
    });
    try {
      final image = (await codec.getNextFrame()).image;
      try {
        final w = image.width, h = image.height;
        final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
        final top = img.Image.fromBytes(width: w, height: min(h, _tallest), bytes: rgba.buffer, bytesOffset: rgba.offsetInBytes, numChannels: 4);
        return SeenPicture(page, PicturePrint.of(rgba, w, h), img.encodeJpg(top, quality: 70));
      } finally {
        image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }
}

/// A title as an extension showed it: its name, chapters, cover, and some pages of one chapter.
/// One a person found right is a known answer, which later checkups compare with ([compare]).
class SeenTitle {
  final String id, title, url;
  final bool series;
  final int chapters;

  /// The chapters' numbers, in the extension's order.
  final List<double> numbers;
  final SeenPicture? cover;

  /// The chapter whose [pages] were counted and [pictures] taken; empty for a gallery.
  final String chapter, chapterLabel;
  final double? chapterNumber;
  final int pages;
  final List<SeenPicture> pictures;

  SeenTitle({
    required this.id,
    required this.title,
    this.url = '',
    this.series = true,
    this.chapters = 0,
    this.numbers = const [],
    this.cover,
    this.chapter = '',
    this.chapterLabel = '',
    this.chapterNumber,
    this.pages = 0,
    this.pictures = const [],
  });

  static SeenTitle? parse(Object? j) {
    if (j is! Map || j['id'] is! String || j['title'] is! String) return null;
    String text(String k) => j[k] is String ? j[k] as String : '';
    int count(String k) => j[k] is int ? j[k] as int : 0;
    return SeenTitle(
      id: j['id'] as String,
      title: j['title'] as String,
      url: text('url'),
      series: j['series'] != false,
      chapters: count('chapters'),
      numbers: [for (final n in j['numbers'] is List ? j['numbers'] as List : const []) if (n is num) n.toDouble()],
      cover: SeenPicture.parse(j['cover']),
      chapter: text('chapter'),
      chapterLabel: text('chapterLabel'),
      chapterNumber: j['chapterNumber'] is num ? (j['chapterNumber'] as num).toDouble() : null,
      pages: count('pages'),
      pictures: [for (final p in j['pictures'] is List ? j['pictures'] as List : const []) ?SeenPicture.parse(p)],
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'url': url,
        'series': series,
        'chapters': chapters,
        'numbers': numbers,
        if (cover != null) 'cover': cover!.toJson(),
        'chapter': chapter,
        'chapterLabel': chapterLabel,
        if (chapterNumber != null) 'chapterNumber': chapterNumber,
        'pages': pages,
        'pictures': [for (final p in pictures) p.toJson()],
      };

  /// The one nearest the chapter's middle.
  SeenPicture get middle => pictures.reduce((a, b) => (b.page - pages ~/ 2).abs() < (a.page - pages ~/ 2).abs() ? b : a);

  /// Most pages looked at of the title with the shortest chapter.
  static const mostPages = 20;

  /// Which of [pages] to look at: first, middle and last, or spread over all of them when
  /// [closely], every one of a short chapter.
  static List<int> pagesToSee(int pages, {bool closely = false}) {
    if (pages <= 0) return const [];
    if (!closely) return {0, pages ~/ 2, pages - 1}.toList();
    if (pages <= mostPages) return [for (var i = 0; i < pages; i++) i];
    return [for (var i = 0; i < mostPages; i++) i * (pages - 1) ~/ (mostPages - 1)];
  }

  /// The chapter of [now] this title's pictures are of: another upload of the same number when
  /// its own is gone.
  Chapter? chapterIn(Gallery now) =>
      now.chapters.where((c) => c.id == chapter).firstOrNull ??
      (chapterNumber == null ? null : now.chapters.where((c) => c.number == chapterNumber).firstOrNull);

  /// How [now] differs from this known answer: [wrong] is what a site doesn't do by itself,
  /// [changed] what it may (a new cover, a chapter or two taken down, a credits page more).
  ({List<String> wrong, List<String> changed}) compare(SeenTitle now) {
    final wrong = <String>[], changed = <String>[];
    if (!sameTitle(title, now.title)) wrong.add('the title is now “${now.title}”');
    if (series) {
      final have = now.numbers.toSet();
      final lost = numbers.toSet().where((n) => !have.contains(n)).toList()..sort();
      final short = lost.isEmpty ? chapters - now.chapters : 0;
      if (lost.isNotEmpty) {
        (lost.length > 2 ? wrong : changed).add('${lost.length} of ${numbers.toSet().length} chapters are gone (${numberRanges(lost)})');
      } else if (short > 0) {
        // Every number is still there: other uploads of some went, or ones without a number.
        (numbers.isEmpty && short > 2 ? wrong : changed).add('${now.chapters} chapters, $chapters before');
      }
      if (numbers.length > 1 && now.numbers.length > 1 && (numbers.first - numbers.last) * (now.numbers.first - now.numbers.last) < 0) {
        wrong.add('the chapters are in the opposite order');
      }
    }
    if (cover != null && now.cover != null && !cover!.print.same(now.cover!.print)) changed.add('another cover');
    final where = chapterLabel.isEmpty ? '' : '$chapterLabel: ';
    if (now.pages != pages && (chapter == now.chapter || now.chapter.isEmpty)) {
      ((now.pages - pages).abs() > 2 ? wrong : changed).add('$where${now.pages} pages, $pages before');
    } else if (chapter == now.chapter) {
      final other = [
        for (final p in pictures)
          if (now.pictures.where((x) => x.page == p.page).firstOrNull case final x? when !p.print.same(x.print)) p.page + 1,
      ];
      if (other.isNotEmpty) wrong.add('$where${other.length == 1 ? 'page ${other.single} is another picture' : 'pages ${other.join(', ')} are other pictures'}');
    }
    return (wrong: wrong, changed: changed);
  }
}

/// `1–3, 5` for 1, 2, 3 and 5.
String numberRanges(List<double> sorted) {
  String name(double n) => n == n.roundToDouble() ? '${n.round()}' : '$n';
  final out = <String>[];
  for (var i = 0; i < sorted.length;) {
    var j = i;
    while (j + 1 < sorted.length && sorted[j + 1] - sorted[j] <= 1) {
      j++;
    }
    out.add(i == j ? name(sorted[i]) : '${name(sorted[i])}–${name(sorted[j])}');
    i = j + 1;
  }
  return out.length > 6 ? '${out.take(6).join(', ')}…' : out.join(', ');
}

/// What a checkup saw, for a person to judge.
class Look {
  final listing = <({String title, SeenPicture? cover})>[];
  final titles = <SeenTitle>[];

  Map<String, Object?> toJson() => {
        'listing': [for (final l in listing) {'title': l.title, if (l.cover != null) 'cover': l.cover!.toJson()}],
        'titles': [for (final t in titles) t.toJson()],
      };
}
