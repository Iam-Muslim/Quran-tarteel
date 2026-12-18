// lib/src/dictation/ctc_scorer.dart
// Exact log-space CTC forward scorer & dual-head fused LLR verifier for calibration.json.

import 'dart:math';
import 'dart:typed_data';

import '../calibration.dart';
import '../config.dart';
import '../core_types.dart';

/// Result of Stage-2 calibrated dual-head CTC evaluation for a candidate word.
class CtcWordDecision {
  final double score;
  final SiteErrorClass errorClass;
  final bool rejected;
  final double threshold;
  final int frames;
  final int editCount;

  const CtcWordDecision({
    required this.score,
    required this.errorClass,
    required this.rejected,
    required this.threshold,
    required this.frames,
    required this.editCount,
  });
}

/// Evaluates exact CTC forward log-likelihood ratios fused across `log_probs` and
/// `inter1_log_probs` using parameters from [CalibrationProfile].
class CtcWordScorer {
  final Map<String, int> _vocabLookup = {};
  List<String>? _cachedVocabRef;

  Float64List _cur = Float64List(64);
  Float64List _nxt = Float64List(64);

  void _ensureVocab(List<String> vocabNames) {
    if (identical(_cachedVocabRef, vocabNames)) return;
    _vocabLookup.clear();
    for (int i = 0; i < vocabNames.length; i++) {
      _vocabLookup[vocabNames[i]] = i;
    }
    _cachedVocabRef = vocabNames;
  }

  /// Splits a continuous tj3 phonetic string into exact model tokens, preserving
  /// long vowels (`'aa'`, `'uu'`, `'ii'`) as distinct 2-char tokens without
  /// folding them into short vowels (`'a'`, `'u'`, `'i'`).
  static List<String> tokenizePhonemes(String text) {
    final tokens = <String>[];
    int i = 0;
    while (i < text.length) {
      final int ch = text.codeUnitAt(i);
      if (i + 1 < text.length &&
          PhoneticSymbols.isVowelChar(ch) &&
          text.codeUnitAt(i + 1) == ch) {
        tokens.add(text.substring(i, i + 2));
        i += 2;
      } else {
        tokens.add(text.substring(i, i + 1));
        i++;
      }
    }
    return tokens;
  }

  List<int>? _encodeTokensToIds(List<String> tokens, List<String> vocabNames) {
    if (tokens.isEmpty || vocabNames.isEmpty) return null;
    _ensureVocab(vocabNames);
    final ids = <int>[];
    for (final tok in tokens) {
      final int? id = _vocabLookup[tok];
      if (id == null) return null;
      ids.add(id);
    }
    return ids.isEmpty ? null : ids;
  }

  static bool _isVowelToken(String tok) =>
      tok.isNotEmpty && PhoneticSymbols.isVowelChar(tok.codeUnitAt(0));

  static SiteErrorClass _classifySub(String refTok, String asrTok) {
    final bool refV = _isVowelToken(refTok);
    final bool asrV = _isVowelToken(asrTok);
    if (!refV && !asrV) return SiteErrorClass.consSub;
    if (refV && asrV && refTok.codeUnitAt(0) == asrTok.codeUnitAt(0)) {
      return asrTok.length > refTok.length
          ? SiteErrorClass.shortToLong
          : SiteErrorClass.longToShort;
    }
    return SiteErrorClass.vowelSub;
  }

