import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/comic_info.dart';
import 'package:hon/core/local_works.dart';
import 'package:path/path.dart' as p;

import 'support/local_files.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('hon-works'));
  tearDown(() => dir.delete(recursive: true));

  String at(String path) => p.joinAll([dir.path, ...path.split('/')]);
  FoundWorks find(List<String> picked) => findWorksSync([for (final x in picked) at(x)]);
  List<String> shown(LocalWork w) => [for (final c in w.chapters) '${c.number} ${c.label}'];

  group('names', () {
    void reads(List<String> names, String stem, List<double?> numbers) {
      final r = readNumbers(names);
      expect(r?.stem, stem, reason: '$names');
      expect(r?.numbers, numbers, reason: '$names');
    }

    test('chapters, volumes and plain numbers', () {
      reads(['Chapter 1', 'Chapter 2.5'], '', [1, 2.5]);
      reads(['Naruto - Chapter 1 - The Start', 'Naruto - Chapter 2'], 'Naruto', [1, 2]);
      reads(['One_Punch_v01_c003 [Group]', 'One_Punch_v01_c004 [Other]'], 'One Punch', [3, 4]);
      reads(['Berserk v01 (2003) (Digital)', 'Berserk v02 (2004) (Digital)'], 'Berserk', [1, 2]);
      reads(['001', '002', '010'], '', [1, 2, 10]);
      reads(['01 The Door', '02 The Key'], '', [1, 2]);
      reads(['20th Century Boys 01', '20th Century Boys 02'], '20th Century Boys', [1, 2]);
      reads(['Capítulo 3', 'Capítulo 4'], '', [3, 4]);
      reads(['Saga #1', 'Saga #2'], 'Saga', [1, 2]);
    });

    test('a number in a title that starts with one is not its chapter', () => reads(['7 Seeds 01', '7 Seeds 02'], '7 Seeds', [1, 2]));

    test('numbers that start over in each volume are left out, since equal ones pass for copies of one chapter',
        () => reads(['v01 c1', 'v01 c2', 'v02 c1'], '', [null, null, null]));

    test('titles with nothing in common are not a series', () {
      expect(readNumbers(['Akira', 'Domu']), isNull);
      expect(readNumbers(['Akira 1', 'Domu 2']), isNull);
    });
  });

  group('ComicInfo.xml', () {
    test('its fields', () {
      final c = ComicInfo.parse('''<?xml version="1.0"?>
<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <!-- <Series>Not this</Series> -->
  <Series>Tom &amp; Jerry</Series><Number>4.5</Number><Title><![CDATA[A <b> & c]]></Title>
  <Summary>Line one&#10;caf&#xE9;</Summary><Year>2020</Year><Month>3</Month>
  <Writer>Ann, Bob</Writer><Penciller>Cy</Penciller><Inker>cy</Inker><Genre>Action, Drama</Genre>
  <LanguageISO>es-MX</LanguageISO><Web>https://example.com/a https://example.com/b</Web><Notes />
</ComicInfo>''')!;
      expect((c.series, c.number, c.title, c.summary), ('Tom & Jerry', 4.5, 'A <b> & c', 'Line one\ncafé'));
      expect([for (final t in c.tags) t.key], ['author:Ann', 'author:Bob', 'artist:Cy', 'genre:Action', 'genre:Drama', 'language:spanish']);
      expect((c.date, c.web), (DateTime(2020, 3), 'https://example.com/a'));
    });

    test('what is not one, or is broken', () {
      expect(ComicInfo.parse('<html></html>'), isNull);
      expect(ComicInfo.parse('<ComicInfo><Manga>YesAndRightToLeft</Manga></ComicInfo>')!.rightToLeft, isTrue);
      expect(ComicInfo.parse('<ComicInfo><Manga>Yes</Manga></ComicInfo>')!.rightToLeft, isFalse);
      final c = ComicInfo.parse('<ComicInfo><Series>Cut</Series><Number>x</Number><Web>javascript:x</Web><Title>Unclosed')!;
      expect((c.series, c.number, c.web, c.title), ('Cut', null, '', ''));
    });
  });

  group('layouts', () {
    test('an archive or a folder of images is one title', () {
      cbz(at('Akira.cbz'), pages: 3);
      images(at('Domu'), 2);
      final f = find(['Akira.cbz', 'Domu']);
      expect([for (final w in f.works) (w.title, w.series, w.parts.single.pages)], unorderedEquals([('Akira', false, 3), ('Domu', false, 2)]));
      expect(f.refused, isEmpty);
    });

    test('a folder of chapters is a series, in number order, named by its folder', () {
      cbz(at('My Series/Chapter 10.cbz'));
      cbz(at('My Series/Chapter 2 - Rain.cbz'));
      images(at('My Series/Chapter 1'), 2);
      final w = find(['My Series']).works.single;
      expect((w.title, w.series), ('My Series', true));
      expect(shown(w), ['1.0 Chapter 1', '2.0 Chapter 2 - Rain', '10.0 Chapter 10']);
    });

    test('a folder of several series and titles gives each', () {
      for (final n in ['1', '2']) {
        cbz(at('Comics/Alpha/Alpha $n.cbz'));
        cbz(at('Comics/Beta $n.cbz'));
      }
      cbz(at('Comics/Lone.cbz'));
      final f = find(['Comics']);
      expect([for (final w in f.works) (w.title, w.parts.length)], unorderedEquals([('Alpha', 2), ('Beta', 2), ('Lone', 1)]));
    });

    test('chapters kept in volume folders are one series', () {
      for (final (v, c) in [(1, 1), (1, 2), (2, 1)]) {
        images(at('Saga/Volume $v/Chapter $c'), 1);
      }
      final w = find(['Saga']).works.single;
      expect(w.title, 'Saga');
      expect([for (final x in w.parts) x.name], ['Volume 1 Chapter 1', 'Volume 1 Chapter 2', 'Volume 2 Chapter 1']);
      expect([for (final c in w.chapters) c.number], [null, null, null]);
    });

    test('files that name their series and volume keep their numbers in volume folders too', () {
      for (final x in ['River Song v01 c001', 'River Song v01 c002', 'Volume 2/River Song v02 c003', 'Volume 2/River Song c004', 'Volume 2/River Song v02 c005 - The Mouth']) {
        cbz(at('River Song/$x.cbz'));
      }
      final w = find(['River Song']).works.single;
      expect(w.title, 'River Song');
      expect([for (final c in w.chapters) (c.number, c.title)], [(1, ''), (2, ''), (3, ''), (4, ''), (5, 'c005 - The Mouth')]);
    });

    test('ComicInfo names the series and numbers the chapters whatever the files are called', () {
      cbz(at('x/aaa.cbz'), comicInfo: '<ComicInfo><Series>Real Name</Series><Number>2</Number><Title>Second</Title></ComicInfo>');
      cbz(at('x/bbb.cbz'), comicInfo: '<ComicInfo><Series>Real Name</Series><Number>1</Number></ComicInfo>');
      final w = find(['x']).works.single;
      expect((w.title, w.series), ('Real Name', true));
      expect([for (final c in w.chapters) (c.number, c.title)], [(1, 'bbb'), (2, '2. Second')]);
    });

    test('chapters picked one by one are named by their folder, unless it is where Hon keeps copies', () {
      cbz(at('inbox/Paper Boat/Chapter 1.cbz'));
      cbz(at('inbox/Paper Boat/Chapter 2.cbz'));
      cbz(at('inbox/Chapter 3.cbz'));
      List<String> titles(List<String> picked) => [for (final w in findWorksSync([for (final x in picked) at(x)], nameless: at('inbox')).works) w.title];
      expect(titles(['inbox/Paper Boat/Chapter 1.cbz', 'inbox/Paper Boat/Chapter 2.cbz']), ['Paper Boat']);
      expect(titles(['inbox/Chapter 3.cbz']), ['Chapter 3']);
    });

    test('images picked one by one are one title, named by their folder', () {
      images(at('Trip'), 3);
      final w = find(['Trip/2.png', 'Trip/1.png']).works.single;
      expect((w.title, w.parts.single.pages), ('Trip', 2));
      expect([for (final x in w.parts.single.images) p.basename(x)], ['1.png', '2.png']);
    });

    test('hidden files, a download still going and what a Mac leaves are not titles', () {
      images(at('All/.thumbs'), 1);
      images(at('All/__MACOSX'), 1);
      images(at('All/Going'), 1);
      File(at('All/Going/.incomplete')).writeAsStringSync('x');
      cbz(at('All/Good.cbz'));
      expect([for (final w in find(['All']).works) w.title], ['Good']);
    });

    test('what cannot be read says why', () {
      File(at('a.cbr')).writeAsStringSync('Rar!');
      File(at('b.cbz')).writeAsStringSync('not a zip');
      File(at('c.cbz')).writeAsBytesSync(ZipEncoder().encode(Archive()..addFile(ArchiveFile.string('readme.txt', 'x'))));
      Directory(at('d')).createSync();
      File(at('e.cbz')).writeAsStringSync('Rar!\x1a\x07');
      cbz(at('f.cbz'), pages: 3);
      final cut = File(at('f.cbz')).readAsBytesSync();
      File(at('f.cbz')).writeAsBytesSync(cut.sublist(0, cut.length ~/ 2));
      final f = find(['a.cbr', 'b.cbz', 'c.cbz', 'd', 'e.cbz', 'f.cbz']);
      expect(f.works, isEmpty);
      expect([for (final r in f.refused) (r.name, r.why)], [
        ('a.cbr', "CBR files aren't supported"),
        ('b.cbz', 'This archive is damaged'),
        ('c.cbz', 'No images in it'),
        ('d', 'No images or archives in it'),
        ('e.cbz', "It's a RAR archive, which isn't supported"),
        ('f.cbz', 'This archive is damaged'),
      ]);
    });
  });
}
