/// True for identical ID sequences (not just identical sets).
bool sameIdOrder(List<int> first, List<int> second) =>
    first.length == second.length &&
    first.indexed.every((entry) => entry.$2 == second[entry.$1]);

/// Validates the full list expected by the backend, including locked entries.
bool isReorderOf(List<int> current, List<int> next, Set<int> locked) {
  final ids = current.toSet();
  final candidate = next.toSet();
  return ids.length == current.length &&
      next.length == current.length &&
      candidate.length == ids.length &&
      ids.containsAll(candidate) &&
      current.indexed.every(
        (entry) => !locked.contains(entry.$2) || next[entry.$1] == entry.$2,
      );
}

/// Render a preview once the interaction has produced a complete order.
List<T> rowsInIdOrder<T>(List<T> rows, List<int> ids, int Function(T) idOf) {
  final byId = {for (final row in rows) idOf(row): row};
  return List.unmodifiable(ids.map((id) => byId[id]!));
}

/// Match the WebUI: move inside a continuous range with no locked rows.
List<int>? moveRowIds(List<int> ids, Set<int> locked, int moving, int target) {
  final from = ids.indexOf(moving), to = ids.indexOf(target);
  if (from < 0 || to < 0 || from == to) return null;
  final start = from < to ? from : to, end = from < to ? to : from;
  for (var i = start; i <= end; i++) {
    if (locked.contains(ids[i])) return null;
  }
  return [...ids]
    ..removeAt(from)
    ..insert(to, moving);
}
