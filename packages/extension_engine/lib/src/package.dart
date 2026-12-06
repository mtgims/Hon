import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'extension.dart';
import 'zip.dart';

/// What an extension file holds: a plain `.js`, or a package (`.honx`, a zip) with
/// `extension.js`, an optional `icon.png` (or `.jpg`, `.webp`) and data files under `files/`
/// that the script reads with `host.files`.
class ExtensionPackage {
  final String code;

  /// Data files by their path under `files/`.
  final Map<String, Uint8List> files;
  final Uint8List? icon;
  final String? iconType;

  ExtensionPackage(this.code, {this.files = const {}, this.icon, this.iconType});

  static const script = 'extension.js', fileDir = 'files/';
  static const maxFiles = 2000, maxSize = 32 << 20;
  static const _icons = {'icon.png': 'png', 'icon.jpg': 'jpeg', 'icon.jpeg': 'jpeg', 'icon.webp': 'webp'};

  bool get packed => files.isNotEmpty || icon != null;

  static bool isZip(List<int> bytes) => bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4b && bytes[2] == 3 && bytes[3] == 4;

  /// Reads a `.js` or `.honx` file. Throws an [ExtensionException] (`load`) when it is neither.
  static ExtensionPackage fromBytes(Uint8List bytes) {
    if (!isZip(bytes)) {
      try {
        return ExtensionPackage(utf8.decode(bytes));
      } on FormatException {
        throw _bad('it is neither a .js file nor a package');
      }
    }
    final Map<String, Uint8List> entries;
    try {
      entries = readZip(bytes, maxEntries: maxFiles, maxTotal: maxSize);
    } on FormatException catch (e) {
      throw _bad('the package can\'t be read: ${e.message}');
    }
    return fromEntries(entries);
  }

  /// A package from its unpacked files, by path: how authors keep one while working on it.
  static ExtensionPackage fromDirectory(Directory dir) {
    final root = dir.absolute.path;
    final entries = <String, Uint8List>{};
    var total = 0;
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      final name = f.absolute.path.substring(root.length + 1).replaceAll(r'\', '/');
      entries[name] = f.readAsBytesSync();
      total += entries[name]!.length;
      if (entries.length > maxFiles || total > maxSize) throw _bad('${dir.path} holds more than a package may');
    }
    return fromEntries(entries);
  }

  static ExtensionPackage fromEntries(Map<String, Uint8List> entries) {
    String? code;
    Uint8List? icon;
    String? iconType;
    final files = <String, Uint8List>{};
    for (final MapEntry(key: raw, value: data) in entries.entries) {
      // tar (Windows' own included) writes "./extension.js".
      var name = raw;
      while (name.startsWith('./')) {
        name = name.substring(2);
      }
      if (name.isEmpty) continue;
      final parts = name.split('/');
      // What zipping on a Mac or browsing in Finder leaves behind.
      if (parts.first == '__MACOSX' || parts.last == '.DS_Store') continue;
      if (name.startsWith('/') || name.contains(r'\') || parts.any((p) => p.isEmpty || p == '.' || p == '..')) {
        throw _bad('the package has a file named "$name"');
      }
      if (name == script) {
        try {
          code = utf8.decode(data);
        } on FormatException {
          throw _bad('$script is not UTF-8 text');
        }
      } else if (_icons[name.toLowerCase()] case final type?) {
        if (icon != null) throw _bad('the package has more than one icon');
        icon = data;
        iconType = type;
      } else if (name.startsWith(fileDir)) {
        files[name.substring(fileDir.length)] = data;
      } else {
        throw _bad('a package holds $script, an icon and files/, not "$name"');
      }
    }
    if (code == null) throw _bad('the package has no $script');
    return ExtensionPackage(code, files: files, icon: icon, iconType: iconType);
  }

  /// The checked manifest, with `icon` set from the package's icon when the script sets none.
  Future<Map<String, Object?>> readManifest() async {
    final m = await Extension.readManifest(code);
    if (icon == null || m['icon'] != null) return m;
    return {...m, 'icon': 'data:image/$iconType;base64,${base64.encode(icon!)}'};
  }

  /// The package as a `.honx` file. The same files always give the same bytes.
  Uint8List encode() => writeZip({
        script: utf8.encode(code),
        'icon.${iconType == 'jpeg' ? 'jpg' : iconType}': ?icon,
        for (final name in files.keys.toList()..sort()) '$fileDir$name': files[name]!,
      });

  static ExtensionException _bad(String why) => ExtensionException(ExtensionException.load, 'Not a valid extension: $why');
}
