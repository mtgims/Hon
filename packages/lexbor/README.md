# lexbor (Rust trial)

Trial on the test-builds branch only: the hon_html API of packages/lexbor on main, built from
Rust (html5ever and Servo's selectors, through scraper) instead of lexbor's C. `native/` is the
crate; `hook/build.dart` runs cargo for the target platform (stable toolchain, the targets added
with rustup). Two tests are skipped for known gaps: nesting depth is quadratic, and `:checked`
is not parsed.
