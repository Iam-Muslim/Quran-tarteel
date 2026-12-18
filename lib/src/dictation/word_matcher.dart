// lib/src/dictation/word_matcher.dart
import 'dart:math';
import 'dart:typed_data';

import '../config.dart';
import '../core_types.dart';
import '../tajweed/tajweed_types.dart';

class WordMatchResult {
  final double pathCost;
  final int tokensConsumed;
  final int matchStart;
  final int consEdits;
  final int vowelEdits;
  final int skippedCons;
  final String cleanAsr;
  final List<double> timestamps;
  final List<PhonemeGroupAlignment> trace;

  const WordMatchResult({
    required this.pathCost,
    required this.tokensConsumed,
    this.matchStart = 0,
    this.consEdits = 0,
    this.vowelEdits = 0,
    this.skippedCons = 0,
    required this.cleanAsr,
    required this.timestamps,
    required this.trace,
  });
}

/// DP word-level matcher implementing free prefix skip and 3 weighted edit
/// classes (substitute, delete, insert) over consonant and vowel phoneme tokens.
class QuranDictationMatcher {
  static const double _impossibleCost = 1e6;

  // Backtrack op codes: 0=match/substitute, 1=delete ref, 2=insert asr.
  static const int _btSub = 0;
  static const int _btDel = 1;
  static const int _btIns = 2;

  Float64List _dp = Float64List(2048);
  Uint8List _bt = Uint8List(2048);
  final List<int> _revSteps = [];
  final List<double> _revTs = [];

  String? lastRejectReason;

  void _addStep(AlignmentOp op, int refIdx, int predIdx) {
    _revSteps
      ..add(op.index)
      ..add(refIdx)
      ..add(predIdx);
  }

