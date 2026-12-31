import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

void main() {
  keepTimerWaiting();
  test('keeps steps that took a while or failed, and drops quick ones that went well', () async {
    final s = Steps(worth: const Duration(milliseconds: 100));
    final from = s.now;
    s.end(s.begin('request', 'quick.test'));
    s.end(s.begin('request', 'refused.test'), '403');
    final slow = s.begin('request', 'slow.test');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    s.end(slow);
    s.done('body', 'cut.test', const Duration(milliseconds: 20), 'The response stopped arriving');
    expect([for (final j in s.since(from)) [j['host'], j['outcome']]], [
      ['refused.test', '403'],
      ['slow.test', null],
      ['cut.test', 'The response stopped arriving'],
    ]);
    expect(s.since(from)[1]['ms'], inInclusiveRange(140, 400));
  });

  test('what a call waits on is the step open longest, once it is open long enough to matter', () async {
    final s = Steps(worth: const Duration(milliseconds: 100));
    s.begin('browser check', 'check.test');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    s.begin('request', 'later.test');
    expect(s.longestOpen, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(s.longestOpen?.what, 'a browser check at check.test');
    expect(s.since(Duration.zero).first, containsPair('open', true));
  });

  test('a step reported late by another isolate starts when it began there', () {
    final s = Steps();
    s.begin('request', 'site.test', ago: const Duration(seconds: 5));
    expect(s.longestOpen?.host, 'site.test');
    expect(s.since(Duration.zero).single['ms'], greaterThanOrEqualTo(5000));
  });

  test('keeps only the newest steps', () {
    final s = Steps(keep: 3);
    for (var i = 0; i < 5; i++) {
      s.done('request', 'h$i.test', Duration.zero, 'failed');
    }
    expect([for (final j in s.since(Duration.zero)) j['host']], ['h2.test', 'h3.test', 'h4.test']);
  });
}
