# Contributing to Hon

Bug reports, fixes, translations and ideas are welcome. Sites are not part of this repository:
they are extensions, in [hon-extensions](https://github.com/mtgims/hon-extensions) or your own
repo.

## What Hon stands for

- **The user decides.** Hon never hides, blurs or drops anything on its own. Only rules and
  filters the user wrote, imported or turned on may do that, and every filter, including a
  site's, stays visible, editable and possible to turn off.
- **Everything is customizable, and easily.** A new behavior that someone might reasonably want
  differently gets an option in `lib/core/settings.dart`; it then becomes searchable,
  resettable and exportable by itself. It goes under
  “More options” on its page unless most people would want it (`main: true`). One that asks for a
  number the app could choose well itself needs a stated reason.
- **Local first.** The library is plain folders and CBZ files. No telemetry, accounts or
  servers of our own, and no analytics or crash-reporting libraries. Each download is
  self-contained: its details go inside it, caches go in the cache folder, and nothing is
  written beside the user's files.
- **Credentials** live only in the system keyring (`Secrets`): never in settings, exports, logs
  or the repository, and they're sent only over HTTPS to their own site.

Changes that go against these aren't accepted.

## Setup

- Flutter 3.50.2. Import `package:material_ui/material_ui.dart`, not
  `package:flutter/material.dart`.
- Android builds need JDK 21.
- Run `git config core.hooksPath .githooks` once. The hooks stop commits that contain keys or
  passwords.

## Before a pull request

- CI (`.github/workflows/checks.yml`) runs the analyzer, the whole test suite, the end-to-end
  tests on Linux, the packages' tests and a credential scan on every pull request; all must
  pass before it is merged. `e2e-android.yml` runs the end-to-end tests on an Android emulator
  for every pull request too, and must pass as well.
- `flutter analyze` and `flutter test` pass, and `dart test` in each package under `packages/`
  you changed (plus `cargo test` in `packages/hon_html/native` for its Rust). A fix comes with
  a test that fails without it.
- Three layers of tests. Unit and widget tests (`test/`) for one piece at a time. Integration
  tests (`test/integration/`) run the app's parts together, with no screens: a real extension
  from a repo, QuickJS, HTTP, the disk and `hon.db`, against `test/support/fake_site.dart`, a
  made-up site on 127.0.0.1. End-to-end tests (`integration_test/`) build Hon and use it only
  through its screens against the same site: `tool/e2e.sh` on Linux, `tool/e2e.sh --android`
  on an emulator (it refuses a phone). A change to a user's path (installing, searching,
  reading, downloading, filters) keeps its end-to-end test passing, and a new path gets one.
  Tests make no live network calls, and a flaky test gets fixed at its cause, never by
  loosening a timing or threshold.
- A test's expected value comes from somewhere other than the code it tests (a literal, a
  worked example, a site's real answer), never recomputed the way the code does. A fake
  transport, source, clock or keyring answers only as the real one can: take its answers,
  errors and timing from a recording, the dependency's docs or the real code.
- Code in `lib/core`, `lib/extensions` and `lib/sources` never imports `lib/ui`,
  `lib/platform` (native code: web views, Cronet, URLSession, channels) or the global `app`,
  and the packages never import the app (they stay plain Dart, without Flutter).
  `test/architecture_test.dart` checks these. Screens don't do background work themselves:
  searches, series pages and the like live in `lib/core`, and limit, stop and share their work
  with `lib/core/work.dart` (`Pool`, `Stop`, `Shared`).
- Every wait on something outside Hon (a site, a web page, the platform) has a limit set when
  it starts: a page that stops answering, a body that only trickles in or a stuck extension
  call fails instead of holding up what waits on it. Only time a person spends on a check page
  is left out. Limits count time the app could run (`Awake`), not the wall clock, which runs on
  while the phone keeps the app frozen. Nothing that shows overall progress waits for the slowest
  source.
- Extensions' engines start only through `Extension`. On Android they run in a memory of their own
  (`ExtensionHome`, a second Flutter engine without a window), at a lower priority, so what they
  leave behind never stops the screen; elsewhere, and if that one is lost, beside the app. What
  goes to them is plain values, which any isolate can be sent.
