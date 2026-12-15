# hon_html

HTML pages for extensions' `host.select`, parsed and selected from in Rust: html5ever and Servo's
selectors, through scraper. A page is parsed when first selected from (`HtmlDoc`), selectors are
compiled once per worker and kept (`HtmlSelectors`, up to 256), and each answer is JSON written
in Rust (`HtmlJson`) that the script engine reads where it is: the page, its tree and the answer
never become Dart objects.

Parsing follows the HTML standard, as a browser running scripts (`<noscript>` holds text), with
one change for selecting: a `<template>`'s contents are its children, so selectors reach them.
Selectors are CSS Selectors Level 4 as Servo has them: `:has()`, `:is()`, `:where()`, `:not()`
with lists and `:nth-child(… of S)` included; state pseudo-classes such as `:checked` are not
(`[selected]`, `[checked]` and `[disabled]` say the same of a fetched page). Text is trimmed as
Dart's `String.trim` does.

Pages are untrusted. The only unsafe code is the C API in `native/src/lib.rs`; every call into it
catches panics. Some markup costs quadratic time or memory by the standard's own rules (deep
nesting, formatting elements reopened over and over), so a parse has budgets: at most a quarter
node per byte plus 65,536, and 1,048,576 in all; 1 s plus 1 µs per byte. A page over either fails
with `PageTooComplex`; real pages stay far below (at most 0.06 nodes per byte). A select stops
after 2 s with `SelectTooSlow`.

Built from `native/` by `hook/build.dart` with native_toolchain_rust, with the Rust version and
targets pinned in `native/rust-toolchain.toml` (rustup installs them on first build).

## Updating

Bump the crates in `native/Cargo.toml` and `cargo update` in `native/`, run the tests
(`cargo test --release` in `native/`, `dart test` here), then `tool/compare.dart` over saved pages
to see what changed against the Dart html package Hon used before.
