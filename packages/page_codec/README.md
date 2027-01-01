# page_codec

Pages as some sites hide them, made whole for Hon: files encrypted with RFC 8188's `aes128gcm`
opened (`unseal`), and WebP pictures whose pieces were shuffled decoded with each piece in its place.

A shuffled WebP is kept as it came, with where its pieces go in a `HONP` chunk at the end of the
file (`arranged`): still a WebP, and nothing is decoded or saved again to read it. Hon's
`decodeImageBuffer` finds the chunk (`arrangementOf`) and decodes with `decodeArranged`, into a file
in memory made by the avif package. A page that leaves Hon, such as a download, is saved whole with
`saveArranged`.

Tiles of one size that only trade places are moved with room for a single tile; any other
arrangement needs a second picture's worth of memory while it's put together.

A page too tall for a graphics chip is decoded by `splitPage` into several open files, each with a
part of its rows: JPEG and PNG a few rows at a time, WebP whole first. One with a color profile other
than sRGB, a turn in its Exif, or frames is refused, for the system's decoder to read.
A PNG far larger than it's drawn is averaged down by `shrinkPng` as its rows are read, for Flutter
unpacks one whole first. It refuses the same files.
`pictureSize` reads a file's size from its first bytes.

Files and arrangements are untrusted: every piece is checked against the picture and the page, a
page has at most 2^27 pixels, and every call from Dart catches panics.

Built from `native/` by `hook/build.dart` with native_toolchain_rust, with the Rust version and
targets pinned in `native/rust-toolchain.toml`. libwebp (BSD-3-Clause) comes with the `libwebp-sys`
crate (MIT); `zune-jpeg` (MIT, Apache-2.0 or Zlib) and `png` (MIT or Apache-2.0) are Rust's own;
`aes-gcm`, `hkdf` and `sha2` are RustCrypto's (MIT or Apache-2.0) and use the
processor's AES where it has it.

`test/images/` were made with ImageMagick from flat colours.
