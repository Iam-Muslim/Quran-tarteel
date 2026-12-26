// lib/src/dictation/word_matcher.dart
import 'dart:math';
import 'dart:typed_data';

import '../config.dart';
import '../core_types.dart';
import '../reference/words_phonemes_loader.dart';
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

typedef _EvalOutcome = ({
  WordMatchResult? match,
  String? rejectReason,
  int skippedCons,
});

/// DP word-level matcher implementing free prefix skip and 3 weighted edit
/// classes (substitute, delete, insert) over consonant and vowel phoneme tokens.
class QuranDictationMatcher {
  static const double _impossibleCost = 1e6;
  // Minimum model 2nd-choice probability to rescue 1 confused consonant in
  // non-strict matching (observed genuine confusions in real logs: 0.21–0.49).
  static const double _consRescueProb = 0.20;
  // From here the model is sure of the letter it wrote.
  static const double _sureProb = 0.90;
  // A letter that was heard but not written, the closest thing to a match.
  static const double _faintCost = 0.5;

  // Backtrack op codes: 0=match/substitute, 1=delete ref, 2=insert asr.
  static const int _btSub = 0;
  static const int _btDel = 1;
  static const int _btIns = 2;

  Float64List _dp = Float64List(2048);
  Uint8List _bt = Uint8List(2048);
  final List<int> _revSteps = [];
  final List<double> _revTs = [];

