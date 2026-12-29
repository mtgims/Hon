import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/fold.dart';
import 'package:hon/core/history.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/versions.dart' show titleKey;

void main() {
  test('case, accents and full width do not matter', () {
    const same = {
      'Página': 'pagina', 'Pokémon': 'pokemon', 'AÑO': 'ano', 'Größe': 'grosse', 'Łódź': 'lodz', 'İstanbul': 'istanbul',
      'Tiếng Việt': 'tieng viet', 'Dōjin Kūgyō': 'dojin kugyo', 'Ｒｅ：Ｚｅｒｏ　２': 're:zero 2', 'Œuvre Æon': 'oeuvre aeon',
    };
    for (final MapEntry(:key, :value) in same.entries) {
      expect(fold(key), value);
    }
  });

  test('an accent apart from its letter counts as one on it', () {
    expect(fold('Pa\u0301gina'), 'pagina');
    expect(fold('Vie\u0323\u0302t'), 'viet');
  });

  test('other scripts keep their marks, which make another letter', () {
    expect(fold('Мой'), 'мой');
    expect(fold('Мои\u0306'), 'мои\u0306');
    expect(fold('ガラス'), 'ガラス');
    expect(fold('나 혼자만'), '나 혼자만');
  });

  test('the library finds a title, a tag and an uploader without their accents, and the other way round', () {
    final g = Gallery(source: 'site', id: '1', title: 'Página en blanco', titleAlt: 'Ｂｌａｎｋ', uploader: 'José', tags: [Tag('tag', 'acción'), Tag('artist', 'Núñez')]);
    for (final q in ['pagina', 'página', 'PÁGINA', 'blank', 'accion', 'tag:accion', 'artist:nunez', 'uploader:jose', 'title:pagina']) {
      expect(matchesLocal(g, q), isTrue, reason: q);
    }
    expect(matchesLocal(g, '-pagina'), isFalse);
    expect(matchesLocal(g, 'paginas'), isFalse);
  });

  test('History finds a title without its accents', () async {
    final h = History.memory(Settings());
    h.record(Gallery(source: 'site', id: '1', title: 'Pokémon', pages: 5), 1);
    h.record(Gallery(source: 'site', id: '2', title: 'Otro', pages: 5), 1);
    final (found, _) = await h.latestEntries(query: 'pokemon');
    expect([for (final e in found) e.gallery.title], ['Pokémon']);
  });

  test('titles are the same work with full-width or uncommon letters too', () {
    expect(titleKey('Ｒｅ：Ｚｅｒｏ'), titleKey('Re:Zero'));
    expect(titleKey('Łowca'), titleKey('lowca'));
  });

  test('titles sort with their accents aside', () {
    final titles = [for (final t in ['Zorro', 'Águila', 'Barco']) Gallery(source: 's', id: t, title: t)];
    titles.sort((a, b) => foldedTitle(a).compareTo(foldedTitle(b)));
    expect([for (final g in titles) g.title], ['Águila', 'Barco', 'Zorro']);
  });
}