  WordMatchResult? matchWord({
    required String asrText,
    required List<double> asrTimestamps,
    required String fullPhonemes,
    required int refStart,
    required int refEnd,
    int asrOffset = 0,
    int? asrEnd,
    TrackerConfig config = const TrackerConfig(),
    bool isTajweed = false,
    bool strictSkip = false,
    bool isFinal = false,
    double tailSilenceSeconds = 0.0,
    List<TokenNeuralAcoustics>? asrAcoustics,
    MatchingPolicy? resolvedPolicy,
    double? resolvedTrailingWaitSeconds,
  }) {
    lastRejectReason = null;

    final int effectiveAsrEnd = min(asrEnd ?? asrText.length, asrText.length);
    final int m = effectiveAsrEnd - asrOffset;
    final int n = min(refEnd, fullPhonemes.length) - refStart;
    if (m <= 0 || n <= 0) {
      lastRejectReason = 'emptyInput';
      return null;
    }

    final policy = resolvedPolicy ?? config.policy;
    final trailingWait =
        resolvedTrailingWaitSeconds ?? config.trailingWaitSeconds;

    int refCons = 0;
    for (int j = refStart; j < refStart + n; j++) {
      if (!PhoneticSymbols.isVowelChar(fullPhonemes.codeUnitAt(j))) {
        refCons++;
      }
    }

    final int stride = n + 1;
    final int needed = (m + 1) * stride;
    if (_dp.length < needed) {
      final int sz = max(needed, _dp.length * 2);
      _dp = Float64List(sz);
      _bt = Uint8List(sz);
    }

    final int filledRows = _fillGrid(
      asrText: asrText,
      asrOffset: asrOffset,
      asrAcoustics: asrAcoustics,
      fullPhonemes: fullPhonemes,
      refStart: refStart,
      m: m,
      n: n,
      stride: stride,
      policy: policy,
    );

    final List<({int endI, double cost})> candidates = [];
    final double maxTotalCost = policy.maxTotalCost;
    for (int i = 1; i <= filledRows; i++) {
      final double cost = _dp[i * stride + n];
      if (cost >= _impossibleCost) continue;
      if (maxTotalCost > 0 && cost > maxTotalCost + 1e-9) continue;
      candidates.add((endI: i, cost: cost));
    }
    if (candidates.isEmpty) {
      lastRejectReason = 'noValidDpPath';
      return null;
    }

    // Prefer lowest cost; break exact ties by direct match/sub at endI (keeps
    // full Madd runs), then shortest endI.
    candidates.sort((a, b) {
      final double diff = a.cost - b.cost;
      if (diff.abs() > 1e-9) return diff < 0 ? -1 : 1;
      final bool aSub = _bt[a.endI * stride + n] == _btSub;
      final bool bSub = _bt[b.endI * stride + n] == _btSub;
      if (aSub != bSub) return aSub ? -1 : 1;
      return a.endI.compareTo(b.endI);
    });

    ({
      WordMatchResult? match,
      String? rejectReason,
      int skippedCons,
      int consEdits,
    }) evalCandidate(int idx) => _evaluateCandidate(
          endI: candidates[idx].endI,
          cost: candidates[idx].cost,
          stride: stride,
          n: n,
          refCons: refCons,
          asrText: asrText,
          asrOffset: asrOffset,
          effectiveAsrEnd: effectiveAsrEnd,
          asrTimestamps: asrTimestamps,
          asrAcoustics: asrAcoustics,
          fullPhonemes: fullPhonemes,
          refStart: refStart,
          policy: policy,
          trailingWaitSeconds: trailingWait,
          strictSkip: strictSkip,
          isFinal: isFinal,
          tailSilenceSeconds: tailSilenceSeconds,
          keepTrace: isTajweed,
        );

    // Evaluate valid candidates in ascending DP cost order with branch-and-bound
    // tie-breaking so free leading skip cannot bypass an immediate valid match
    // by jumping ahead to a later repetition of the word.
    final double prefixSkipPenaltyPerCons = policy.resolvedPrefixSkipPenalty;
    WordMatchResult? bestMatch;
    double bestRankScore = double.infinity;
    String? firstReject;
    for (int k = 0; k < candidates.length; k++) {
      if (bestMatch != null && candidates[k].cost > bestRankScore + 1e-9) {
        break;
      }
      final res = evalCandidate(k);
      if (res.match == null) {
        firstReject ??= res.rejectReason;
        continue;
      }
      if (res.skippedCons == 0 && bestMatch == null) {
        return res.match;
      }
      final double rankScore =
          candidates[k].cost + prefixSkipPenaltyPerCons * res.skippedCons;
      if (bestMatch == null || rankScore < bestRankScore - 1e-9) {
        bestMatch = res.match;
        bestRankScore = rankScore;
      }
    }

    if (bestMatch != null) return bestMatch;
    lastRejectReason = firstReject ?? 'rejected';
    return null;
  }

  /// Returns the exact model token name at [gRef] inside `[wordRefStart, wordRefEnd)`
  /// so madd tokens (`"aa"`, `"ii"`, `"uu"`) and short vowel tokens (`"a"`, `"i"`, `"u"`)
  /// are never folded together when querying [TokenNeuralAcoustics.probOf].
  static String _refTokenAt(
    String fullPhonemes,
    int gRef,
    int wordRefStart,
    int wordRefEnd,
  ) {
    final int ch = fullPhonemes.codeUnitAt(gRef);
    if (PhoneticSymbols.isVowelChar(ch)) {
      final bool samePrev =
          gRef > wordRefStart && fullPhonemes.codeUnitAt(gRef - 1) == ch;
      final bool sameNext =
          gRef + 1 < wordRefEnd && fullPhonemes.codeUnitAt(gRef + 1) == ch;
      if (samePrev || sameNext) {
        final String c = fullPhonemes.substring(gRef, gRef + 1);
        return '$c$c';
      }
    }
    return fullPhonemes.substring(gRef, gRef + 1);
  }

