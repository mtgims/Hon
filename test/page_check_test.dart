import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/image_size.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/page_check.dart';
import 'package:hon/sources/source.dart' show SourceException;
import 'package:image/image.dart' as img;

/// The start of 37×91 files from ImageMagick and avifenc.
const _starts = {
  'lossy WebP': 'UklGRlYAAABXRUJQVlA4IEoAAAAwBACdASolAFsAPm0=',
  'lossless WebP': 'UklGRiIAAABXRUJQVlA4TBUAAAAvJIAWAAcQ/Y/+B4A=',
  'WebP with alpha': 'UklGRoYAAABXRUJQVlA4WAoAAAAQAAAAJAAAWgAAQUw=',
  'AVIF': 'AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUEAAADrbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAOcGl0bQAAAAAAAQAAAB5pbG9jAAAAAEQAAAEA'
      'AQAAAAEAAAETAAAALQAAAChpaW5mAAAAAAABAAAAGmluZmUCAAAAAAEAAGF2MDFDb2xvcgAAAABqaXBycAAAAEtpcGNvAAAAFGlzcGUAAAAAAAAAJQAAAFsAAAAQcGl4aQAAAAADCAgI',
  'progressive JPEG': '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/2wBDAQMDAwQDBAgEBAgQCwkL'
      'EBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBD/wgARCABbACUDAREAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAc=',
};

/// Whole 12×20 files from ImageMagick and avifenc.
const _whole = {
  'lossy WebP': 'UklGRm4AAABXRUJQVlA4IGIAAACQBQCdASoMABQAPm0qkUWkIqGYBABABsS2AE6ZQjgbyD8APxu5ALsBkf9wC3/wHkgFeLBDIAD+9D56jPjW8L7v3C8QYZGv/vJqkAOiJ2QIF9Trn6vK'
      'vppFF3PyAvywzQAAAA==',
  'lossless WebP': 'UklGRjwAAABXRUJQVlA4TDAAAAAvC8AEALmM6H/souDR/4CCtm0Y8wfeXQACAcJ/LgHmP8gGKAqTSxySEqHb+Xn5MgA=',
  'AVIF': 'AAAAHGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZgAAAOttZXRhAAAAAAAAACFoZGxyAAAAAAAAAABwaWN0AAAAAAAAAAAAAAAAAAAAAA5waXRtAAAAAAABAAAAHmlsb2MAAAAARAAAAQAB'
      'AAAAAQAAAQ8AAABQAAAAKGlpbmYAAAAAAAEAAAAaaW5mZQIAAAAAAQAAYXYwMUNvbG9yAAAAAGppcHJwAAAAS2lwY28AAAAUaXNwZQAAAAAAAAAMAAAAFAAAABBwaXhpAAAAAAMMDAwA'
      'AAAMYXYxQ4FAYAAAAAATY29scm5jbHgAAQACAAaAAAAAF2lwbWEAAAAAAAAAAQABBAECgwQAAABYbWRhdBIACglYDS5taAgQNEAyQRlCYwTE000zQSAA7w1rLgdeOGk+KjLhY/m+MJbk'
      'hBTqucB5wu+J6oCMFoZaOGhYnQ0yqRq1JsaPKLTRrtU8ysQG',
  'progressive JPEG': '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcgLikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//2wBDAQ4ODhMREyYVFSZP'
      'NS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0//wgARCAAUAAwDASIAAhEBAxEB/8QAFgABAQEAAAAAAAAAAAAAAAAAAAMF/8QAFQEBAQAA'
      'AAAAAAAAAAAAAAAABQP/2gAMAwEAAhADEAAAAcxFdOQbH//EABYQAQEBAAAAAAAAAAAAAAAAABEAEP/aAAgBAQABBQJmZ3//xAAWEQEBAQAAAAAAAAAAAAAAAAAAERT/2gAIAQMBAT8B'
      '1K//xAAWEQEBAQAAAAAAAAAAAAAAAAAAERT/2gAIAQIBAT8ByI//xAAUEAEAAAAAAAAAAAAAAAAAAAAg/9oACAEBAAY/Al//xAAWEAEBAQAAAAAAAAAAAAAAAAAAESD/2gAIAQEAAT8h'
      'wFV//9oADAMBAAIAAwAAABDEP//EABYRAQEBAAAAAAAAAAAAAAAAAAARcf/aAAgBAwEBPxDSn//EABcRAQADAAAAAAAAAAAAAAAAAAARUXH/2gAIAQIBAT8QyhT/xAAWEAEBAQAAAAAA'
      'AAAAAAAAAAAAESD/2gAIAQEAAT8Qx9Kf/9k=',
  'baseline JPEG': '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcgLikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//2wBDAQ4ODhMREyYVFSZP'
      'NS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0//wAARCAAUAAwDASIAAhEBAxEB/8QAFgABAQEAAAAAAAAAAAAAAAAAAAQG/8QAFxABAQEB'
      'AAAAAAAAAAAAAAAAABMBEv/EABUBAQEAAAAAAAAAAAAAAAAAAAYE/8QAGREAAgMBAAAAAAAAAAAAAAAAAAESFWFR/9oADAMBAAIRAxEAPwDNVKoqlV1RgntNJetOtA3iuA+TP//Z',
  'GIF': 'R0lGODlhDAAUAPQAAP8AAPIADeQAG9cAKMkANrwAQ64AUaEAXpQAa4YAeXkAhmsAlF4AoVEArkMAvDYAySgA1xsA5A0A8gAA/wAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
      'AAAAACH5BAAAAAAALAAAAAAMABQAAAVWICCOpBicaHoKbOuyQyzPMWHfuF3sfL8bwKAQeCgaj0WEcslUJp7Q6FNBrVqpi6x2m2V4v2BvY0wujx3otBr9aLvfbYh8TpdH7vj8XcLv+/kT'
      'gYKDgSEAOw==',
};