- An isolate that uses timers and lives on calls `keepTimerWaiting()` once: without a timer
  waiting, it can make another isolate's fire late (dart-lang/sdk#65320).
- Everything written in the library's folder goes through `library.writes`
  (`lib/core/library_writes.dart`): `title` for one title, which stays hidden until it's
  finished and is dropped after a failure or a crash, and `whole` for a change of the folder
  itself. Never one inside the other. Look up what a write needs once it has its turn.
  A library folder that isn't there, or is empty although titles were known in it, is a drive
  taken out (`Library.away`): never take it for an emptied library.
- The library and reading history live in `hon.db`, written only through `Db`
  (`lib/core/db.dart`); settings, downloads and extensions through `JsonFile`
  (`lib/core/store.dart`). Both keep a failed write, retry it and show it in the app, so don't
  write those files any other way. A breaking change to one of these formats is listed in the
  CHANGELOG's header comment, and comes with a test that the old format still reads.
- A new dependency needs a reason and a licence compatible with GPL-3.0. When a `pubspec.lock` or
  `Cargo.lock` changes, `tool/check_packages.sh` (Linux) looks its packages up in the public list
  of known security holes; CI does too, and each week. One with a hole is updated or replaced.
- A line under `## [Unreleased]` in [`CHANGELOG.md`](CHANGELOG.md), written for the people who
  use the app: a short headline and a sentence, no technical words (the comment at the top of
  that file explains how, and the sections and versions).
- Every text the app shows goes through `tr()` or `plural()`, with its Spanish in
  [`lib/l10n/es.dart`](lib/l10n/es.dart); `test/l10n_test.dart` checks it. Translations
  should read like an app written in that language.
- Every feature is easy to find, and clear without explaining. It has one home, where someone
  who doesn't know it exists would look, named for what they want to do. A shortcut elsewhere
  is fine only where the user already has the thing in hand (a selection, a title's page), with
  the same name and result. Holding or right-clicking an item for that item's own actions is
  fine: people expect it. A whole feature, or anything nobody would look for on that item,
  needs a visible home. Never add a button, a menu or an extra tap to a common action only to
  make something else easier to find. Before adding an entry, look for the feature's existing ones, and move or merge them.
- No action by gesture alone: what's behind a hold or a swipe can also be reached by right-click,
  a key or a button, and has a name for screen readers (WCAG 2.2 AA).
- New screens are checked at 1400, 940 and 640 px wide, in the touch layout, on a tablet and
  with Settings › Appearance › Style set to iOS. `test/ui_audit_test.dart` tours every screen
  for overflow, cut-off labels, touch targets and contrast; a new screen gets a step there.
  `tool/ui_check.sh 'First start'` audits only the pages so named, in four layouts, while you work.
- Corners, motion, text sizes and status colours come from `lib/ui/tokens.dart`, never raw
  numbers. Dialog buttons name their action (“Delete”, not “OK”). Rows are a title and a
  control: help text only for live state, a field's format or a real consequence, not to
  explain.
- No comment that excuses a shortcut ("for now", "for simplicity", TODO, FIXME, hack): make the real fix, or say in the pull request what's left. `test/comments_test.dart` checks it.
- The logo and icons are generated from one drawing in `tool/icons.py`: run
  `python3 tool/icons.py` after changing it.
- Please don't run `dart format` over the project; keep the style of the code around you.

## Extensions

The protocol is in [`docs/EXTENSIONS.md`](docs/EXTENSIONS.md), and
[`extension-template/`](extension-template/) is a starting point. Changes to the protocol
follow Semantic Versioning and update `docs/EXTENSIONS.md` and the types in `types/` and
`packages/extension_engine/types/` together. Problems with a site go to
the repo its extension came from.

## Conduct

Everyone taking part follows the [code of conduct](CODE_OF_CONDUCT.md). Security problems are
reported privately: see [SECURITY.md](SECURITY.md).