  /// Builds single-edit alternatives between [refTokens] and [asrTokens],
  /// matching `calibration.json -> word.readout` (each alternative applies
  /// exactly one token-level edit to [refTokens] and drops empty windows).
  static List<({List<String> altTokens, SiteErrorClass errorClass})>
      buildSingleEditAlternatives(
    List<String> refTokens,
    List<String> asrTokens,
  ) {
    final int n = refTokens.length;
    final int m = asrTokens.length;
    if (n == 0 || m == 0) return const [];

    const int impossible = 1 << 20;
    const int opSub = 0;
    const int opDel = 1;
    const int opIns = 2;

    final int stride = m + 1;
    final dp = Int32List((n + 1) * stride);
    final bt = Uint8List((n + 1) * stride);
    for (int i = 1; i <= n; i++) {
      dp[i * stride] = i;
      bt[i * stride] = opDel;
    }
    for (int j = 1; j <= m; j++) {
      dp[j] = j;
      bt[j] = opIns;
    }
    for (int i = 1; i <= n; i++) {
      final String r = refTokens[i - 1];
      final bool rV = _isVowelToken(r);
      for (int j = 1; j <= m; j++) {
        final String a = asrTokens[j - 1];
        final bool aV = _isVowelToken(a);
        final int subCost = (r == a)
            ? 0
            : (rV == aV ? 1 : impossible);
        final int sub = dp[(i - 1) * stride + (j - 1)] + subCost;
        final int del = dp[(i - 1) * stride + j] + 1;
        final int ins = dp[i * stride + (j - 1)] + 1;
        final int idx = i * stride + j;
        if (sub <= del && sub <= ins) {
          dp[idx] = sub;
          bt[idx] = opSub;
        } else if (del <= ins) {
          dp[idx] = del;
          bt[idx] = opDel;
        } else {
          dp[idx] = ins;
          bt[idx] = opIns;
        }
      }
    }

    final edits = <({List<String> altTokens, SiteErrorClass errorClass})>[];
    int i = n;
    int j = m;
    while (i > 0 || j > 0) {
      final int op = (i == 0)
          ? opIns
          : (j == 0 ? opDel : bt[i * stride + j]);
      if (op == opSub) {
        final String r = refTokens[i - 1];
        final String a = asrTokens[j - 1];
        if (r != a) {
          final alt = List<String>.of(refTokens);
          alt[i - 1] = a;
          edits.add((altTokens: alt, errorClass: _classifySub(r, a)));
        }
        i--;
        j--;
      } else if (op == opDel) {
        if (refTokens.length > 1) {
          final String r = refTokens[i - 1];
          final alt = List<String>.of(refTokens)..removeAt(i - 1);
          edits.add((
            altTokens: alt,
            errorClass:
                _isVowelToken(r) ? SiteErrorClass.vowelDel : SiteErrorClass.consDel,
          ));
        }
        i--;
      } else {
        final String a = asrTokens[j - 1];
        final alt = List<String>.of(refTokens)..insert(i, a);
        edits.add((
          altTokens: alt,
          errorClass:
              _isVowelToken(a) ? SiteErrorClass.vowelIns : SiteErrorClass.insertion,
        ));
        j--;
      }
    }
    return edits;
  }

  /// Computes exact CTC forward log-probability `log P(labels | matrix[start..end))`.
  double? forwardLogProb({
    required Float32List matrix,
    required int startFrame,
    required int endFrame,
    required int vocabCount,
    required int blankId,
    required List<int> labels,
  }) {
    final int tLen = endFrame - startFrame;
    if (tLen <= 0 || labels.isEmpty || vocabCount <= 0) return null;
    if (endFrame * vocabCount > matrix.length) return null;

    // Count mandatory blanks between consecutive identical labels.
    int requiredFrames = labels.length;
    for (int i = 1; i < labels.length; i++) {
      if (labels[i] == labels[i - 1]) requiredFrames++;
    }
    if (tLen < requiredFrames) return null;

    final int uLen = labels.length * 2 + 1;
    if (_cur.length < uLen) {
      _cur = Float64List(uLen);
      _nxt = Float64List(uLen);
    }

    const double negInf = double.negativeInfinity;
    for (int u = 0; u < uLen; u++) {
      _cur[u] = negInf;
    }

    final int row0 = startFrame * vocabCount;
    _cur[0] = matrix[row0 + blankId];
    if (uLen > 1) {
      _cur[1] = matrix[row0 + labels[0]];
    }

    for (int t = 1; t < tLen; t++) {
      final int row = (startFrame + t) * vocabCount;
      for (int u = 0; u < uLen; u++) {
        double best = _cur[u];
        if (u > 0) {
          best = _logAddExp(best, _cur[u - 1]);
        }
        final int curTok = (u & 1) == 0 ? blankId : labels[u >> 1];
        if (u >= 2 && curTok != blankId) {
          final int prevTok = ((u - 2) & 1) == 0 ? blankId : labels[(u - 2) >> 1];
          if (curTok != prevTok) {
            best = _logAddExp(best, _cur[u - 2]);
          }
        }
        _nxt[u] = best + matrix[row + curTok];
      }
      final tmp = _cur;
      _cur = _nxt;
      _nxt = tmp;
    }

    final double tail = uLen >= 2
        ? _logAddExp(_cur[uLen - 1], _cur[uLen - 2])
        : _cur[0];
    return tail.isFinite ? tail : null;
  }