void main() {
  group('a picture that arrived cut off', () {
    final files = {
      for (final MapEntry(:key, :value) in _whole.entries) key: base64Decode(value),
      'PNG': img.encodePng(img.Image(width: 30, height: 40)),
    };
    for (final MapEntry(key: name, value: file) in files.entries) {
      test(name, () {
        expect(cutOff(file), isFalse);
        expect(cutOff(Uint8List.sublistView(file, 0, file.length ~/ 2)), isTrue);
        expect(cutOff(Uint8List.sublistView(file, 0, file.length - 4)), isTrue, reason: 'only its end is missing');
      });
    }

    test('a JPEG with a preview inside: the end of the preview is not the end of the picture', () {
      final jpg = files['baseline JPEG']!;
      final preview = [0xff, 0xe1, (jpg.length + 2) >> 8, (jpg.length + 2) & 0xff, ...jpg];
      final file = Uint8List.fromList([...jpg.take(2), ...preview, ...jpg.skip(2)]);
      expect(cutOff(file), isFalse);
      expect(cutOff(Uint8List.sublistView(file, 0, file.length - 20)), isTrue);
    });

    test('bytes after the end are fine, and so is what is no picture known here', () {
      expect(cutOff(Uint8List.fromList([...files['baseline JPEG']!, 1, 2, 3])), isFalse);
      expect(cutOff(Uint8List.fromList([...files['PNG']!, 1, 2, 3])), isFalse);
      expect(cutOff(Uint8List.fromList([...files['GIF']!, 0, 0])), isFalse);
      expect(cutOff(Uint8List(0)), isFalse);
      expect(cutOff(utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>')), isFalse);
    });
  });

  group('a picture\'s size from the start of its file', () {
    for (final MapEntry(key: name, value: b64) in _starts.entries) {
      test(name, () => expect(imageSize(base64Decode(b64)), (width: 37, height: 91)));
    }

    test('PNG, GIF, BMP and baseline JPEG, cut before the picture itself', () {
      final i = img.Image(width: 300, height: 70);
      for (final (file, start) in [(img.encodePng(i), 24), (img.encodeGif(i), 10), (img.encodeBmp(i), 26), (img.encodeJpg(i), 200)]) {
        expect(imageSize(Uint8List.sublistView(file, 0, start)), (width: 300, height: 70));
      }
    });

    test('a JPEG that starts with a long note: null until the start reaches past it', () {
      final jpg = img.encodeJpg(img.Image(width: 300, height: 70));
      final note = [0xff, 0xe1, 0x40, 0x00, ...List.filled(0x4000 - 2, 0xc0)];
      final file = Uint8List.fromList([...jpg.take(2), ...note, ...jpg.skip(2)]);
      expect(imageSize(Uint8List.sublistView(file, 0, 0x3000)), isNull);
      expect(imageSize(Uint8List.sublistView(file, 0, 0x4200)), (width: 300, height: 70));
    });

    test('anything else, or too little of it, has none', () {
      expect(imageSize(Uint8List(0)), isNull);
      expect(imageSize(utf8.encode('<!DOCTYPE html><title>Just a moment…</title>')), isNull);
      expect(imageSize(base64Decode(_starts['lossy WebP']!).sublist(0, 20)), isNull);
      expect(imageSize(Uint8List.fromList([0xff, 0xd8, 0xff])), isNull);
    });
  });

  group('how wide a chapter\'s pages are', () {
    PageSize s(int w, int h) => (width: w, height: h);
    test('a strip\'s pieces, some of them wider than tall', () {
      expect(pageWidth([s(900, 715), s(900, 16000), s(900, 1763)]), 900);
      expect(pageWidth([s(760, 165), s(760, 1500), s(760, 1000)]), 760);
      expect(pageWidth([s(1400, 511)]), 1400, reason: 'too wide for two pages');
    });
    test('two pages side by side among single ones, or alone', () {
      expect(pageWidth([s(1114, 1600), s(2228, 1600), s(1114, 1600)]), 1114);
      expect(pageWidth([s(3240, 2302), s(3240, 2302)]), 1620);
    });
    test('one page of another size doesn\'t count', () => expect(pageWidth([s(716, 1065), s(1672, 2400), s(1672, 2400)]), 1672));
    test('square pages, and none', () {
      expect(pageWidth([s(1280, 1280)]), 1280);
      expect(pageWidth([]), 0);
    });
  });

  group('sample pages', () {
    final asked = <(int, int)>[];
    PageCheck check(Map<int, Object?> pages) {
      asked.clear();
      return PageCheck(3, (i, attempt) async {
        asked.add((i, attempt));
        final p = pages[i];
        if (p is Exception) throw p;
        return p as PageSize?;
      });
    }

    const page = (width: 900, height: 1300), spread = (width: 1800, height: 1300);
    test('one upright page is enough; a wide one asks for another', () async {
      expect(await check({0: page}).first(), (px: 900, broken: false, slow: false));
      expect(asked, [(0, 0)]);
      expect((await check({0: spread, 1: page}).first()).px, 900);
      expect(asked, [(0, 0), (1, 0)]);
    });

    test('all asks only for the rest, once, however many ask', () async {
      final c = check({0: page, 1: (width: 1600, height: 2300), 2: (width: 1600, height: 2300)});
      final got = await Future.wait([c.first(), c.all(), c.all()]);
      expect([for (final p in got) p.px], [900, 1600, 1600]);
      expect(asked, [(0, 0), (1, 0), (2, 0)]);
    });

    test('a page that fails gives way to the next, on another server; none loading is broken', () async {
      final gone = NetException('gone', 404);
      expect(await check({0: gone, 1: page}).first(), (px: 900, broken: false, slow: false));
      expect(asked, [(0, 0), (1, 1)]);
      expect(await check({0: gone, 1: gone, 2: gone}).first(), (px: 0, broken: true, slow: false));
    });

    test('a site that says it is asked too often isn\'t asked on, nor called broken', () async {
      expect(await check({0: NetException('slow down', 429), 1: page}).first(), (px: 0, broken: false, slow: false));
      expect(asked, [(0, 0)]);
      expect(await check({0: SourceException('slow down', code: 'limit'), 1: page}).first(), (px: 0, broken: false, slow: false));
      expect(asked, [(0, 0)]);
    });

    test('a page whose start doesn\'t say its size isn\'t broken', () async {
      expect(await check({0: null, 1: null, 2: null}).first(), (px: 0, broken: false, slow: false));
    });
  });

  test('only the start of a file is read, also from a site that sends all of it', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    var sent = 0;
    String? range;
    final hungUp = expectLater(() async {
      final r = await server.first;
      range = r.headers.value('range');
      final socket = await r.response.detachSocket(writeHeaders: false);
      socket.write('HTTP/1.1 200 OK\r\ncontent-length: 50000000\r\n\r\n');
      try {
        while (sent < 50000000) {
          socket.add(Uint8List(100000));
          await socket.flush();
          sent += 100000;
        }
      } on SocketException {
        return true;
      } finally {
        socket.destroy();
      }
      return false;
    }(), completion(isTrue), reason: 'the rest is let go of');
    final r = await Net().getStart(Uri.parse('http://127.0.0.1:${server.port}/page'), 32768);
    expect(r.bytes, hasLength(32768));
    expect(range, 'bytes=0-32767');
    await hungUp;
  });
}
