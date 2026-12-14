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
    final rootPath = Directory.fromUri(root).absolute.path;
    final lexbor = [
      for (final m in [..._modules.map((m) => 'lexbor/$m'), 'lexbor/ports/$port'])
        for (final f in Directory.fromUri(root.resolve(m)).listSync(recursive: true))
          if (f is File && f.path.endsWith('.c')) f.absolute.path.substring(rootPath.length).replaceAll(r'\\', '/'),
    ]..sort();
    // MSVC writes one object per file name, and several lexbor files share one (state.c,
    // parser.c…): those are built through src/renamed/, named after their path.
    final renamed = Directory.fromUri(input.packageRoot.resolve('src/renamed/'));
    final wrapped = {for (final f in renamed.listSync()) f.uri.pathSegments.last};
    final names = <String, int>{};
    for (final f in lexbor) {
      names.update(f.split('/').last, (n) => n + 1, ifAbsent: () => 1);
    }
    final sources = ['src/hon_html.c'];
    for (final f in lexbor) {
      if (names[f.split('/').last]! == 1) {
        sources.add('third_party/lexbor/source/$f');
      } else if (wrapped.contains(f.replaceAll('/', '_'))) {
        sources.add('src/renamed/${f.replaceAll('/', '_')}');
      } else {
        throw StateError('$f shares its name with another lexbor file: add src/renamed/${f.replaceAll('/', '_')}');
      }
    }
    final log = <String>[];
    try {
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
        ..level = Level.ALL
        ..onRecord.listen((r) => log.add(r.message)),
    );
    } catch (_) {
      // The compiler's own messages, which MSVC prints as plain output.
      stderr.writeln(log.join('\n'));
      rethrow;
    }
  });
}
