import 'l10n.dart';
import 'models.dart';

/// A site's answer for a title of the library that looks like another title, or like a list cut
/// short: some sites send a made-up title to whom they take for a bot.
class Doubt {
  final Gallery answer;

  /// The chapters it was compared with.
  final List<Chapter> before;

  /// How many chapters were known, and how many of those the answer still has.
  final int kept;
  final bool otherTitle;
  const Doubt(this.answer, this.before, {required this.kept, required this.otherTitle});

  /// Most of the chapters gone is how a fake answer looks. Of a few, a site does drop most at
  /// times, so then only under another name.
  static Doubt? of(Gallery title, List<Chapter> before, Gallery answer) {
    final kept = stillIn(before, answer.chapters), lost = before.length - kept;
    if (lost * 2 <= before.length) return null;
    final other = !sameTitle(title.title, answer.title, [for (final g in [title, answer]) ...[g.titleAlt, for (final n in g.names) n.title]]);
    return lost >= 5 || other ? Doubt(answer, before, kept: kept, otherTitle: other) : null;
  }

  /// How many of [before] [now] has: by id, or else by number or name, as a site may give all of
  /// them new addresses.
  static int stillIn(List<Chapter> before, List<Chapter> now) {
    final ids = {for (final c in now) c.id}, numbers = {for (final c in now) ?c.number}, names = {for (final c in now) if (c.title.isNotEmpty) c.title};
    return before.where((c) => ids.contains(c.id) || (c.number == null ? names.contains(c.title) : numbers.contains(c.number))).length;
  }

  String says(String site) => otherTitle
      ? tr('{site} sent another title, “{title}”. The chapters from before are kept.', {'site': site, 'title': answer.title})
      : tr('{site} sent {n} of {total} chapters. The ones from before are kept.', {'site': site, 'n': kept, 'total': before.length});
}

String _plain(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

/// Whether [a] and [b] name one title: a list may cut a name short, or show another of its
/// [names].
bool sameTitle(String a, String b, [Iterable<String> names = const []]) {
  final x = _plain(a.replaceFirst(RegExp(r'(…|\.\.\.)\s*$'), ''));
  for (final name in [b, ...names]) {
    final y = _plain(name);
    if (x == y || (x.isNotEmpty && y.isNotEmpty && (x.contains(y) || y.contains(x)))) return true;
  }
  return false;
}
