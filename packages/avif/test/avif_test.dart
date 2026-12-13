import 'dart:io';
import 'dart:typed_data';

import 'package:avif/avif.dart';
import 'package:test/test.dart';

Uint8List image(String name) => File('test/images/$name').readAsBytesSync();

// Only ours: other test files run in this process at the same time and open their own. Windows
// has no fd list, but its files are deleted on close.
int openFiles([String? dir]) => Platform.isWindows
    ? Directory(dir ?? Directory.systemTemp.path).listSync().where((f) => f.path.contains('hon_avif')).length
    : Directory('/proc/self/fd').listSync().where((f) {
        try {
          return Link(f.path).targetSync().contains('hon_avif');
        } on FileSystemException {
          return false; // closed while listed
        }
      }).length;

void main() {
  test('recognises AVIF by its brands', () {
    expect(isAvif(image('red_lossless.avif')), isTrue);
    expect(isAvif(Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])), isFalse);
    expect(isAvif(Uint8List(3)), isFalse);
    // Some files lead with mif1 and list avif among the compatible brands.
    final mif1 = Uint8List.fromList([0, 0, 0, 24, ...'ftypmif1'.codeUnits, 0, 0, 0, 0, ...'mif1avif'.codeUnits]);
    expect(isAvif(mif1), isTrue);
    final heic = Uint8List.fromList([0, 0, 0, 24, ...'ftypheic'.codeUnits, 0, 0, 0, 0, ...'mif1heic'.codeUnits]);
    expect(isAvif(heic), isFalse);
  });

  test('decodes lossless 8-bit to exact RGBA', () {
    final i = decodeAvif(image('red_lossless.avif'));
    expect((i.width, i.height), (37, 23));
    expect(i.pixels.length, 37 * 23 * 4);
    expect(i.pixels.sublist(0, 4), [0xe0, 0x30, 0x10, 0xff]);
    expect(i.pixels.sublist(i.pixels.length - 4), [0xe0, 0x30, 0x10, 0xff]);
  });

  test('alpha comes premultiplied', () {
    final i = decodeAvif(image('alpha_lossless.avif'));
    final a = i.pixels[3];
    expect(a, closeTo(128, 1));
    expect(i.pixels[2], closeTo(a, 1)); // blue 255 × alpha
    expect(i.pixels[0], 0);
  });

  test('decodes 10-bit lossy down to 8 bits', () {
    final i = decodeAvif(image('grad_10bit.avif'));
    expect((i.width, i.height), (120, 80));
    int grey(int y) => i.pixels[(y * 120 + 60) * 4];
    expect(grey(0), greaterThan(230));
    expect(grey(79), lessThan(25));
  });

  test('decodes a webtoon page taller than any video decoder takes', () {
    final i = decodeAvif(image('tall_page.avif'));
    expect((i.width, i.height), (800, 15000));
    int grey(int y) => i.pixels[(y * 800 + 400) * 4];
    expect(grey(0), greaterThan(230));
    expect(grey(14999), lessThan(25));
  });

  test('refuses images over the pixel limit and broken files', () {
    expect(() => decodeAvif(image('grad_10bit.avif'), maxPixels: 100), throwsA(isA<AvifException>()));
    final cut = image('grad_10bit.avif');
    expect(() => decodeAvif(Uint8List.sublistView(cut, 0, cut.length ~/ 2)), throwsA(isA<AvifException>()));
    expect(() => decodeAvif(Uint8List(0)), throwsA(isA<AvifException>()));
  });

  test('decodes into an in-memory file that holds the same pixels', () {
    final before = openFiles();
    final file = decodeAvifToFile(image('tall_page.avif'))!;
    expect((file.width, file.height), (800, 15000));
    expect(File(file.path).readAsBytesSync(), decodeAvif(image('tall_page.avif')).pixels);
    file.close();
    expect(openFiles(), before);
  });

  test('on Windows, the file can be made in a folder whose name is not ASCII, and is gone after closing', () {
    if (!Platform.isWindows) return;
    final dir = Directory.systemTemp.createTempSync('hon ñ José ');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = decodeAvifToFile(image('red_lossless.avif'), dir: dir.path)!;
    expect(file.path, startsWith(dir.path));
    expect(File(file.path).readAsBytesSync(), decodeAvif(image('red_lossless.avif')).pixels);
    expect(openFiles(dir.path), 1);
    file.close();
    expect(openFiles(dir.path), 0);
  });

  test('an in-memory decode that fails leaves no file open', () {
    final before = openFiles();
    final cut = image('grad_10bit.avif');
    expect(() => decodeAvifToFile(Uint8List.sublistView(cut, 0, cut.length ~/ 2)), throwsA(isA<AvifException>()));
    expect(() => decodeAvifToFile(image('grad_10bit.avif'), maxPixels: 100), throwsA(isA<AvifException>()));
    expect(openFiles(), before);
  });
}
