/// Which item of [before] each of [after] is, by what they say: null for a new one. One that says
/// something else in the place of one that's gone is that one, edited.
List<int?> sameItems(List<String> before, List<String> after) {
  final where = <String, List<int>>{};
  for (final (i, s) in before.indexed) {
    (where[s] ??= []).add(i);
  }
  final of = [for (final s in after) switch (where[s]) { final l? when l.isNotEmpty => l.removeAt(0), _ => null }];
  pairEdited(of, {for (final l in where.values) ...l}, before.length);
  return of;
}

/// Completes [of] ([sameItems]' answer so far): an item with none yet is the one of [gone] that was
/// beside the same neighbour, in a list that was [length] long.
void pairEdited(List<int?> of, Set<int> gone, int length) {
  for (var i = 0; i < of.length && gone.isNotEmpty; i++) {
    if (of[i] != null) continue;
    final next = i + 1 < of.length ? of[i + 1] : length;
    final after = i == 0 ? 0 : switch (of[i - 1]) { null => null, final p => p + 1 };
    of[i] = [?after, if (next != null) next - 1].where(gone.remove).firstOrNull;
  }
}

/// [now] with what was done to [before] to make it [after]. What else changed in it meanwhile stays,
/// and one that was edited is there also when it was taken away meanwhile.
List<String> editedList(List<String> before, List<String> after, List<String> now) {
  final from = sameItems(before, now), here = {...from};
  final to = [for (final (i, b) in sameItems(before, after).indexed) b == null || here.contains(b) || after[i] == before[b] ? b : null];
  final at = {for (final (i, b) in to.indexed) ?b: i};
  // Each with its place in [after]; none for what came in meanwhile.
  final out = <(String, int?)>[
    for (final (i, b) in from.indexed)
      if (b == null) (now[i], null) else if (at[b] case final a?) (after[a] == before[b] ? now[i] : after[a], a),
  ];
  final kept = [for (final b in to) ?b];
  if ([for (var i = 1; i < kept.length; i++) kept[i] < kept[i - 1]].contains(true)) {
    final inOrder = [for (final x in out) if (x.$2 != null) x]..sort((a, b) => a.$2!.compareTo(b.$2!));
    var n = 0;
    for (final (i, x) in out.indexed) {
      if (x.$2 != null) out[i] = inOrder[n++];
    }
  }
  final last = to.lastIndexWhere((b) => b != null);
  for (final (i, b) in to.indexed) {
    if (b != null) continue;
    final before = out.lastIndexWhere((x) => x.$2 != null && x.$2! < i);
    out.insert(i > last ? out.length : before + 1, (after[i], i));
  }
  return [for (final (s, _) in out) s];
}
