import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

const _dav1d = [
  'cdf', 'cpu', 'ctx', 'data', 'decode', 'dequant_tables', 'getbits', 'intra_edge', 'itx_1d', //
  'lf_mask', 'lib', 'log', 'mem', 'msac', 'obu', 'pal', 'picture', 'qm', 'ref', 'refmvs', 'scan',
  'tables', 'thread_task', 'warpmv', 'wedge',
];
// Compiled once per bit depth (bitdepth/<name>_8.c and _16.c include the template).
const _dav1dPerDepth = [
  'cdef_apply', 'cdef', 'fg_apply', 'filmgrain', 'ipred_prepare', 'ipred', 'itx', 'lf_apply', //
  'loopfilter', 'looprestoration', 'lr_apply', 'mc', 'recon',
];
const _avif = [
  'alpha', 'avif', 'codec_dav1d', 'colr', 'colrconvert', 'diag', 'exif', 'gainmap', 'io', //
  'properties', 'rawdata', 'read', 'reformat', 'reformat_libsharpyuv', 'reformat_libyuv',
  'sampletransform', 'stream', 'utils', 'write',
];
// Same basename as a dav1d or libyuv file, so built through src/libavif_<name>.c.
const _avifRenamed = ['mem', 'obu', 'scale'];
const _yuv = ['scale', 'scale_common', 'scale_any', 'row_common', 'planar_functions'];

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final os = input.config.code.targetOS;
    // Every platform, so pages decode the same everywhere: Android's decoder stops at a video
    // frame's size (before 12 there's none), and Apple's ImageIO gets some sites' pages wrong.
    if (os != OS.linux && os != OS.windows && os != OS.android && os != OS.iOS && os != OS.macOS) return;
    final win = os == OS.windows;
    const d = 'third_party/dav1d', a = 'third_party/libavif';
    await CBuilder.library(
      name: 'hon_avif',
      assetName: 'src/bindings.dart',
      sources: [
        'src/hon_avif.c',
        for (final f in _dav1d) '$d/src/$f.c',
        for (final f in _dav1dPerDepth) ...['$d/bitdepth/${f}_8.c', '$d/bitdepth/${f}_16.c'],
        if (win) '$d/src/win32/thread.c',
        for (final f in _avif) '$a/src/$f.c',
        for (final f in _avifRenamed) 'src/libavif_$f.c',
        for (final f in _yuv) '$a/third_party/libyuv/source/$f.c',
      ],
      includes: [
        d, '$d/include',
        if (win) '$d/include/compat/msvc',
        '$a/include', '$a/third_party/libyuv/include',
      ],
      std: win ? null : 'c11',
      defines: {
        'AVIF_CODEC_DAV1D': '1',
        'DAV1D_BUILDING_DLL': null,
        if (!win) '_GNU_SOURCE': null,
        if (win) ...{'_CRT_SECURE_NO_WARNINGS': null, '_CRT_NONSTDC_NO_WARNINGS': null},
      },
      flags: [
        if (win) ...['/std:c11', '/O2'] else ...['-w', '-O2', '-fvisibility=hidden'],
        if (win) '/w',
      ],
      libraries: [if (os == OS.linux) ...['m', 'pthread'] else if (os == OS.android) 'm'],
    ).run(
      input: input,
      output: output,
      logger: Logger('')
        ..level = Level.WARNING
        ..onRecord.listen((r) => stderr.writeln(r.message)),
    );
  });
}
