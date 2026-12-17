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
  final String cleanAsr;
  final List<double> timestamps;
  final List<PhonemeGroupAlignment> trace;

  const WordMatchResult({
    required this.pathCost,
    required this.tokensConsumed,
    this.matchStart = 0,
    required this.cleanAsr,
    required this.timestamps,
    required this.trace,
  });
}

/// DP word-level matcher implementing free prefix skip and 3 weighted edit
/// classes (swap, drop, insert) over consonant and vowel phoneme tokens.
class QuranDictationMatcher {
  static const double _impossibleCost = 1e6;
  static const double _repeatEditCost = 0.15;
  static const double _consonantSwapCost = 0.80;
  static const double _lowConfSubCost = 0.85;

  // Backtrack op codes: 0=match/sub, 1=delete ref, 2=insert asr,
  // 3..6=swap(di in {2,3}, dj in {2,3}).
  static const int _btSub = 0;
  static const int _btDel = 1;
  static const int _btIns = 2;
  static const int _btSwapBase = 3;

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
    List<TokenNeuralAcoustics>? asrAcoustics,
  }) {
    lastRejectReason = null;

    final int effectiveAsrEnd = min(asrEnd ?? asrText.length, asrText.length);
    final int m = effectiveAsrEnd - asrOffset;
    final int n = min(refEnd, fullPhonemes.length) - refStart;
    if (m <= 0 || n <= 0) {
      lastRejectReason = 'emptyInput';
      return null;
    }

    int refCons = 0;
    int refVowelSlots = 0;
    int firstConsIdx = -1;
    int lastConsIdx = -1;
    bool prevWasVowel = false;
    for (int j = refStart; j < refStart + n; j++) {
      if (!PhoneticSymbols.isVowelChar(fullPhonemes.codeUnitAt(j))) {
        refCons++;
        if (firstConsIdx < 0) firstConsIdx = j;
        lastConsIdx = j;
        prevWasVowel = false;
      } else if (!prevWasVowel) {
        refVowelSlots++;
        prevWasVowel = true;
      }
    }

    final int stride = n + 1;
    final int needed = (m + 1) * stride;
    if (_dp.length < needed) {
      final int sz = max(needed, _dp.length * 2);
      _dp = Float64List(sz);
      _bt = Uint8List(sz);
    }

    final policy = config.policy;
    final double minAcousticProb =
        strictSkip ? policy.skipMinAcousticProb : policy.minAcousticProb;
    final bool allowShortVowelSub =
        !policy.isExactMatch &&
        policy.allowShortVowelSub &&
        refCons >= (strictSkip ? 4 : 3);
    final bool allowSwap = !policy.isExactMatch && !strictSkip && refCons >= 3;

    final int filledRows = _fillGrid(
      asrText: asrText,
      asrOffset: asrOffset,
      asrAcoustics: asrAcoustics,
      fullPhonemes: fullPhonemes,
      refStart: refStart,
      refEnd: refStart + n,
      m: m,
      n: n,
      stride: stride,
      policy: policy,
      minAcousticProb: minAcousticProb,
      strictSkip: strictSkip,
      allowShortVowelSub: allowShortVowelSub,
      allowSwap: allowSwap,
    );

    final List<({int endI, double cost})> candidates = [];
    for (int i = 1; i <= filledRows; i++) {
      final double cost = _dp[i * stride + n];
      if (cost < _impossibleCost) {
        candidates.add((endI: i, cost: cost));
      }
    }
    if (candidates.isEmpty) {
      lastRejectReason = 'noValidDpPath';
      return null;
    }

    // Prefer lowest cost; break exact ties by continuing a direct match
    // (consumes full Madd vowel runs) and otherwise shorter endI.
    candidates.sort((a, b) {
      final double diff = a.cost - b.cost;
      if (diff.abs() > 1e-9) return diff < 0 ? -1 : 1;
      if (a.endI == b.endI + 1 && _bt[a.endI * stride + n] == _btSub) return -1;
      if (b.endI == a.endI + 1 && _bt[b.endI * stride + n] == _btSub) return 1;
      return a.endI.compareTo(b.endI);
    });

    final int checkLimit = min(candidates.length, 8);
    String? firstReject;
    for (int k = 0; k < checkLimit; k++) {
      final int endI = candidates[k].endI;
      final res = _evaluateCandidate(
        endI: endI,
        cost: candidates[k].cost,
        stride: stride,
        m: m,
        n: n,
        refCons: refCons,
        refVowelSlots: refVowelSlots,
        firstConsIdx: firstConsIdx,
        lastConsIdx: lastConsIdx,
        asrText: asrText,
        asrOffset: asrOffset,
        asrTimestamps: asrTimestamps,
        asrAcoustics: asrAcoustics,
        fullPhonemes: fullPhonemes,
        refStart: refStart,
        refEnd: refStart + n,
        policy: policy,
        minAcousticProb: minAcousticProb,
        strictSkip: strictSkip,
        isFinal: isFinal,
        allowShortVowelSub: allowShortVowelSub,
        keepTrace: isTajweed,
      );
      if (res.match != null) return res.match;
      firstReject ??= res.rejectReason;
    }

    lastRejectReason = firstReject ?? 'rejected';
    return null;
  }

  static double _neuralSubCost(double prob, double minAcousticProb) {
    final double negLog = -log(prob.clamp(1e-6, 1.0));
    final double maxNegLog = -log(minAcousticProb.clamp(1e-6, 1.0));
    if (maxNegLog <= 0.0) return 0.30;
    return 0.30 + 0.45 * (negLog / maxNegLog);
  }

  static double _subCost(
    int asrCode,
    int refCode,
    String fullPhonemes,
    int refIdx,
    MatchingPolicy policy,
    double minAcousticProb,
    TokenNeuralAcoustics? acoustics, {
    required bool strictSkip,
    required bool allowShortVowelSub,
  }) {
    if (asrCode == refCode) return 0.0;

    final bool asrV = PhoneticSymbols.isVowelChar(asrCode);
    final bool refV = PhoneticSymbols.isVowelChar(refCode);
    if (asrV && refV) {
      if (!PhoneticSymbols.isMaddLongVowel(fullPhonemes, refIdx)) {
        if (allowShortVowelSub) {
          return policy.vowelEditCost * 0.9;
        }
        if (!strictSkip && minAcousticProb < 1.0 && acoustics != null) {
          final double? conf = acoustics.confScore;
          if (acoustics.probOf(refCode) >= minAcousticProb ||
              (conf != null && conf <= policy.lowConfThreshold)) {
            return policy.vowelEditCost * 0.9;
          }
        }
      }
      return _impossibleCost;
    }

    if (!asrV && !refV) {
      if (minAcousticProb < 1.0 && acoustics != null) {
        final double raw = acoustics.probOf(refCode);
        if (raw >= minAcousticProb) {
          return _neuralSubCost(raw, minAcousticProb);
        }
        final double? conf = acoustics.confScore;
        if (!strictSkip && conf != null && conf <= policy.lowConfThreshold) {
          return _lowConfSubCost;
        }
      }
    }

    return _impossibleCost;
  }

  static double _delCost(
    String fullPhonemes,
    int gRef,
    MatchingPolicy policy,
    int refStart,
    int refEnd,
  ) {
    final int code = fullPhonemes.codeUnitAt(gRef);
    if (!PhoneticSymbols.isVowelChar(code)) return policy.standardDeletionCost;
    if (PhoneticSymbols.isMaddLongVowel(fullPhonemes, gRef)) {
      return (gRef > refStart && code == fullPhonemes.codeUnitAt(gRef - 1))
          ? _repeatEditCost
          : policy.vowelEditCost;
    }
    return (gRef == refEnd - 1) ? 0.0 : policy.vowelEditCost;
  }

  static double _insCost(
    String asrText,
    int absIdx,
    int asrOffset,
    MatchingPolicy policy,
  ) {
    final int code = asrText.codeUnitAt(absIdx);
    if (absIdx > asrOffset && code == asrText.codeUnitAt(absIdx - 1)) {
      return _repeatEditCost;
    }
    return PhoneticSymbols.isVowelChar(code)
        ? policy.vowelEditCost
        : policy.standardInsertionCost;
  }

  static int _vowelBit(int code) {
    if (code == PhoneticSymbols.vowelACodeUnit) return 1;
    if (code == PhoneticSymbols.vowelICodeUnit) return 2;
    if (code == PhoneticSymbols.vowelUCodeUnit) return 4;
    return 0;
  }

  int _fillGrid({
    required String asrText,
    required int asrOffset,
    required List<TokenNeuralAcoustics>? asrAcoustics,
    required String fullPhonemes,
    required int refStart,
    required int refEnd,
    required int m,
    required int n,
    required int stride,
    required MatchingPolicy policy,
    required double minAcousticProb,
    required bool strictSkip,
    required bool allowShortVowelSub,
    required bool allowSwap,
  }) {
    final dp = _dp;
    final bt = _bt;
    dp[0] = 0.0;
    bt[0] = _btSub;
    for (int j = 1; j <= n; j++) {
      dp[j] =
          dp[j - 1] +
          _delCost(fullPhonemes, refStart + j - 1, policy, refStart, refEnd);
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
      final bool aIsVowel = PhoneticSymbols.isVowelChar(aCode);
      final TokenNeuralAcoustics? acoustics =
          (asrAcoustics != null && absIdx < asrAcoustics.length)
              ? asrAcoustics[absIdx]
              : null;
      final double insCost = _insCost(asrText, absIdx, asrOffset, policy);
      final int row = i * stride;
      final int prev = (i - 1) * stride;

      for (int j = 1; j <= n; j++) {
        final int rRef = refStart + j - 1;
        final int rCode = fullPhonemes.codeUnitAt(rRef);
        final bool rIsVowel = PhoneticSymbols.isVowelChar(rCode);

        final double sub =
            dp[prev + j - 1] +
            _subCost(
              aCode,
              rCode,
              fullPhonemes,
              rRef,
              policy,
              minAcousticProb,
              acoustics,
              strictSkip: strictSkip,
              allowShortVowelSub: allowShortVowelSub,
            );
        final double del =
            dp[row + j - 1] +
            _delCost(fullPhonemes, rRef, policy, refStart, refEnd);
        final double ins = dp[prev + j] + insCost;

        final bool preferSub = (aIsVowel && rIsVowel) ? sub <= del : sub < del;
        double bestVal;
        int bestOp;
        if (preferSub && sub <= ins) {
          bestVal = sub;
          bestOp = _btSub;
        } else if (del <= ins) {
          bestVal = del;
          bestOp = _btDel;
        } else {
          bestVal = ins;
          bestOp = _btIns;
        }

        if (allowSwap && !aIsVowel && !rIsVowel && aCode != rCode) {
          final swap = _swapCandidate(
            dp: dp,
            stride: stride,
            i: i,
            j: j,
            absIdx: absIdx,
            rRef: rRef,
            aCode: aCode,
            rCode: rCode,
            asrText: asrText,
            fullPhonemes: fullPhonemes,
            policy: policy,
            allowShortVowelSub: allowShortVowelSub,
          );
          if (swap != null && swap.cost < bestVal) {
            bestVal = swap.cost;
            bestOp = swap.op;
          }
        }

        dp[row + j] = bestVal;
        bt[row + j] = bestOp;
      }

      if (stopAtRow == m && dp[row + n] <= 1e-9) {
        stopAtRow = min(m, i + 2);
      }
    }

    return stopAtRow;
  }

  ({double cost, int op})? _swapCandidate({
    required Float64List dp,
    required int stride,
    required int i,
    required int j,
    required int absIdx,
    required int rRef,
    required int aCode,
    required int rCode,
    required String asrText,
    required String fullPhonemes,
    required MatchingPolicy policy,
    required bool allowShortVowelSub,
  }) {
    int dj = 0;
    if (j >= 2 &&
        !PhoneticSymbols.isVowelChar(fullPhonemes.codeUnitAt(rRef - 1))) {
      dj = 2;
    } else if (j >= 3 &&
        PhoneticSymbols.isVowelChar(fullPhonemes.codeUnitAt(rRef - 1)) &&
        !PhoneticSymbols.isMaddLongVowel(fullPhonemes, rRef - 1) &&
        !PhoneticSymbols.isVowelChar(fullPhonemes.codeUnitAt(rRef - 2))) {
      dj = 3;
    } else {
      return null;
    }
    if (fullPhonemes.codeUnitAt(rRef - dj + 1) != aCode) return null;

    int di = 0;
    if (i >= 2 && !PhoneticSymbols.isVowelChar(asrText.codeUnitAt(absIdx - 1))) {
      di = 2;
    } else if (i >= 3 &&
        PhoneticSymbols.isVowelChar(asrText.codeUnitAt(absIdx - 1)) &&
        !PhoneticSymbols.isVowelChar(asrText.codeUnitAt(absIdx - 2))) {
      di = 3;
    } else {
      return null;
    }
    if (asrText.codeUnitAt(absIdx - di + 1) != rCode) return null;

    double vowelCost = 0.0;
    if (di == 3 && dj == 3) {
      if (asrText.codeUnitAt(absIdx - 1) != fullPhonemes.codeUnitAt(rRef - 1)) {
        if (!allowShortVowelSub) return null;
        vowelCost = policy.vowelEditCost * 0.9;
      }
    } else if (di != dj) {
      vowelCost = policy.vowelEditCost;
    }

    final int op = _btSwapBase + ((di == 3 ? 2 : 0) | (dj == 3 ? 1 : 0));
    return (
      cost: dp[(i - di) * stride + (j - dj)] + _consonantSwapCost + vowelCost,
      op: op,
    );
  }

  ({WordMatchResult? match, String? rejectReason}) _evaluateCandidate({
    required int endI,
    required double cost,
    required int stride,
    required int m,
    required int n,
    required int refCons,
    required int refVowelSlots,
    required int firstConsIdx,
    required int lastConsIdx,
    required String asrText,
    required int asrOffset,
    required List<double> asrTimestamps,
    required List<TokenNeuralAcoustics>? asrAcoustics,
    required String fullPhonemes,
    required int refStart,
    required int refEnd,
    required MatchingPolicy policy,
    required double minAcousticProb,
    required bool strictSkip,
    required bool isFinal,
    required bool allowShortVowelSub,
    required bool keepTrace,
  }) {
    int ci = endI;
    int cj = n;
    _revSteps.clear();
    _revTs.clear();

    int acousticSubs = 0;
    int missingCons = 0;
    int swaps = 0;
    int vowelSubs = 0;
    int acousticVowelSubs = 0;
    bool hasInvalidSub = false;
    bool hasAnyDeviation = false;
    bool delFirstCons = false;
    bool delLastCons = false;
    bool delTrailingShortVowel = false;

    while (cj > 0) {
      final int gRef = refStart + cj - 1;
      final int op = (ci == 0) ? _btDel : _bt[ci * stride + cj];

      if (op >= _btSwapBase) {
        final int code = op - _btSwapBase;
        final int di = (code & 2) != 0 ? 3 : 2;
        final int dj = (code & 1) != 0 ? 3 : 2;
        final int aSecond = ci - 1;
        final int aFirst = ci - di;
        final int rSecond = gRef;
        final int rFirst = gRef - dj + 1;

        hasAnyDeviation = true;
        swaps++;

        if (asrOffset + aSecond < asrTimestamps.length) {
          _revTs.add(asrTimestamps[asrOffset + aSecond]);
        }
        if (di == 3 && asrOffset + ci - 2 < asrTimestamps.length) {
          _revTs.add(asrTimestamps[asrOffset + ci - 2]);
        }
        if (asrOffset + aFirst < asrTimestamps.length) {
          _revTs.add(asrTimestamps[asrOffset + aFirst]);
        }

        _addStep(AlignmentOp.replace, rSecond, aFirst);
        if (di == 3 && dj == 3) {
          final int av = asrText.codeUnitAt(asrOffset + ci - 2);
          final int rv = fullPhonemes.codeUnitAt(rSecond - 1);
          if (av != rv) vowelSubs++;
          _addStep(
            av == rv ? AlignmentOp.match : AlignmentOp.replace,
            rSecond - 1,
            ci - 2,
          );
        } else if (dj == 3) {
          _addStep(AlignmentOp.delete, rSecond - 1, -1);
        } else if (di == 3) {
          _addStep(AlignmentOp.insert, rSecond, ci - 2);
        }
        _addStep(AlignmentOp.replace, rFirst, aSecond);

        ci -= di;
        cj -= dj;
        continue;
      }

      final int refCode = fullPhonemes.codeUnitAt(gRef);
      final bool isVowel = PhoneticSymbols.isVowelChar(refCode);

      if (op == _btSub) {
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
          policy,
          minAcousticProb,
          acoustics,
          strictSkip: strictSkip,
          allowShortVowelSub: allowShortVowelSub,
        );
        if (asrCode != refCode) hasAnyDeviation = true;
        if (sc >= _impossibleCost) {
          hasInvalidSub = true;
        } else if (!isVowel && sc > 0.0) {
          acousticSubs++;
        } else if (isVowel && asrCode != refCode) {
          vowelSubs++;
          if (!allowShortVowelSub) acousticVowelSubs++;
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
        hasAnyDeviation = true;
        if (!isVowel) {
          missingCons++;
          if (gRef == firstConsIdx) delFirstCons = true;
          if (gRef == lastConsIdx) delLastCons = true;
        } else if (cj == n &&
            !PhoneticSymbols.isMaddLongVowel(fullPhonemes, gRef)) {
          delTrailingShortVowel = true;
        }
        _addStep(AlignmentOp.delete, gRef, -1);
        cj--;
      } else {
        final int relIdx = ci - 1;
        hasAnyDeviation = true;
        _addStep(AlignmentOp.insert, gRef, relIdx);
        ci--;
      }
    }

    final int matchStart = ci.clamp(0, endI);
    bool skippedLeadingCons = false;
    for (int i = 0; i < matchStart; i++) {
      if (!PhoneticSymbols.isVowelChar(asrText.codeUnitAt(asrOffset + i))) {
        skippedLeadingCons = true;
        break;
      }
    }

    final audit = _auditStepsForward(
      revSteps: _revSteps,
      asrText: asrText,
      asrOffset: asrOffset,
      matchStart: matchStart,
      fullPhonemes: fullPhonemes,
      refEnd: refEnd,
    );

    bool hasFollowingCons = false;
    for (int i = endI; i < m; i++) {
      if (!PhoneticSymbols.isVowelChar(asrText.codeUnitAt(asrOffset + i))) {
        hasFollowingCons = true;
        break;
      }
    }

    final String? reject = _rejectReason(
      policy: policy,
      strictSkip: strictSkip,
      isFinal: isFinal,
      allowShortVowelSub: allowShortVowelSub,
      refCons: refCons,
      refVowelSlots: refVowelSlots,
      consumedAllAsr: !hasFollowingCons,
      hasAnyDeviation: hasAnyDeviation,
      hasInvalidSub: hasInvalidSub,
      hasVowelSwap: audit.hasVowelSwap,
      delTrailingShortVowel: delTrailingShortVowel,
      nextAsrIsVowel:
          endI < m &&
          PhoneticSymbols.isVowelChar(asrText.codeUnitAt(asrOffset + endI)),
      vowelEdits: audit.vowelEdits,
      vowelSubs: vowelSubs,
      acousticVowelSubs: acousticVowelSubs,
      delFirstCons: delFirstCons,
      skippedLeadingCons: skippedLeadingCons,
      delLastCons: delLastCons,
      repeatedCons: audit.repeatedCons,
      missingCons: missingCons,
      insertedCons: audit.insertedCons,
      swaps: swaps,
      acousticSubs: acousticSubs,
    );
    if (reject != null) return (match: null, rejectReason: reject);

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
        cleanAsr: asrText.substring(asrOffset + matchStart, asrOffset + endI),
        timestamps: List<double>.of(_revTs.reversed),
        trace: trace,
      ),
      rejectReason: null,
    );
  }

  /// Linear left-to-right vowel, Madd, and inserted-consonant audit over
  /// packed reverse backtrack steps (`[op, refIdx, predIdx, ...]`).
  /// Shortening Madd is lenient (`0` edits); omitting a full Madd adds `1` edit.
  static ({
    int vowelEdits,
    bool hasVowelSwap,
    int insertedCons,
    int repeatedCons,
  }) _auditStepsForward({
    required List<int> revSteps,
    required String asrText,
    required int asrOffset,
    required int matchStart,
    required String fullPhonemes,
    required int refEnd,
  }) {
    int vowelEdits = 0;
    bool hasVowelSwap = false;
    int insertedCons = 0;
    int repeatedCons = 0;
    int gapDelMask = 0;
    int gapInsMask = 0;
    int maddCode = 0;
    int maddRefCount = 0;
    int maddMatchCount = 0;

    void closeMadd() {
      if (maddRefCount > 0) {
        if (maddMatchCount == 0) vowelEdits++;
        maddCode = 0;
        maddRefCount = 0;
        maddMatchCount = 0;
      }
    }

    void closeGap() {
      if (gapDelMask != 0 && (gapInsMask & ~gapDelMask) != 0) {
        hasVowelSwap = true;
      }
      gapDelMask = 0;
      gapInsMask = 0;
    }

    for (int k = revSteps.length - 3; k >= 0; k -= 3) {
      final int opIdx = revSteps[k];
      final int rRef = revSteps[k + 1];
      final int predIdx = revSteps[k + 2];
      final int refCode = fullPhonemes.codeUnitAt(rRef);
      final bool refIsVowel = PhoneticSymbols.isVowelChar(refCode);

      if (opIdx == AlignmentOp.insert.index) {
        final int absIdx = asrOffset + predIdx;
        final int insCode = asrText.codeUnitAt(absIdx);
        final int vBit = _vowelBit(insCode);
        if (vBit != 0) {
          gapInsMask |= vBit;
          final bool sameMadd =
              maddCode == insCode ||
              (refIsVowel &&
                  refCode == insCode &&
                  PhoneticSymbols.isMaddLongVowel(fullPhonemes, rRef));
          if (!sameMadd) vowelEdits++;
        } else if (predIdx > matchStart &&
            insCode == asrText.codeUnitAt(absIdx - 1)) {
          repeatedCons++;
        } else {
          insertedCons++;
        }
        continue;
      }

      if (!refIsVowel) {
        closeMadd();
        closeGap();
        continue;
      }

      final bool isMadd = PhoneticSymbols.isMaddLongVowel(fullPhonemes, rRef);
      if (isMadd) {
        if (maddCode != 0 && maddCode != refCode) {
          closeMadd();
          closeGap();
        }
        maddCode = refCode;
        maddRefCount++;
      } else {
        closeMadd();
      }

      if (opIdx == AlignmentOp.delete.index) {
        gapDelMask |= _vowelBit(refCode);
        if (!isMadd && rRef < refEnd - 1) vowelEdits++;
      } else {
        final int asrCode = asrText.codeUnitAt(asrOffset + predIdx);
        if (isMadd && asrCode == refCode) {
          maddMatchCount++;
        } else if (asrCode != refCode) {
          vowelEdits++;
        }
      }
    }

    closeMadd();
    closeGap();
    return (
      vowelEdits: vowelEdits,
      hasVowelSwap: hasVowelSwap,
      insertedCons: insertedCons,
      repeatedCons: repeatedCons,
    );
  }

  static String? _rejectReason({
    required MatchingPolicy policy,
    required bool strictSkip,
    required bool isFinal,
    required bool allowShortVowelSub,
    required int refCons,
    required int refVowelSlots,
    required bool consumedAllAsr,
    required bool hasAnyDeviation,
    required bool hasInvalidSub,
    required bool hasVowelSwap,
    required bool delTrailingShortVowel,
    required bool nextAsrIsVowel,
    required int vowelEdits,
    required int vowelSubs,
    required int acousticVowelSubs,
    required bool delFirstCons,
    required bool skippedLeadingCons,
    required bool delLastCons,
    required int repeatedCons,
    required int missingCons,
    required int insertedCons,
    required int swaps,
    required int acousticSubs,
  }) {
    if (policy.isExactMatch) return hasAnyDeviation ? 'exactMismatch' : null;
    if (hasInvalidSub) return 'invalidSub';
    if (hasVowelSwap) return 'vowelSwap';
    if (delTrailingShortVowel && nextAsrIsVowel) {
      return allowShortVowelSub ? 'preferSubTrailingVowel' : 'vowelSwap';
    }
    final int effectiveMaxVowelEdits = policy.maxVowelEdits == 0
        ? 0
        : max(policy.maxVowelEdits, refVowelSlots - 1);
    if (vowelEdits > effectiveMaxVowelEdits) {
      return 'vowelEdits($vowelEdits>$effectiveMaxVowelEdits)';
    }
    if (refCons <= 0) return null;

    final int maxVowelSubs =
        (allowShortVowelSub || acousticVowelSubs > 0) ? 1 : 0;
    if (vowelSubs > maxVowelSubs) return 'vowelSubs($vowelSubs>$maxVowelSubs)';

    final int minConsForDrop = (policy.maxConsonantEdits >= 1) ? 3 : 4;
    if (delLastCons &&
        ((consumedAllAsr && !isFinal) ||
            !policy.allowEdgeConsonantDeletion ||
            refCons < minConsForDrop)) {
      return 'deletedLastCons';
    }
    if (delFirstCons &&
        (!policy.allowEdgeConsonantDeletion ||
            skippedLeadingCons ||
            refCons < minConsForDrop)) {
      return 'deletedFirstCons';
    }
    if (repeatedCons > policy.maxRepeatedConsonants) {
      return 'repeatedCons($repeatedCons>${policy.maxRepeatedConsonants})';
    }
    if (missingCons > 0 && insertedCons > 0) return 'silentConsReplace';

    final int maxSwaps =
        (!strictSkip && refCons >= 3 && policy.maxConsonantEdits >= 1) ? 1 : 0;
    if (swaps > maxSwaps) return 'consSwaps($swaps>$maxSwaps)';

    final bool canInsCons =
        !strictSkip &&
        policy.allowInsertedConsonant &&
        refCons >= minConsForDrop;
    if (insertedCons > (canInsCons ? 1 : 0)) {
      return 'insertedCons($insertedCons>${canInsCons ? 1 : 0})';
    }
    if (missingCons > (strictSkip || refCons < minConsForDrop ? 0 : 1)) {
      return 'missingCons($missingCons>${strictSkip || refCons < minConsForDrop ? 0 : 1})';
    }

    final int totalConsEdits = acousticSubs + missingCons + insertedCons + swaps;
    if (refCons <= 3 && totalConsEdits + vowelSubs > 1) {
      return 'shortWordMultiEdit';
    }
    final int maxConsEdits = strictSkip
        ? min(policy.maxConsonantEdits, 1)
        : min(policy.maxConsonantEdits, refCons ~/ 2);
    if (totalConsEdits > maxConsEdits) {
      return 'consEdits($totalConsEdits>$maxConsEdits)';
    }
    return null;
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
    bool strictSkip = false,
    bool isFinal = false,
  }) {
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
      fullPhonemes: fullPhonemes,
      refStart: refStart,
      refEnd: refEnd,
      config: config,
      isTajweed: isTajweed,
      asrAcoustics: asrAcoustics,
      strictSkip: strictSkip,
      isFinal: isFinal,
    );

    if (alts.isEmpty) {
      if (primary == null) return null;
      return VariantMatchResult(
        result: primary,
        frontierIsNonCanonicalVariant: false,
        variantForm: null,
        variantClasses: null,
      );
    }

    final int remainingLen = asrText.length - asrOffset;
    final bool canonicalPerfect =
        primary != null && primary.pathCost <= 1e-6 && primary.matchStart == 0;
    if (canonicalPerfect &&
        (primary.tokensConsumed >= remainingLen ||
            !alts.any((a) => _isVowelLedExtension(canonical, a)))) {
      return VariantMatchResult(
        result: primary,
        frontierIsNonCanonicalVariant: false,
        variantForm: null,
        variantClasses: null,
      );
    }

    WordMatchResult? bestRes = primary;
    String bestForm = canonical;
    bool bestIsCanonical = true;
    int bestMatchStart = primary?.matchStart ?? 0;

    for (final alt in alts) {
      if (canonicalPerfect && !_isVowelLedExtension(canonical, alt)) {
        continue;
      }
      final altRes = matcher.matchWord(
        asrText: asrText,
        asrTimestamps: asrTimestamps,
        asrOffset: asrOffset,
        fullPhonemes: alt,
        refStart: 0,
        refEnd: alt.length,
        config: config,
        isTajweed: isTajweed,
        asrAcoustics: asrAcoustics,
        strictSkip: strictSkip,
        isFinal: isFinal,
      );
      if (altRes == null || altRes.tokensConsumed <= 0) continue;

      final double costDiff =
          bestRes == null ? -1.0 : altRes.pathCost - bestRes.pathCost;
      final bool better =
          bestRes == null ||
          costDiff < -0.02 ||
          (costDiff.abs() <= 0.02 &&
              (altRes.matchStart < bestMatchStart ||
                  (altRes.tokensConsumed > bestRes.tokensConsumed &&
                      (!bestIsCanonical ||
                          _isVowelLedExtension(bestForm, alt)))));
      if (better) {
        bestRes = altRes;
        bestForm = alt;
        bestIsCanonical = false;
        bestMatchStart = altRes.matchStart;
      }
    }

    if (bestRes == null) return null;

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

    return VariantMatchResult(
      result: bestRes,
      frontierIsNonCanonicalVariant: frontierIsVariant,
      variantForm: bestIsCanonical ? null : bestForm,
      variantClasses: bestIsCanonical ? null : variantClasses,
    );
  }

  static bool _isVowelLedExtension(String shorter, String longer) =>
      longer.length > shorter.length &&
      longer.startsWith(shorter) &&
      PhoneticSymbols.isVowelChar(longer.codeUnitAt(shorter.length));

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
        lcs[i * stride + j] =
            (variant.codeUnitAt(i) == canonical.codeUnitAt(j))
                ? 1 + lcs[(i + 1) * stride + j + 1]
                : max(lcs[(i + 1) * stride + j], lcs[i * stride + j + 1]);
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
