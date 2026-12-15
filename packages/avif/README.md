# avif

AVIF decoding for Hon on every platform it runs on. Flutter on Linux and Windows has no AVIF
decoder; Android's hands AVIF to the phone's AV1 video decoders, which refuse anything bigger
than a video frame (tall webtoon pages), and Android before 12 has none; Apple's ImageIO got some
sites' pages wrong. `decodeAvif` gives the first frame as premultiplied RGBA; Hon's `HonBinding`
(`lib/core/images.dart`) uses it for every image. `decodeAvifToFile` puts the same pixels in a
file Flutter's `ImmutableBuffer.fromFilePath` copies on a worker thread instead of the UI thread:
a memfd on Android and Linux, a file deleted on close on Windows, and on Apple platforms one
unlinked as it's made and read through `/dev/fd`.

Built from source by `hook/build.dart`, C only (no assembly), 8- and 10/12-bit.

## Sources

- `third_party/dav1d`: dav1d 1.5.5, `dav1d-1.5.5.tar.xz` from downloads.videolan.org,
  sha256 `ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e` (matches the
  published `.sha256`). Kept: `COPYING`, `include/`, `src/*.c`, `src/*.h`, `src/win32/`.
  Added: `config.h` (in place of meson's), `include/vcs_version.h`, and `bitdepth/*_8.c` /
  `*_16.c`, which compile each `*_tmpl.c` once per bit depth as meson does.
- `third_party/libavif`: libavif 1.4.2, tag `v1.4.2` from github.com/AOMediaCodec/libavif,
  tarball sha256 `2b645287340ba5a631d268b551dc2d72bd73ac33335962dd36dcdb6d8366921d`. Kept:
  `LICENSE`, `include/`, `src/*.c` except the other codecs (`codec_aom/avm/libgav1/rav1e/svt.c`),
  and its trimmed copy of libyuv (`third_party/libyuv`).

Both are BSD-2-Clause (libyuv: BSD-3-Clause, in libavif's `LICENSE`).

## Updating

Replace the kept files from the new release, check `src/meson.build` (dav1d) and
`CMakeLists.txt` (libavif) for added or removed sources and mirror them in `hook/build.dart`,
check meson.build's `cdata` for new config values, then `dart test` here and
`flutter test test/avif_images_test.dart` in Hon.

`test/images/` were made with `avifenc` from flat colours and a gradient.
