import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

const _modules = ['core', 'dom', 'html', 'tag', 'ns', 'css', 'selectors'];

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final win = input.config.code.targetOS == OS.windows;
    final root = input.packageRoot.resolve('third_party/lexbor/source/');
    final port = win ? 'windows_nt' : 'posix';
    String rel(FileSystemEntity f) => f.uri.toFilePath().substring(input.packageRoot.toFilePath().length);
    final sources = [
      'src/hon_html.c',
      for (final m in [..._modules.map((m) => 'lexbor/$m'), 'lexbor/ports/$port'])
        for (final f in Directory.fromUri(root.resolve(m)).listSync(recursive: true))
          if (f is File && f.path.endsWith('.c')) rel(f),
    ]..sort();
    await CBuilder.library(
      name: 'hon_html',
      assetName: 'src/bindings.dart',
      sources: sources,
      includes: ['third_party/lexbor/source', 'third_party/lexbor/source/lexbor/ports/$port'],
      std: win ? null : 'c11',
      defines: {'LEXBOR_STATIC': null, if (win) '_CRT_SECURE_NO_WARNINGS': null},
      flags: [if (win) ...['/O2', '/w'] else ...['-w', '-O2', '-fvisibility=hidden']],
      libraries: [if (input.config.code.targetOS == OS.linux || input.config.code.targetOS == OS.android) 'm'],
    ).run(
      input: input,
      output: output,
      logger: Logger('')
        ..level = Level.WARNING
        ..onRecord.listen((r) => stderr.writeln(r.message)),
    );
  });
}
