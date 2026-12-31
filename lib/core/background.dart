import 'package:flutter/foundation.dart';

import 'dart:async';

import 'downloads.dart';
import 'l10n.dart';
import 'settings.dart';
import 'shelf.dart';

/// What else should go on with the screen off, as its notice says it: a checkup of extensions.
final otherWork = ValueNotifier<String?>(null);

/// Asks the system to keep Hon running while downloads are left or [otherWork] runs: [show] gets
/// the text for its notice, or null once nothing is left (paused, done, or `dl.background` off).
/// On Android this is a job or a foreground service, without which Android stops Hon soon after the
/// screen goes off.
class KeepRunning {
  final Downloads downloads;
  final Settings settings;
  final void Function(String? text) show;
  String? _shown;
  final DateTime Function() clock;
  late DateTime _at;

  /// How long the system may hold on for without hearing that downloads move on.
  static const _every = Duration(minutes: 10);

  KeepRunning(this.downloads, this.settings, this.show, {this.clock = DateTime.now}) {
    downloads.addListener(_update);
    downloads.progressPart.addListener(_moved);
    settings.addListener(_update);
    otherWork.addListener(_update);
    _update();
  }

  void _update() {
    final left = !settings.b('dl.background') || downloads.held
        ? 0
        : downloads.tasks.where((t) => downloads.ready(t) || t.status == DlStatus.running).length;
    final text = [if (left > 0) plural(left, '{n} download left', '{n} downloads left'), ?otherWork.value].join(' · ');
    final shown = text.isEmpty ? null : text;
    if (shown == _shown) return;
    _shown = shown;
    _show();
  }

  void _show() {
    _at = clock();
    show(_shown);
  }

  void _moved() {
    if (_shown != null && clock().difference(_at) >= _every) _show();
  }

  /// The system ended what kept Hon running. In front Hon goes on without it, after a while: the
  /// network may be what's gone.
  void ended({required bool inFront}) {
    _goOn?.cancel();
    downloads.stopped = true;
    if (inFront) _goOn = Timer(const Duration(seconds: 30), started);
  }

  Timer? _goOn;

  /// The system lets Hon run again.
  void started() {
    _goOn?.cancel();
    downloads.stopped = false;
  }

  /// Once Hon is in front: Android refuses it in the background, and may have ended it there.
  void again() {
    started();
    if (_shown != null) _show();
  }

  void dispose() {
    _goOn?.cancel();
    downloads.removeListener(_update);
    downloads.progressPart.removeListener(_moved);
    settings.removeListener(_update);
    otherWork.removeListener(_update);
  }
}

/// What a notice about new chapters says.
typedef ChapterNotice = ({String title, List<String> lines});

/// Checks for new chapters when Android's job scheduler asks (ChapterCheck.kt), while Hon may not
/// be on screen. Scheduled only with notices on and a check every few hours: [schedule] gets the
/// hours, 0 for none. Turning notices on asks [allow] for the system's permission, and a refusal
/// turns them off again.
class ScheduledChecks {
  final Shelf shelf;
  final Settings settings;
  final Future<int?> Function() check;
  final Future<void> Function() flush;
  final void Function(int hours) schedule;
  final Future<bool> Function() allow;
  int? _hours;
  bool? _on;

  /// Most series a notice names.
  static const shown = 5;

  ScheduledChecks(this.shelf, this.settings, {required this.check, required this.flush, required this.schedule, required this.allow}) {
    settings.addListener(_update);
    _update();
  }

  void _update() {
    final on = settings.b('upd.notify');
    if (_on == false && on) {
      unawaited(allow().then((ok) {
        if (!ok) settings.set('upd.notify', false);
      }, onError: (Object _) => settings.set('upd.notify', false)));
    }
    _on = on;
    final hours = on ? int.tryParse(settings.s('upd.every')) ?? 0 : 0;
    if (hours == _hours) return;
    _hours = hours;
    schedule(hours);
  }

  /// Checks, or waits for the check already running, and says what it found that Updates hasn't
  /// shown yet; null for nothing. Saved before it returns: Android may stop Hon right after.
  Future<ChapterNotice?> run() async {
    if (shelf.checking != null) {
      final done = Completer<void>();
      void ended() {
        if (shelf.checking == null && !done.isCompleted) done.complete();
      }
      shelf.checkProgress.addListener(ended);
      await done.future;
      shelf.checkProgress.removeListener(ended);
    } else if (shelf.lastCheck case final at? when DateTime.now().difference(at) < const Duration(hours: 1)) {
      return null;
    } else {
      await check();
    }
    await flush();
    return notice();
  }

  ChapterNotice? notice() {
    final started = shelf.checkStarted, seen = shelf.lastSeen;
    if (started == null) return null;
    final found = shelf.shownUpdates.takeWhile((u) => !u.at.isBefore(started) && (seen == null || u.at.isAfter(seen))).toList();
    if (found.isEmpty) return null;
    final titles = <String>{for (final u in found) ?shelf.entries[u.key]?.gallery.title};
    return (
      title: plural(found.length, '{n} new chapter', '{n} new chapters'),
      lines: [
        ...titles.take(shown),
        if (titles.length > shown) tr('and {n} more', {'n': titles.length - shown}),
      ],
    );
  }

  void dispose() => settings.removeListener(_update);
}