  /// Resolves the calibrated Stage-2 LLR rejection threshold (in nats) for a
  /// single-edit [errorClass] under [strictness] without cross-preset fallbacks:
  ///
  /// - `strict`: `0.0` (Bayes tie `P(alt) >= P(ref)`) for any calibrated site
  ///   so no edit passes when the acoustic model favors the edited word over
  ///   the reference; consonant edits are already blocked at Stage 1.
  /// - `general`: `word.presets.strict.tau` (`0.173%` correct-word flag rate on
  ///   12,172 words in 4.0.0 calibration) — avoids false reds while still rejecting
  ///   high-confidence wrong words.
  /// - `beginner`: `null` (Stage-2 disabled for zero acoustic false reds).
  static double? thresholdForEditClass({
    required CalibrationProfile calibration,
    required SiteErrorClass errorClass,
    required MatchingStrictness strictness,
  }) {
    switch (strictness) {
      case MatchingStrictness.strict:
        if (!calibration.sites.containsKey(errorClass)) return null;
        return 0.0;
      case MatchingStrictness.general:
        return calibration.wordTauForStrictness(MatchingStrictness.strict);
      case MatchingStrictness.beginner:
        return null;
    }
  }

  /// Evaluates each enabled single-edit alternative between [refWord] and
  /// [altWord] per `calibration.json -> word.readout`, fusing `log_probs` and
  /// `inter1_log_probs` with each edit class's own weight, and returns the
  /// Stage-2 [CtcWordDecision] checked against per-class calibrated thresholds.
  CtcWordDecision? evaluateWordDecision({
    required AcousticHeadWindow heads,
    required CalibrationProfile calibration,
    required MatchingStrictness strictness,
    required double startSec,
    required double endSec,
    required String refWord,
    required String altWord,
  }) {
    if (strictness == MatchingStrictness.beginner) return null;
    if (heads.frameMs <= 0 || heads.frameCount <= 0 || heads.vocabCount <= 0) {
      return null;
    }
    final refTokens = tokenizePhonemes(refWord);
    final asrTokens = tokenizePhonemes(altWord);
    final alts = buildSingleEditAlternatives(refTokens, asrTokens);
    if (alts.isEmpty) return null;

    final refIds = _encodeTokensToIds(refTokens, heads.vocabNames);
    if (refIds == null) return null;

    final int globalStart = max(
      heads.firstFrame,
      ((startSec * 1000.0) ~/ heads.frameMs) - 1,
    );
    final int globalEnd = min(
      heads.firstFrame + heads.frameCount,
      ((endSec * 1000.0) / heads.frameMs).ceil() + 1,
    );
    final int localStart = globalStart - heads.firstFrame;
    final int localEnd = globalEnd - heads.firstFrame;
    final int frameSpan = localEnd - localStart;
    // Cap degenerate runaway spans so a single corrupt alignment cannot stall
    // CTC forward DP on live audio (minimum 250 frames = 5s at 20ms/frame).
    final int maxFrames = max(250, refTokens.length * 50);
    if (frameSpan <= 0 || frameSpan > maxFrames) return null;

    final double? ctcRef = forwardLogProb(
      matrix: heads.logProbs,
      startFrame: localStart,
      endFrame: localEnd,
      vocabCount: heads.vocabCount,
      blankId: heads.blankId,
      labels: refIds,
    );
    if (ctcRef == null) return null;

    final Float32List? inter1 = heads.inter1LogProbs;
    final bool useInter1 = inter1 != null &&
        inter1.length >= localEnd * heads.vocabCount &&
        calibration.fusionHeads.contains('inter1_log_probs');
    final double? i1Ref = useInter1
        ? forwardLogProb(
            matrix: inter1,
            startFrame: localStart,
            endFrame: localEnd,
            vocabCount: heads.vocabCount,
            blankId: heads.blankId,
            labels: refIds,
          )
        : null;

    CtcWordDecision? best;
    CtcWordDecision? rejectedBest;
    int evaluated = 0;

    for (final alt in alts) {
      final site = calibration.sites[alt.errorClass];
      if (site != null && !site.enabled) continue;

      final altIds = _encodeTokensToIds(alt.altTokens, heads.vocabNames);
      if (altIds == null) continue;

      final double? ctcAlt = forwardLogProb(
        matrix: heads.logProbs,
        startFrame: localStart,
        endFrame: localEnd,
        vocabCount: heads.vocabCount,
        blankId: heads.blankId,
        labels: altIds,
      );
      if (ctcAlt == null) continue;

      evaluated++;
      final double ctcLlr = ctcAlt - ctcRef;
      double fused = ctcLlr;
      if (useInter1 && i1Ref != null) {
        final double? i1Alt = forwardLogProb(
          matrix: inter1,
          startFrame: localStart,
          endFrame: localEnd,
          vocabCount: heads.vocabCount,
          blankId: heads.blankId,
          labels: altIds,
        );
        if (i1Alt != null) {
          final double a =
              calibration.fusionWeightForClass(alt.errorClass.jsonKey);
          fused = a * ctcLlr + (1.0 - a) * (i1Alt - i1Ref);
        }
      }
      final double clipped =
          fused.clamp(calibration.clipMin, calibration.clipMax);
      final double? threshold = thresholdForEditClass(
        calibration: calibration,
        errorClass: alt.errorClass,
        strictness: strictness,
      );
      final bool isRejected = threshold != null && clipped >= threshold;
      final decision = CtcWordDecision(
        score: clipped,
        errorClass: alt.errorClass,
        rejected: isRejected,
        threshold: threshold ?? double.infinity,
        frames: frameSpan,
        editCount: evaluated,
      );
      if (isRejected &&
          (rejectedBest == null ||
              (clipped - threshold) >
                  (rejectedBest.score - rejectedBest.threshold))) {
        rejectedBest = decision;
      }
      if (best == null || clipped > best.score) {
        best = decision;
      }
    }

    final result = rejectedBest ?? best;
    if (result == null) return null;
    if (result.editCount == evaluated) return result;
    return CtcWordDecision(
      score: result.score,
      errorClass: result.errorClass,
      rejected: result.rejected,
      threshold: result.threshold,
      frames: result.frames,
      editCount: evaluated,
    );
  }

  static double _logAddExp(double a, double b) {
    if (a.isNegative && a.isInfinite) return b;
    if (b.isNegative && b.isInfinite) return a;
    final double diff = a - b;
    if (diff > 20.0) return a;
    if (diff < -20.0) return b;
    if (diff >= 0.0) {
      return a + log(1.0 + exp(-diff));
    }
    return b + log(1.0 + exp(diff));
  }
}
