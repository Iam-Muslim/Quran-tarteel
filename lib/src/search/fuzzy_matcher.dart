// lib/src/search/fuzzy_matcher.dart
// Shared Bit-Parallel (Myers) & DP approximate string matching utilities.

import 'dart:math';
import 'dart:typed_data';

class FuzzyMatch {
  final int start;
  final int end;
  final int dist;

  const FuzzyMatch({required this.start, required this.end, required this.dist});
}

/// Finds all occurrences of [query] in [text] with Levenshtein distance <= [maxDist].
/// Uses Gene Myers' 64-bit Bit-Parallel algorithm for queries up to 64 chars
/// on 64-bit targets, falling back to DP on JS web (`dart2js`, where
/// `Uint64List` and 64-bit bitwise operations are unsupported) and for >64 chars.
List<FuzzyMatch> findNearMatches(String query, String text, int maxDist) {
  final int n = query.length;
  final int m = text.length;

  if (n == 0 || m == 0 || maxDist < 0) return const [];

  if (n <= 64 && !identical(0, 0.0)) {
    return _bitParallelSearch(query, text, maxDist);
  }
  return _dpSearch(query, text, maxDist);
}

/// Scans [count] chars of [text] from [start] by [step] and returns every
/// `(k, dist)` where [query] ends at the `k`th scanned char within [maxDist].
List<({int k, int dist})> _myersScan(
  List<int> query,
  List<int> text,
  int maxDist, {
  required int start,
  required int step,
  required int count,
}) {
  final int n = query.length;
  final Uint64List charMask = Uint64List(2048);
  for (int i = 0; i < n; i++) {
    if (query[i] < 2048) charMask[query[i]] |= (1 << i);
  }

  final int fullMask = (1 << n) - 1;
  final int topMask = 1 << (n - 1);
  int vp = fullMask;
  int vn = 0;
  int dist = n;
  final List<({int k, int dist})> found = [];

  for (int k = 0; k < count; k++) {
    final int code = text[start + k * step];
    final int pm = code < 2048 ? charMask[code] : 0;
    final int x = pm | vn;
    final int d0 = (((pm & vp) + vp) ^ vp) | x;
    final int hn = vp & d0;
    int hp = vn | (~(vp | d0) & fullMask);

    if ((hp & topMask) != 0) dist++;
    if ((hn & topMask) != 0) dist--;

    hp = (hp << 1) & fullMask;
    final int hnShifted = (hn << 1) & fullMask;
    vp = (hnShifted | (~(d0 | hp) & fullMask)) & fullMask;
    vn = hp & d0;

    if (dist <= maxDist) found.add((k: k, dist: dist));
  }
  return found;
}

List<FuzzyMatch> _bitParallelSearch(String query, String text, int maxDist) {
  final int n = query.length;
  final List<int> queryUnits = query.codeUnits;
  final List<int> reversedQuery = queryUnits.reversed.toList();
  final List<int> textUnits = text.codeUnits;

  final ends = _myersScan(
    queryUnits,
    textUnits,
    maxDist,
    start: 0,
    step: 1,
    count: textUnits.length,
  );
  final filtered = _filterOverlapping([
    for (final e in ends)
      FuzzyMatch(start: max(0, e.k + 1 - n), end: e.k + 1, dist: e.dist),
  ]);

  // Scan back from each end for the exact start: the longest closest match.
  return [
    for (final m in filtered)
      FuzzyMatch(
        start: m.end -
            1 -
            _myersScan(
              reversedQuery,
              textUnits,
              m.dist,
              start: m.end - 1,
              step: -1,
              count: min(m.end, n + m.dist + 4),
            ).reduce((a, b) => b.dist <= a.dist ? b : a).k,
        end: m.end,
        dist: m.dist,
      ),
  ];
}

List<FuzzyMatch> _dpSearch(String query, String text, int maxDist) {
  final List<FuzzyMatch> matches = [];
  final int n = query.length;
  final int m = text.length;

  Int32List prevDist = Int32List(n + 1);
  Int32List prevStart = Int32List(n + 1);
  Int32List currDist = Int32List(n + 1);
  Int32List currStart = Int32List(n + 1);

  for (int i = 0; i <= n; i++) {
    prevDist[i] = i;
    prevStart[i] = 0;
  }

  final List<int> queryUnits = query.codeUnits;
  final List<int> textUnits = text.codeUnits;
  // Rows below [last] are already past [maxDist] and cannot come back.
  int last = min(n, maxDist + 1);

  for (int j = 1; j <= m; j++) {
    currDist[0] = 0;
    currStart[0] = j;

    final int textChar = textUnits[j - 1];

    for (int i = 1; i <= last; i++) {
      final int cost = queryUnits[i - 1] == textChar ? 0 : 1;

      final int replaceDist = prevDist[i - 1] + cost;
      final int replaceStart = prevStart[i - 1];

      final int deleteQueryDist = prevDist[i] + 1;
      final int deleteQueryStart = prevStart[i];

      final int insertQueryDist = currDist[i - 1] + 1;
      final int insertQueryStart = currStart[i - 1];

      int minDist = replaceDist;
      int bestStart = replaceStart;

      if (deleteQueryDist < minDist ||
          (deleteQueryDist == minDist && deleteQueryStart > bestStart)) {
        minDist = deleteQueryDist;
        bestStart = deleteQueryStart;
      }
      if (insertQueryDist < minDist ||
          (insertQueryDist == minDist && insertQueryStart > bestStart)) {
        minDist = insertQueryDist;
        bestStart = insertQueryStart;
      }

      currDist[i] = minDist;
      currStart[i] = bestStart;
    }

    while (currDist[last] > maxDist) {
      last--;
    }
    if (last < n) {
      currDist[++last] = maxDist + 1;
    } else {
      matches.add(
        FuzzyMatch(
          start: currStart[n],
          end: j,
          dist: currDist[n],
        ),
      );
    }

    final Int32List tempDist = prevDist;
    prevDist = currDist;
    currDist = tempDist;

    final Int32List tempStart = prevStart;
    prevStart = currStart;
    currStart = tempStart;
  }

  return _filterOverlapping(matches);
}

List<FuzzyMatch> _filterOverlapping(List<FuzzyMatch> matches) {
  if (matches.isEmpty) return const [];

  matches.sort((a, b) {
    if (a.start != b.start) return a.start.compareTo(b.start);
    if (a.end != b.end) return a.end.compareTo(b.end);
    return a.dist.compareTo(b.dist);
  });

  final List<FuzzyMatch> filtered = [];
  FuzzyMatch current = matches[0];

  for (int i = 1; i < matches.length; i++) {
    final FuzzyMatch next = matches[i];

    if (next.start < current.end) {
      if (next.dist < current.dist) {
        current = next;
      } else if (next.dist == current.dist) {
        final int currentLen = current.end - current.start;
        final int nextLen = next.end - next.start;
        if (nextLen < currentLen) {
          current = next;
        }
      }
    } else {
      filtered.add(current);
      current = next;
    }
  }
  filtered.add(current);
  return filtered;
}