  static double _subCost(
    int asrCode,
    int refCode,
    String fullPhonemes,
    int gRef,
    int wordRefStart,
    int wordRefEnd,
    MatchingPolicy policy,
    TokenNeuralAcoustics? acoustics,
  ) {
    if (asrCode == refCode) return 0.0;

    final bool asrV = PhoneticSymbols.isVowelChar(asrCode);
    final bool refV = PhoneticSymbols.isVowelChar(refCode);
    if (asrV != refV) return _impossibleCost;

    final bool blocked = asrV
        ? policy.maxVowelEdits == 0
        : policy.maxConsonantEdits == 0;
    if (blocked) return _impossibleCost;

    final double baseCost =
        asrV ? policy.vowelSubCost : policy.consonantEditCost;
    final double prob = acoustics == null
        ? 0.0
        : acoustics
            .probOf(_refTokenAt(fullPhonemes, gRef, wordRefStart, wordRefEnd))
            .clamp(0.0, 1.0);
    return baseCost * (1.0 - prob);
  }

  static double _delCost(
    String fullPhonemes,
    int gRef,
    int wordRefStart,
    MatchingPolicy policy,
  ) {
    final int refCode = fullPhonemes.codeUnitAt(gRef);
    if (PhoneticSymbols.isVowelChar(refCode)) {
      if (policy.maxVowelEdits == 0) return _impossibleCost;
      final bool isLongExtension =
          gRef > wordRefStart && fullPhonemes.codeUnitAt(gRef - 1) == refCode;
      return isLongExtension
          ? policy.longToShortCost
          : policy.vowelEditCost;
    }
    return policy.maxConsonantEdits == 0
        ? _impossibleCost
        : policy.consonantEditCost;
  }

  static double _insCost(
    int asrCode,
    MatchingPolicy policy,
  ) {
    if (PhoneticSymbols.isVowelChar(asrCode)) {
      return policy.maxVowelEdits == 0
          ? _impossibleCost
          : policy.vowelEditCost;
    }
    return policy.maxConsonantEdits == 0
        ? _impossibleCost
        : policy.consonantEditCost;
  }

  int _fillGrid({
    required String asrText,
    required int asrOffset,
    required List<TokenNeuralAcoustics>? asrAcoustics,
    required String fullPhonemes,
    required int refStart,
    required int m,
    required int n,
    required int stride,
    required MatchingPolicy policy,
  }) {
    final dp = _dp;
    final bt = _bt;
    dp[0] = 0.0;
    bt[0] = _btSub;
    for (int j = 1; j <= n; j++) {
      dp[j] =
          dp[j - 1] + _delCost(fullPhonemes, refStart + j - 1, refStart, policy);
      bt[j] = _btDel;
    }
    for (int i = 1; i <= m; i++) {
      dp[i * stride] = 0.0; // Free skip of unmatched leading ASR tokens.
      bt[i * stride] = _btIns;
    }

    int stopAtRow = m;
    for (int i = 1; i <= stopAtRow; i++) {
      final int absIdx = asrOffset + i - 1;
      final int aCode = asrText.codeUnitAt(absIdx);
      final TokenNeuralAcoustics? acoustics =
          (asrAcoustics != null && absIdx < asrAcoustics.length)
              ? asrAcoustics[absIdx]
              : null;
      final int row = i * stride;
      final int prev = (i - 1) * stride;

      for (int j = 1; j <= n; j++) {
        final int gRef = refStart + j - 1;
        final int rCode = fullPhonemes.codeUnitAt(gRef);

        final double sub = dp[prev + j - 1] +
            _subCost(
              aCode,
              rCode,
              fullPhonemes,
              gRef,
              refStart,
              refStart + n,
              policy,
              acoustics,
            );
        final double del = dp[row + j - 1] + _delCost(fullPhonemes, gRef, refStart, policy);
        final double ins = dp[prev + j] + _insCost(aCode, policy);

        if (sub < del && sub <= ins) {
          dp[row + j] = sub;
          bt[row + j] = _btSub;
        } else if (del <= ins) {
          dp[row + j] = del;
          bt[row + j] = _btDel;
        } else {
          dp[row + j] = ins;
          bt[row + j] = _btIns;
        }
      }

      if (stopAtRow == m && dp[row + n] <= 1e-9) {
        stopAtRow = min(m, i + 2);
      }
    }

    return stopAtRow;
  }

