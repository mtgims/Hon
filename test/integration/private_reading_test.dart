// Private reading, with the app's real files: what it leaves on disk and what it still keeps.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';

import '../support/fake_site.dart';
import '../support/harness.dart';

void main() {
  test('what is read, searched and opened while it is on is nowhere after a restart, what is marked is, and it is off again', () async {
    final h = await Harness.start();
    var a = await h.open();
    final src = await h.install(a);
    final s = await src.detail((await src.search(SearchQuery(text: 'Moonlit Garden'))).items.single);
    String same(FeedTab t) => t.query.text;
    FeedTab asked(String text) => FeedTab('', src.id, SearchQuery(text: text));
    a.settings.searched(asked('before'), same);

    a.settings.private = true;
    a.history.record(s.chapterOf(s.chapters[0]), 2);
    a.settings
      ..searched(asked('secret'), same)
      ..openedSource(src.id);
    a.history.markRead([s.chapterOf(s.chapters[1])]);
    await h.close(a);

    a = await h.open();
    expect(a.settings.private, isFalse);
    expect((await a.history.everything()).keys, ['${FakeSite.extensionId}:1#c2']);
    expect([for (final t in a.settings.recent) t.query.text], ['before']);
    expect(a.settings.sourceUse, isEmpty);

    a.history.record(s.chapterOf(s.chapters[0]), 2);
    await a.flush();
    expect(await a.history.everything(), hasLength(2));
  });
}
