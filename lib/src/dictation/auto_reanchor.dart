// lib/src/dictation/auto_reanchor.dart
// Fuzzy re-anchoring across a track when dictation stalls past threshold.

import 'dart:math';

import '../config.dart';
import '../search/fuzzy_matcher.dart';

/// Candidate jump target identified by [AutoReanchorFinder].
typedef ReanchorCandidate = ({int wordIndex, int dist, int probeOffset});

/// Searches within the active track while guarding against Mutashabihat
/// (ambiguous similar passages). Respects [ReanchorPolicy.allowBackward].
class AutoReanchorFinder {
  /// Maps a character index in [fullPhonemes] to its enclosing global word index.
  static int findWordIndexAtPhonemeOffset(
    List<int> wordBoundaries,
    int wordCount,
    int charOffset,
  ) {
    if (wordBoundaries.isEmpty) return 0;
    int low = 0;
    int high = wordBoundaries.length - 1;
    int found = 0;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (wordBoundaries[mid] <= charOffset) {
        found = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return found.clamp(0, wordCount);
  }

  static ReanchorCandidate? _probeQueryWindow({
    required String queryText,
    required int offset,
    required String fullPhonemes,
    required List<int> wordBoundaries,
    required int wordCount,
    required int targetWordCursor,
    required int minWordIndex,
    required TrackerConfig config,
  }) {
    final reanchor = config.reanchor;
    final int qLen = queryText.length;
    final int minRequiredLen = config.reanchorStallThreshold > 0
        ? min(reanchor.maxMinQueryLen, config.reanchorStallThreshold)
        : reanchor.minQueryLen;
    if (qLen < minRequiredLen) return null;

    final int maxDist = (qLen * reanchor.maxDistRatio).toInt();
    // Rivals just past [maxDist] still make the best match ambiguous.
    final List<FuzzyMatch> matches = findNearMatches(
      queryText,
      fullPhonemes,
      maxDist + reanchor.ambiguityDistGap,
    );
    if (matches.isEmpty) return null;

    final List<({int wordIndex, int dist})> candidateWords = [
      for (final m in matches)
        (
          wordIndex: findWordIndexAtPhonemeOffset(
            wordBoundaries,
            wordCount,
            m.start,
          ),
          dist: m.dist,
        ),
    ];

    candidateWords.sort((a, b) {
      if (a.dist != b.dist) return a.dist.compareTo(b.dist);
      final aSelf = a.wordIndex == targetWordCursor;
      final bSelf = b.wordIndex == targetWordCursor;
      if (aSelf != bSelf) return aSelf ? -1 : 1;
      final aFwd = a.wordIndex > targetWordCursor;
      final bFwd = b.wordIndex > targetWordCursor;
      if (aFwd != bFwd) return aFwd ? -1 : 1;
      return (a.wordIndex - targetWordCursor)
          .abs()
          .compareTo((b.wordIndex - targetWordCursor).abs());
    });
    final best = candidateWords[0];
    if (best.dist > maxDist ||
        best.wordIndex == targetWordCursor ||
        !reanchor.allowBackward && best.wordIndex < minWordIndex) {
      return null;
    }

    for (int i = 1; i < candidateWords.length; i++) {
      final c = candidateWords[i];
      if ((c.wordIndex - best.wordIndex).abs() > reanchor.ambiguityWordGap &&
          (c.dist - best.dist) < reanchor.ambiguityDistGap) {
        return null;
      }
    }

    return (
      wordIndex: best.wordIndex,
      dist: best.dist,
      probeOffset: offset,
    );
  }

  /// Attempts to locate an unambiguous match for [rawQuery] within the track
  /// (excluding [targetWordCursor]; not before [minWordIndex], by default the
  /// cursor, when [ReanchorPolicy.allowBackward] is `false`), returning `null`
  /// if no unique match meets thresholds.
  static ReanchorCandidate? findReanchor({
    required String rawQuery,
    required String fullPhonemes,
    required List<int> wordBoundaries,
    required int wordCount,
    required int targetWordCursor,
    int? minWordIndex,
    required TrackerConfig config,
  }) {
    final reanchor = config.reanchor;
    ReanchorCandidate? probe(String queryText, int offset) => _probeQueryWindow(
          queryText: queryText,
          offset: offset,
          fullPhonemes: fullPhonemes,
          wordBoundaries: wordBoundaries,
          wordCount: wordCount,
          targetWordCursor: targetWordCursor,
          minWordIndex: minWordIndex ?? targetWordCursor,
          config: config,
        );

    final int fullLen = min(reanchor.fullQueryMaxLen, rawQuery.length);
    var result = probe(rawQuery.substring(0, fullLen), 0);

    if (result == null && fullLen > reanchor.frontQueryMaxLen) {
      result = probe(rawQuery.substring(0, reanchor.frontQueryMaxLen), 0);
    }

    if (result == null && rawQuery.length > reanchor.tailQueryMaxLen) {
      final int tailOffset = rawQuery.length - reanchor.tailQueryMaxLen;
      result = probe(rawQuery.substring(tailOffset), tailOffset);
    }

    return result;
  }
}