  ({
    WordMatchResult? match,
    String? rejectReason,
    int skippedCons,
    int consEdits,
  }) _evaluateCandidate({
    required int endI,
    required double cost,
    required int stride,
    required int n,
    required int refCons,
    required String asrText,
    required int asrOffset,
    required int effectiveAsrEnd,
    required List<double> asrTimestamps,
    required List<TokenNeuralAcoustics>? asrAcoustics,
    required String fullPhonemes,
    required int refStart,
    required MatchingPolicy policy,
    required double trailingWaitSeconds,
    required bool strictSkip,
    required bool isFinal,
    double tailSilenceSeconds = 0.0,
    required bool keepTrace,
  }) {
    int ci = endI;
    int cj = n;
    _revSteps.clear();
    _revTs.clear();

    int consEdits = 0;
    int consDeleted = 0;
    int consInserted = 0;
    int vowelEdits = 0;
    bool hasInvalidSub = false;
    bool seenMatchedCons = false;
    bool hasDeletedTrailingCons = false;
    bool hasDeletedTrailingVowel = false;

    while (cj > 0) {
      final int gRef = refStart + cj - 1;
      final int op = (ci == 0) ? _btDel : _bt[ci * stride + cj];
      final int refCode = fullPhonemes.codeUnitAt(gRef);
      final bool isVowel = PhoneticSymbols.isVowelChar(refCode);

      if (op == _btSub) {
        if (!isVowel) seenMatchedCons = true;
        final int relIdx = ci - 1;
        final int absIdx = asrOffset + relIdx;
        final int asrCode = asrText.codeUnitAt(absIdx);
        final TokenNeuralAcoustics? acoustics =
            (asrAcoustics != null && absIdx < asrAcoustics.length)
                ? asrAcoustics[absIdx]
                : null;
        final double sc = _subCost(
          asrCode,
          refCode,
          fullPhonemes,
          gRef,
          refStart,
          refStart + n,
          policy,
          acoustics,
        );
        if (sc >= _impossibleCost) {
          hasInvalidSub = true;
        } else if (!isVowel && asrCode != refCode) {
          consEdits++;
        } else if (isVowel && asrCode != refCode) {
          vowelEdits++;
        }
        _addStep(
          sc == 0.0 ? AlignmentOp.match : AlignmentOp.replace,
          gRef,
          relIdx,
        );
        if (absIdx < asrTimestamps.length) _revTs.add(asrTimestamps[absIdx]);
        ci--;
        cj--;
      } else if (op == _btDel) {
        if (!seenMatchedCons) {
          if (isVowel) {
            hasDeletedTrailingVowel = true;
          } else {
            hasDeletedTrailingCons = true;
          }
        }
        if (!isVowel) {
          consEdits++;
          consDeleted++;
        } else {
          vowelEdits++;
        }
        _addStep(AlignmentOp.delete, gRef, -1);
        cj--;
      } else {
        final int relIdx = ci - 1;
        final int insCode = asrText.codeUnitAt(asrOffset + relIdx);
        if (PhoneticSymbols.isVowelChar(insCode)) {
          vowelEdits++;
        } else {
          consEdits++;
          consInserted++;
        }
        _addStep(AlignmentOp.insert, gRef, relIdx);
        ci--;
      }
    }

    final int matchStart = ci.clamp(0, endI);
    final int skippedConsCount = PhoneticSymbols.countConsonants(
      asrText,
      asrOffset,
      asrOffset + matchStart,
    );
    ({
      WordMatchResult? match,
      String? rejectReason,
      int skippedCons,
      int consEdits,
    }) reject(String reason) => (
          match: null,
          rejectReason: reason,
          skippedCons: skippedConsCount,
          consEdits: consEdits,
        );

    if (hasInvalidSub) return reject('invalidSub');
    if (policy.maxTotalCost > 0 && cost > policy.maxTotalCost + 1e-9) {
      return reject(
        'cost(${cost.toStringAsFixed(2)}>${policy.maxTotalCost.toStringAsFixed(2)})',
      );
    }
    if (policy.isExactMatch && (consEdits > 0 || vowelEdits > 0)) {
      return reject('exactMismatch');
    }
    if (vowelEdits > policy.maxVowelEdits) {
      return reject('vowelEdits($vowelEdits>${policy.maxVowelEdits})');
    }

    if (refCons > 0) {
      if (consDeleted >= refCons) {
        return reject('allConsonantsDeleted');
      }
      final bool consumedAllAsr = !PhoneticSymbols.hasConsonant(
        asrText,
        asrOffset + endI,
        effectiveAsrEnd,
      );
      if (consumedAllAsr &&
          !isFinal &&
          hasDeletedTrailingCons &&
          (!policy.allowTrailingConsonantDeletion ||
              tailSilenceSeconds < trailingWaitSeconds)) {
        return reject('waitingTrailingConsonant');
      }
      if (consumedAllAsr &&
          !isFinal &&
          hasDeletedTrailingVowel &&
          tailSilenceSeconds < trailingWaitSeconds) {
        return reject('waitingTrailingPhoneme');
      }

      // Skip-anchor confirmation requires a clean consonant skeleton.
      // For normal matching, `insertion` is off in calibration.json so noisy
      // extra consonants are capped separately from consonant sub/del edits,
      // and 2-consonant words can submit 1 non-deletion edit to Stage-2 CTC.
      if (strictSkip) {
        if (consEdits > 0) {
          return reject('consEdits($consEdits>0)');
        }
      } else {
        final int consSubDel = consEdits - consInserted;
        final int maxConsSubDel = policy.capConsonantEditsByWordLength
            ? min(
                policy.maxConsonantEdits,
                refCons <= 2
                    ? (consDeleted == 0 && skippedConsCount == 0 && refCons == 2
                        ? 1
                        : 0)
                    : refCons ~/ 2,
              )
            : min(policy.maxConsonantEdits, refCons - 1);
        if (consSubDel > maxConsSubDel) {
          return reject('consEdits($consSubDel>$maxConsSubDel)');
        }
        final int maxConsIns = policy.capConsonantEditsByWordLength
            ? min(2, policy.maxConsonantEdits)
            : policy.maxConsonantEdits;
        if (consInserted > maxConsIns) {
          return reject('consIns($consInserted>$maxConsIns)');
        }
      }
    }

    final List<PhonemeGroupAlignment> trace = keepTrace
        ? [
            for (int k = _revSteps.length - 3; k >= 0; k -= 3)
              PhonemeGroupAlignment(
                opType: AlignmentOp.values[_revSteps[k]],
                refIdx: _revSteps[k + 1],
                predIdx: _revSteps[k + 2],
              ),
          ]
        : const [];

    return (
      match: WordMatchResult(
        pathCost: cost / max(1, n),
        tokensConsumed: endI,
        matchStart: matchStart,
        consEdits: consEdits,
        vowelEdits: vowelEdits,
        skippedCons: skippedConsCount,
        cleanAsr: asrText.substring(asrOffset + matchStart, asrOffset + endI),
        timestamps: List<double>.of(_revTs.reversed),
        trace: trace,
      ),
      rejectReason: null,
      skippedCons: skippedConsCount,
      consEdits: consEdits,
    );
  }
}