  String? lastRejectReason;
  bool _isTajweed = false;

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
    TrackerConfig config = const TrackerConfig(),
    bool isTajweed = false,
    bool strictSkip = false,
    bool isFinal = false,
    bool speech = false,
    bool inGap = false,
    List<TokenNeuralAcoustics>? asrAcoustics,
  }) {
    lastRejectReason = null;
    _isTajweed = isTajweed;

    final int m = asrText.length - asrOffset;
    final int n = min(refEnd, fullPhonemes.length) - refStart;
    if (m <= 0 || n <= 0) {
      lastRejectReason = 'emptyInput';
      return null;
    }

    final policy = config.policy;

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
      strictSkip: strictSkip,
    );

    final List<({int endI, double cost})> candidates = [];
    final double maxTotalCost = policy.maxTotalCost;
    for (int i = 1; i <= filledRows; i++) {
      final double cost = _dp[i * stride + n];
      if (cost >= _impossibleCost) continue;
      if (maxTotalCost > 0 && cost > maxTotalCost + 1e-9) continue;
      candidates.add((endI: i, cost: cost));
    }
    // Reuse DP column n-1 to allow dropping a single trailing short vowel
    // (waqf) in strict mode when stopped with no speech following the word.
    int matchN = n;
    if (candidates.isEmpty &&
        policy.maxConsonantEdits == 0 &&
        policy.maxVowelEdits == 0 &&
        (!speech || isFinal) &&
        refCons >= 2 &&
        n >= 2 &&
        PhoneticSymbols.isVowelChar(fullPhonemes.codeUnitAt(refStart + n - 1)) &&
        fullPhonemes.codeUnitAt(refStart + n - 2) !=
            fullPhonemes.codeUnitAt(refStart + n - 1) &&
        _dp[filledRows * stride + n - 1] <= 1e-9) {
      matchN = n - 1;
      candidates.add((endI: filledRows, cost: 0.0));
    }
    if (candidates.isEmpty) {
      lastRejectReason = 'noValidDpPath';
      return null;
    }

    // Prefer lowest cost, then shortest endI so exact cost ties (e.g. deleting
    // a dropped final consonant vs substituting the next word's first
    // consonant) never steal from the coming word.
    candidates.sort((a, b) {
      final double diff = a.cost - b.cost;
      if (diff.abs() > 1e-9) return diff < 0 ? -1 : 1;
      return a.endI.compareTo(b.endI);
    });

    _EvalOutcome evalCandidate(int idx) => _evaluateCandidate(
          endI: candidates[idx].endI,
          cost: candidates[idx].cost,
          stride: stride,
          n: matchN,
          refCons: refCons,
          asrText: asrText,
          asrOffset: asrOffset,
          asrTimestamps: asrTimestamps,
          asrAcoustics: asrAcoustics,
          fullPhonemes: fullPhonemes,
          refStart: refStart,
          policy: policy,
          strictSkip: strictSkip,
          isFinal: isFinal,
          speech: speech,
          inGap: inGap,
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
        // Never fall back to a shorter, worse-cost candidate that drops the
        // consonant the reciter just spoke just to bypass waitingTrailingPhoneme.
        if (bestMatch == null &&
            res.rejectReason == 'waitingTrailingPhoneme') {
          lastRejectReason = res.rejectReason;
          return null;
        }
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

  static double _refTokenProb(
    String fullPhonemes,
    int gRef,
    int wordRefStart,
    int wordRefEnd,
    TokenNeuralAcoustics? acoustics,
  ) =>
      acoustics == null
          ? 0.0
          : acoustics
              .probOf(_refTokenAt(fullPhonemes, gRef, wordRefStart, wordRefEnd))
              .clamp(0.0, 1.0);

  static TokenNeuralAcoustics? _acousticsAt(
    List<TokenNeuralAcoustics>? acoustics,
    int index,
  ) =>
      acoustics != null && index < acoustics.length ? acoustics[index] : null;

  /// Letters heard before the one at [index], but not written. Exact matching
  /// does not use them, and there are none between the halves of a long vowel.
  static Map<String, double> _faintAt(
    List<TokenNeuralAcoustics>? acoustics,
    int index,
    MatchingPolicy policy,
    bool strictSkip,
  ) {
    final next = _acousticsAt(acoustics, index);
    return next == null ||
            strictSkip ||
            policy.maxConsonantEdits == 0 ||
            index > 0 && identical(next, acoustics![index - 1])
        ? const {}
        : next.faintBefore;
  }

  /// Whether the letter at [gRef] is in [faint]. With Tajweed a long vowel is
  /// left out: its hold would hide a Madd read too short.
  bool _isFaint(
    String fullPhonemes,
    int gRef,
    int wordRefStart,
    int wordRefEnd,
    Map<String, double> faint,
  ) {
    if (faint.isEmpty) return false;
    final token = _refTokenAt(fullPhonemes, gRef, wordRefStart, wordRefEnd);
    return (token.length == 1 || !_isTajweed) && faint.containsKey(token);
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
    final double prob =
        _refTokenProb(fullPhonemes, gRef, wordRefStart, wordRefEnd, acoustics);
    return baseCost * (1.0 - prob);
  }

  double _delCost(
    String fullPhonemes,
    int gRef,
    int wordRefStart,
    int wordRefEnd,
    MatchingPolicy policy,
    Map<String, double> faint,
  ) {
    if (_isFaint(fullPhonemes, gRef, wordRefStart, wordRefEnd, faint)) {
      return _faintCost;
    }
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
    String asrText,
    int absIdx,
    int asrOffset,
    MatchingPolicy policy,
  ) {
    final int asrCode = asrText.codeUnitAt(absIdx);
    if (PhoneticSymbols.isVowelChar(asrCode)) {
      if (policy.maxVowelEdits == 0) return _impossibleCost;
      final bool isLongExtension =
          absIdx > asrOffset && asrText.codeUnitAt(absIdx - 1) == asrCode;
      return isLongExtension ? policy.longToShortCost : policy.vowelEditCost;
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
    required bool strictSkip,
  }) {
    final dp = _dp;
    final bt = _bt;
    dp[0] = 0.0;
    bt[0] = _btSub;
    for (int j = 1; j <= n; j++) {
      dp[j] = dp[j - 1] +
          _delCost(
            fullPhonemes,
            refStart + j - 1,
            refStart,
            refStart + n,
            policy,
            _faintAt(asrAcoustics, asrOffset, policy, strictSkip),
          );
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
      final acoustics = _acousticsAt(asrAcoustics, absIdx);
      final faint = _faintAt(asrAcoustics, absIdx + 1, policy, strictSkip);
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
        final double del = dp[row + j - 1] +
            _delCost(fullPhonemes, gRef, refStart, refStart + n, policy, faint);
        final double ins =
            dp[prev + j] + _insCost(asrText, absIdx, asrOffset, policy);

        if (sub <= del && sub <= ins) {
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

  _EvalOutcome _evaluateCandidate({
    required int endI,
    required double cost,
    required int stride,
    required int n,
    required int refCons,
    required String asrText,
    required int asrOffset,
    required List<double> asrTimestamps,
    required List<TokenNeuralAcoustics>? asrAcoustics,
    required String fullPhonemes,
    required int refStart,
    required MatchingPolicy policy,
    required bool strictSkip,
    required bool isFinal,
    bool speech = false,
    required bool inGap,
    required bool keepTrace,
  }) {
    int ci = endI;
    int cj = n;
    _revSteps.clear();
    _revTs.clear();

    int consEdits = 0;
    int consDeleted = 0;
    int rescuedCons = 0;
    int faintCons = 0;
    int faintSteps = 0;
    int vowelEdits = 0;
    bool hasInvalidSub = false;
    bool seenMatchedCons = false;
    bool hasDeletedTrailing = false;
    bool insideMadd = false;
    bool whispered = false;
    bool isSure(int i) =>
        (_acousticsAt(asrAcoustics, i)?.probOf(asrText[i]) ?? 0) >= _sureProb;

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
        final acoustics = _acousticsAt(asrAcoustics, absIdx);
        whispered |= acoustics?.isWhispered ?? false;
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
          hasInvalidSub |= inGap && isSure(absIdx);
          if (!strictSkip &&
              rescuedCons == 0 &&
              _refTokenProb(
                    fullPhonemes,
                    gRef,
                    refStart,
                    refStart + n,
                    acoustics,
                  ) >=
                  _consRescueProb) {
            rescuedCons++;
          }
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
          hasDeletedTrailing = true;
          // Kept once the Madd itself was heard (ci < endI).
          insideMadd = insideMadd && ci < endI ||
              !isVowel &&
                  cj > 2 &&
                  PhoneticSymbols.isVowelChar(
                    fullPhonemes.codeUnitAt(gRef - 1),
                  ) &&
                  fullPhonemes.codeUnitAt(gRef - 1) ==
                      fullPhonemes.codeUnitAt(gRef - 2);
        }
        final bool faint = _isFaint(
          fullPhonemes,
          gRef,
          refStart,
          refStart + n,
          _faintAt(asrAcoustics, asrOffset + ci, policy, strictSkip),
        );
        if (faint) faintSteps++;
        if (!isVowel) {
          consEdits++;
          faint ? faintCons++ : consDeleted++;
          // In a gap, letters may be lost only at the edges of the word.
          hasInvalidSub |= inGap && !faint && seenMatchedCons && cj > 1;
        } else if (!faint) {
          vowelEdits++;
        }
        _addStep(faint ? AlignmentOp.faint : AlignmentOp.delete, gRef, -1);
        cj--;
      } else {
        final int relIdx = ci - 1;
        final int insCode = asrText.codeUnitAt(asrOffset + relIdx);
        if (PhoneticSymbols.isVowelChar(insCode)) {
          vowelEdits++;
        } else {
          consEdits++;
          hasInvalidSub |= isSure(asrOffset + relIdx);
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
    _EvalOutcome reject(String reason) => (
          match: null,
          rejectReason: reason,
          skippedCons: skippedConsCount,
        );

    if (hasInvalidSub) return reject('invalidSub');
    final bool isExact =
        policy.maxConsonantEdits == 0 && policy.maxVowelEdits == 0;
    // Weak letters are no proof of a word unless every letter fits.
    final bool fits = cost <= faintSteps * _faintCost + 1e-9;
    if (whispered && (!fits || isExact)) return reject('whispered');
    if (policy.maxTotalCost > 0 && cost > policy.maxTotalCost + 1e-9) {
      return reject(
        'cost(${cost.toStringAsFixed(2)}>${policy.maxTotalCost.toStringAsFixed(2)})',
      );
    }
    if ((isExact || whispered) &&
        asrOffset + endI < asrText.length &&
        PhoneticSymbols.isVowelChar(asrText.codeUnitAt(asrOffset + endI))) {
      return reject('trailingVowel');
    }
    if (vowelEdits > policy.maxVowelEdits) {
      return reject('vowelEdits($vowelEdits>${policy.maxVowelEdits})');
    }

    if (refCons > 0) {
      // At least one consonant is written, and as many as were only faint.
      if (refCons - consDeleted - faintCons < max(1, faintCons)) {
        return reject('allConsonantsDeleted');
      }
      final bool consumedAllAsr = !PhoneticSymbols.hasConsonant(
        asrText,
        asrOffset + endI,
      );
      // The ending is still to come: its letters are missing, or a repeated
      // letter was taken for the last one. Waqf (no speech) ends the word at
      // once, except in the middle of a Madd. Without Tajweed, the next word is
      // accepted as soon as all its consonants are heard.
      final bool needsEnding =
          keepTrace || strictSkip || consEdits > 0 || skippedConsCount > 0;
      if (consumedAllAsr &&
          !isFinal &&
          needsEnding &&
          (hasDeletedTrailing
              ? speech || insideMadd
              : speech &&
                  cost > 0 &&
                  fullPhonemes.startsWith(
                    asrText.substring(asrOffset + matchStart),
                    refStart,
                  ))) {
        return reject('waitingTrailingPhoneme');
      }

      // Skip-anchor confirmation requires a clean consonant skeleton.
      // For normal matching, cap hard consonant edits (sub + del + ins, minus
      // up to 1 altProb-rescued substitution): 0 for 1–3, 1 for 4–7, 2 for 8+.
      // Letters heard but not written are excused when nothing else is wrong.
      if (strictSkip) {
        if (consEdits > 0) {
          return reject('consEdits($consEdits>0)');
        }
      } else {
        // Far ahead, a word of one or two consonants is found by chance: there,
        // and after any skipped letter in a gap, it has to be exact.
        if (refCons <= 2 &&
            skippedConsCount > (inGap ? 0 : 3) &&
            consEdits + vowelEdits > 0) {
          return reject('shortWordFarAhead');
        }
        final int maxConsEdits = min(policy.maxConsonantEdits, refCons ~/ 4);
        final int hardConsEdits = consEdits - rescuedCons;
        if (!fits && hardConsEdits > maxConsEdits) {
          return reject('consEdits($hardConsEdits>$maxConsEdits)');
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
    );
  }
}

class VariantMatchResult {
  final WordMatchResult result;
  final int variantIndex;
  final String? variantForm;
  final List<int>? variantClasses;
  final List<WordTajweedRule>? variantRules;

  const VariantMatchResult({
    required this.result,
    this.variantIndex = -1,
    required this.variantForm,
    required this.variantClasses,
    required this.variantRules,
  });
}

class VariantWordMatcher {
  static VariantMatchResult? matchWithForms({
    required QuranDictationMatcher matcher,
    required String fullPhonemes,
    required List<List<ComposedWord>>? wordForms,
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
    bool speech = false,
    bool inGap = false,
  }) {
    final List<ComposedWord> alts =
        (wordForms != null && wordIndex < wordForms.length)
            ? wordForms[wordIndex]
            : const <ComposedWord>[];

    WordMatchResult? match(String phonemes, int start, int end) =>
        matcher.matchWord(
          asrText: asrText,
          asrTimestamps: asrTimestamps,
          asrOffset: asrOffset,
          fullPhonemes: phonemes,
          refStart: start,
          refEnd: end,
          config: config,
          isTajweed: isTajweed,
          asrAcoustics: asrAcoustics,
          strictSkip: strictSkip,
          isFinal: isFinal,
          speech: speech,
          inGap: inGap,
        );

    final WordMatchResult? primary = match(fullPhonemes, refStart, refEnd);
    if (primary == null &&
        matcher.lastRejectReason == 'waitingTrailingPhoneme') {
      return null;
    }

    WordMatchResult? bestRes = primary;
    int bestAltIndex = -1;
    ComposedWord? bestAlt;

    for (int i = 0; i < alts.length; i++) {
      final alt = alts[i];
      final altRes = match(alt.phoneme, 0, alt.phoneme.length);
      if (altRes == null || altRes.tokensConsumed <= 0) continue;
      if (bestRes != null &&
          altRes.matchStart == bestRes.matchStart &&
          altRes.tokensConsumed < bestRes.tokensConsumed &&
          !PhoneticSymbols.hasConsonant(
            asrText,
            asrOffset + altRes.tokensConsumed,
            asrOffset + bestRes.tokensConsumed,
          )) {
        continue;
      }

      final bool isTie =
          bestRes != null && (altRes.pathCost - bestRes.pathCost).abs() <= 1e-9;
      final bool isBetterMatchStart = isTie &&
          altRes.matchStart < bestRes.matchStart &&
          altRes.tokensConsumed >= bestRes.tokensConsumed;
      final bool isBetterVowelSuffix = isTie &&
          altRes.matchStart == bestRes.matchStart &&
          altRes.tokensConsumed > bestRes.tokensConsumed &&
          !PhoneticSymbols.hasConsonant(
            asrText,
            asrOffset + bestRes.tokensConsumed,
            asrOffset + altRes.tokensConsumed,
          );
      if (bestRes == null ||
          altRes.pathCost < bestRes.pathCost - 1e-9 ||
          isBetterMatchStart ||
          isBetterVowelSuffix) {
        bestRes = altRes;
        bestAltIndex = i;
        bestAlt = alt;
      }
    }

    if (bestRes == null) return null;

    if (config.policy.maxConsonantEdits == 0 &&
        config.policy.maxVowelEdits == 0 &&
        !isFinal &&
        speech) {
      final int matchEnd = asrOffset + bestRes.tokensConsumed;
      final String primary =
          fullPhonemes.substring(refStart, min(refEnd, fullPhonemes.length));
      final String matched = bestAlt?.phoneme ?? primary;
      final int remLen = asrText.length - matchEnd;
      bool canExtend(String f) =>
          f.length > matched.length + remLen &&
          f.startsWith(matched) &&
          (remLen == 0 ||
              asrText.startsWith(
                f.substring(matched.length, matched.length + remLen),
                matchEnd,
              ));
      if (canExtend(primary) || alts.any((a) => canExtend(a.phoneme))) {
        return null;
      }
    }

    return VariantMatchResult(
      result: bestRes,
      variantIndex: bestAltIndex,
      variantForm: bestAlt?.phoneme,
      variantClasses: bestAlt?.charRuleClasses,
      variantRules: bestAlt?.rules,
    );
  }
}
