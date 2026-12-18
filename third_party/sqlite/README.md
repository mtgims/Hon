# SQLite amalgamation

SQLite 3.55.0, public domain (https://sqlite.org/copyright.html), compiled by `package:sqlite3`'s
build hook (`hooks: user_defines: sqlite3: source: source` in the root pubspec), so builds don't
download a prebuilt library.

From https://sqlite.org/2026/sqlite-amalgamation-3550000.zip,
SHA3-256 d1ae05ff834bde94ce8d795034d3727ea12fae09711b96703539ba580b824214 (the zip, as listed on
https://sqlite.org/download.html). Files kept: sqlite3.c, sqlite3.h, sqlite3ext.h.