class VariantMatchResult {
  final WordMatchResult result;
  final bool frontierIsNonCanonicalVariant;
  final String? variantForm;
  final List<int>? variantClasses;

  const VariantMatchResult({
    required this.result,
    required this.frontierIsNonCanonicalVariant,
    required this.variantForm,
    required this.variantClasses,
  });
}

class VariantWordMatcher {
  static VariantMatchResult? matchWithForms({
    required QuranDictationMatcher matcher,
    required String fullPhonemes,
    required List<int>? surahCharRuleClasses,
    required List<List<String>>? surahWordForms,
    required TrackerConfig config,
    required bool isTajweed,
    required int wordIndex,
    required String asrText,
    required List<double> asrTimestamps,
    required List<TokenNeuralAcoustics> asrAcoustics,
    required int refStart,
    required int refEnd,
    int asrOffset = 0,
    int? asrEnd,
    bool strictSkip = false,
    bool isFinal = false,
    double tailSilenceSeconds = 0.0,
    MatchingPolicy? resolvedPolicy,
    double? resolvedTrailingWaitSeconds,
  }) {
    final policy = resolvedPolicy ?? config.policy;
    final trailingWait =
        resolvedTrailingWaitSeconds ?? config.trailingWaitSeconds;
    final String canonical = fullPhonemes.substring(
      refStart,
      min(refEnd, fullPhonemes.length),
    );
    final List<String> alts =
        (surahWordForms != null && wordIndex < surahWordForms.length)
            ? surahWordForms[wordIndex]
            : const <String>[];

    final WordMatchResult? primary = matcher.matchWord(
      asrText: asrText,
      asrTimestamps: asrTimestamps,
      asrOffset: asrOffset,
      asrEnd: asrEnd,
      fullPhonemes: fullPhonemes,
      refStart: refStart,
      refEnd: refEnd,
      config: config,
      isTajweed: isTajweed,
      asrAcoustics: asrAcoustics,
      strictSkip: strictSkip,
      isFinal: isFinal,
      tailSilenceSeconds: tailSilenceSeconds,
      resolvedPolicy: policy,
      resolvedTrailingWaitSeconds: trailingWait,
    );
    final String? primaryReject = matcher.lastRejectReason;
    final bool primaryWaitingTrailing =
        primary == null &&
        (primaryReject == 'waitingTrailingPhoneme' ||
            primaryReject == 'waitingTrailingConsonant');

    if (alts.isEmpty) {
      if (primary == null) return null;
      return VariantMatchResult(
        result: primary,
        frontierIsNonCanonicalVariant: false,
        variantForm: null,
        variantClasses: null,
      );
    }

    final int effectiveEnd = min(asrEnd ?? asrText.length, asrText.length);
    final int remainingLen = effectiveEnd - asrOffset;
    final bool canonicalPerfect =
        primary != null && primary.pathCost <= 1e-6 && primary.matchStart == 0;
    if (canonicalPerfect && primary.tokensConsumed >= remainingLen) {
      return VariantMatchResult(
        result: primary,
        frontierIsNonCanonicalVariant: false,
        variantForm: null,
        variantClasses: null,
      );
    }

    final int canonConsCount = PhoneticSymbols.countConsonants(canonical);
    WordMatchResult? bestRes = primary;
    String bestForm = canonical;
    bool bestIsCanonical = true;
    int bestMatchStart = primary?.matchStart ?? 0;

    for (final alt in alts) {
      if (canonicalPerfect && alt.length <= canonical.length) continue;

      final altRes = matcher.matchWord(
        asrText: asrText,
        asrTimestamps: asrTimestamps,
        asrOffset: asrOffset,
        asrEnd: asrEnd,
        fullPhonemes: alt,
        refStart: 0,
        refEnd: alt.length,
        config: config,
        isTajweed: isTajweed,
        asrAcoustics: asrAcoustics,
        strictSkip: strictSkip,
        isFinal: isFinal,
        tailSilenceSeconds: tailSilenceSeconds,
        resolvedPolicy: policy,
        resolvedTrailingWaitSeconds: trailingWait,
      );
      if (altRes == null || altRes.tokensConsumed <= 0) continue;
      // Avoid extra-consonant forms extending right into w+1's initial letter
      // when canonical already matched all consonants cleanly at the same/earlier start.
      if (primary != null &&
          primary.consEdits == 0 &&
          PhoneticSymbols.countConsonants(alt) > canonConsCount &&
          altRes.matchStart >= primary.matchStart) {
        continue;
      }
      if (primaryWaitingTrailing &&
          !isFinal &&
          tailSilenceSeconds < trailingWait &&
          !PhoneticSymbols.hasConsonant(
            asrText,
            asrOffset + altRes.tokensConsumed,
            effectiveEnd,
          )) {
        continue;
      }

      final double costDiff =
          bestRes == null ? -1.0 : altRes.pathCost - bestRes.pathCost;
      final bool better =
          bestRes == null ||
          costDiff < -0.02 ||
          (costDiff.abs() <= 0.02 &&
              (altRes.matchStart < bestMatchStart ||
                  (altRes.matchStart == bestMatchStart &&
                      altRes.tokensConsumed > bestRes.tokensConsumed)));
      if (better) {
        bestRes = altRes;
        bestForm = alt;
        bestIsCanonical = false;
        bestMatchStart = altRes.matchStart;
      }
    }

    if (bestRes == null) {
      if (primaryWaitingTrailing && primaryReject != null) {
        matcher.lastRejectReason = primaryReject;
      }
      return null;
    }

    bool frontierIsVariant = false;
    List<int>? variantClasses;
    if (!bestIsCanonical && isTajweed) {
      final mapped = mapVariantRuleClasses(
        variant: bestForm,
        canonical: canonical,
        canonicalRefStart: refStart,
        surahCharRuleClasses: surahCharRuleClasses,
      );
      variantClasses = mapped.classes;
      if (bestRes.trace.isNotEmpty) {
        for (int k = bestRes.trace.length - 1; k >= 0; k--) {
          final a = bestRes.trace[k];
          if (a.opType == AlignmentOp.match ||
              a.opType == AlignmentOp.replace) {
            frontierIsVariant = a.refIdx >= 0 &&
                a.refIdx < bestForm.length &&
                mapped.isVariantOnly[a.refIdx];
            break;
          }
        }
      }
    }

    return VariantMatchResult(
      result: bestRes,
      frontierIsNonCanonicalVariant: frontierIsVariant,
      variantForm: bestIsCanonical ? null : bestForm,
      variantClasses: bestIsCanonical ? null : variantClasses,
    );
  }

  static ({List<int> classes, List<bool> isVariantOnly}) mapVariantRuleClasses({
    required String variant,
    required String canonical,
    required int canonicalRefStart,
    required List<int>? surahCharRuleClasses,
  }) {
    final int m = variant.length;
    final int n = canonical.length;
    final classes = List<int>.filled(m, 0);
    final isVariantOnly = List<bool>.filled(m, false);
    if (m == 0 || n == 0) {
      return (classes: classes, isVariantOnly: isVariantOnly);
    }

    final int stride = n + 1;
    final lcs = List<int>.filled((m + 1) * stride, 0);
    for (int i = m - 1; i >= 0; i--) {
      for (int j = n - 1; j >= 0; j--) {
        if (variant.codeUnitAt(i) == canonical.codeUnitAt(j)) {
          lcs[i * stride + j] = 1 + lcs[(i + 1) * stride + j + 1];
        } else {
          final int d = lcs[(i + 1) * stride + j];
          final int r = lcs[i * stride + j + 1];
          lcs[i * stride + j] = d >= r ? d : r;
        }
      }
    }

    for (int i = 0, j = 0; i < m;) {
      if (j < n && variant.codeUnitAt(i) == canonical.codeUnitAt(j)) {
        final int absCanon = canonicalRefStart + j;
        classes[i] = (surahCharRuleClasses != null &&
                absCanon < surahCharRuleClasses.length)
            ? surahCharRuleClasses[absCanon]
            : 0;
        i++;
        j++;
      } else if (j < n && lcs[(i + 1) * stride + j] < lcs[i * stride + j + 1]) {
        j++;
      } else {
        isVariantOnly[i] = true;
        i++;
      }
    }
    return (classes: classes, isVariantOnly: isVariantOnly);
  }
}
