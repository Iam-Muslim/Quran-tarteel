// lib/src/tajweed/tajweed_engine.dart
// Deterministic Tajweed grading and directional CTC blank attribution.

import 'dart:math';

import '../config.dart';
import '../core_types.dart';
import '../reference/words_phonemes_loader.dart';
import 'tajweed_types.dart';

export 'tajweed_types.dart';

typedef PendingQalqalahSite = ({
  List<int> predIndices,
  String refText,
  String predText,
  TajweedRule rule,
  PhonemeSpan refSpan,
});

/// Computes held acoustic duration for Shaddah, Ghunnah, Madd, and plain spans
/// using Layer 15 CTC `log_probs` token boundaries and directional blank attribution.
class SpanDurationCalculator {
  static const double minBlankGapSeconds = 0.040;
  static const double defaultMaxGapSeconds = 1.25;
  static const double longMaddMaxGapSeconds = 2.50;

  static double? measure({
    required PhoneticSpan span,
    PhoneticSpan? prevSpan,
    PhoneticSpan? nextSpan,
    required Set<int> touchedTokens,
    required int wordRefEnd,
    required List<double>? tokenDurations,
    required List<double>? tokenStarts,
    required List<double>? tokenEnds,
    required List<double> trackingTimestamps,
    RecitationSpeed speed = RecitationSpeed.normal,
    double? nextTokenStart,
  }) {
    if (tokenDurations == null) return null;
    if (touchedTokens.isEmpty) return 0.0;

    if (span.isPlainLetter) {
      final int lastT = touchedTokens.reduce(max);
      final bool isWordEnd = span.refEnd == wordRefEnd;
      final bool nextIsPlain = !isWordEnd && (nextSpan?.isPlainLetter ?? false);
      double maxTokenDur = 0.0;
      for (final t in touchedTokens) {
        if (t < 0 || t >= tokenDurations.length) continue;
        double d = tokenDurations[t];
        if (t < lastT || nextIsPlain) {
          final gap = _continuationGap(
            lastT: t,
            tokenStarts: tokenStarts,
            tokenEnds: tokenEnds,
            trackingTimestamps: trackingTimestamps,
            maxGap: defaultMaxGapSeconds,
          );
          if (gap != null) d += gap;
        }
        if (d > maxTokenDur) maxTokenDur = d;
      }
      return maxTokenDur;
    }

    double baseDuration = 0.0;
    for (final t in touchedTokens) {
      if (t >= 0 && t < tokenDurations.length) {
        baseDuration += tokenDurations[t];
      }
    }

    if (!span.isHeldDurationRule || span.rule == null) {
      return baseDuration;
    }

    final int firstT = touchedTokens.reduce(min);
    final int lastT = touchedTokens.reduce(max);
    final bool isWordEnd = span.refEnd == wordRefEnd;

    if (span.isMadd) {
      final int ruleId = span.rule!.ruleId;
      final bool is6HarakatCapable =
          ruleId == 4 ||
          ruleId == 5 ||
          ruleId == 6 ||
          ruleId == 7;
      final double maxGap = is6HarakatCapable
          ? longMaddMaxGapSeconds
          : defaultMaxGapSeconds;

      final double? rawAfter = _continuationGap(
        lastT: lastT,
        tokenStarts: tokenStarts,
        tokenEnds: tokenEnds,
        trackingTimestamps: trackingTimestamps,
        maxGap: maxGap,
        nullOnPause: isWordEnd,
        nextTokenStart: isWordEnd ? nextTokenStart : null,
      );
      if (rawAfter == null) return null;
      return baseDuration +
          _shareGap(
            rawGap: rawAfter,
            leftSpan: span,
            rightSpan: nextSpan,
            takeLeft: true,
            speed: speed,
          );
    }

    final double rawBefore = _closureGap(
      firstT: firstT,
      tokenStarts: tokenStarts,
      tokenEnds: tokenEnds,
    );
    final double? rawAfter = _continuationGap(
      lastT: lastT,
      tokenStarts: tokenStarts,
      tokenEnds: tokenEnds,
      trackingTimestamps: trackingTimestamps,
      maxGap: defaultMaxGapSeconds,
      nullOnPause: isWordEnd,
      nextTokenStart: isWordEnd ? nextTokenStart : null,
    );
    if (rawAfter == null) return null;

    final double beforeShare = _shareGap(
      rawGap: rawBefore,
      leftSpan: prevSpan,
      rightSpan: span,
      takeLeft: false,
      speed: speed,
    );
    final double afterShare = _shareGap(
      rawGap: rawAfter,
      leftSpan: span,
      rightSpan: nextSpan,
      takeLeft: true,
      speed: speed,
    );
    return baseDuration + min(defaultMaxGapSeconds, beforeShare + afterShare);
  }

  static double _shareGap({
    required double rawGap,
    required PhoneticSpan? leftSpan,
    required PhoneticSpan? rightSpan,
    required bool takeLeft,
    required RecitationSpeed speed,
  }) {
    final bool eligible = takeLeft
        ? (rightSpan != null && (rightSpan.isShaddah || rightSpan.isGhunnah))
        : (leftSpan != null && leftSpan.isHeldDurationRule);
    if (rawGap <= 0.0 ||
        !eligible ||
        leftSpan?.rule == null ||
        rightSpan?.rule == null) {
      return rawGap;
    }
    final double leftT = leftSpan!.rule!.getRequiredDuration(speed);
    final double rightT = rightSpan!.rule!.getRequiredDuration(speed);
    final double total = leftT + rightT;
    return total > 0.0 ? rawGap * ((takeLeft ? leftT : rightT) / total) : rawGap;
  }

  static double _closureGap({
    required int firstT,
    required List<double>? tokenStarts,
    required List<double>? tokenEnds,
  }) {
    if (firstT <= 0 ||
        tokenStarts == null ||
        tokenEnds == null ||
        firstT >= tokenStarts.length ||
        (firstT - 1) >= tokenEnds.length) {
      return 0.0;
    }
    final double gap = tokenStarts[firstT] - tokenEnds[firstT - 1];
    return (gap >= minBlankGapSeconds && gap < defaultMaxGapSeconds)
        ? gap
        : 0.0;
  }

  static double? _continuationGap({
    required int lastT,
    required List<double>? tokenStarts,
    required List<double>? tokenEnds,
    required List<double> trackingTimestamps,
    double maxGap = defaultMaxGapSeconds,
    bool nullOnPause = false,
    double? nextTokenStart,
  }) {
    if (lastT < 0 || tokenEnds == null || lastT >= tokenEnds.length) {
      return 0.0;
    }
    double gap = 0.0;
    if (tokenStarts != null && (lastT + 1) < tokenStarts.length) {
      gap = tokenStarts[lastT + 1] - tokenEnds[lastT];
    } else if (nextTokenStart != null) {
      gap = nextTokenStart - tokenEnds[lastT];
    } else {
      if (trackingTimestamps.isNotEmpty) {
        gap = trackingTimestamps.last - tokenEnds[lastT];
      }
      // At a live word-end frontier with no following token or post-token gap
      // yet, the trailing blank hold cannot be measured reliably; skip duration
      // grading rather than delaying commit until the next word arrives.
      if (nullOnPause && gap < minBlankGapSeconds) {
        return null;
      }
    }
    if (gap >= maxGap && nullOnPause) {
      return null;
    }
    return (gap >= minBlankGapSeconds && gap < maxGap) ? gap : 0.0;
  }
}

class TajweedEngine {
  final TajweedConfig config;
  final RecitationSpeed recitationSpeed;
  final void Function(String message)? onDebugLog;

  const TajweedEngine({
    this.config = const TajweedConfig(),
    this.recitationSpeed = RecitationSpeed.normal,
    this.onDebugLog,
  });

  List<PhoneticSpan> buildWordSpans({
    required String fullPhonemes,
    required int wordRefStart,
    required int wordRefEnd,
    required List<WordTajweedRule> expectedWordRules,
    List<int>? charRuleClasses,
  }) {
    final List<PhoneticSpan> spans = [];
    int cursor = wordRefStart;

    while (cursor < wordRefEnd) {
      final int cls =
          (charRuleClasses != null && cursor < charRuleClasses.length)
          ? charRuleClasses[cursor]
          : 0;

      if (cls > 0) {
        int end = cursor;
        while (end < wordRefEnd &&
            end < charRuleClasses!.length &&
            charRuleClasses[end] == cls) {
          end++;
        }
        final String refText = fullPhonemes.substring(cursor, end);
        if (cls - 1 >= expectedWordRules.length) {
          throw StateError(
            'charRuleClass $cls exceeds expectedWordRules length '
            '(${expectedWordRules.length})',
          );
        }
        final WordTajweedRule wordRule = expectedWordRules[cls - 1];
        final TajweedRule rule =
            TajweedRuleFactory.instantiate(wordRule, recitationSpeed);
        final int ruleId = wordRule.ruleId;

        final bool rawQalqalah = ruleId == 8 || wordRule.hasQalqalah;
        final bool suppressedByWaslVowel =
            rawQalqalah &&
            end < wordRefEnd &&
            end < fullPhonemes.length &&
            PhoneticSymbols.isVowelChar(fullPhonemes.codeUnitAt(end));

        final bool isActiveQalqalah = rawQalqalah && !suppressedByWaslVowel;
        spans.add(
          PhoneticSpan(
            refStart: cursor,
            refEnd: end,
            refText: refText,
            baseChar: refText.isNotEmpty ? refText[0] : '',
            ruleType: rule.ruleType,
            rule: rule,
            isQalqalah: isActiveQalqalah,
            qalqalahLevel: isActiveQalqalah ? wordRule.qalqalahExpected : 0,
          ),
        );
        cursor = end;
        continue;
      }

      final String ch = fullPhonemes[cursor];
      int end = cursor + 1;
      while (end < wordRefEnd &&
          (charRuleClasses == null ||
              end >= charRuleClasses.length ||
              charRuleClasses[end] == 0) &&
          PhoneticSymbols.isVowelChar(fullPhonemes.codeUnitAt(end))) {
        end++;
      }

      spans.add(
        PhoneticSpan(
          refStart: cursor,
          refEnd: end,
          refText: fullPhonemes.substring(cursor, end),
          baseChar: ch,
          ruleType: TajweedRuleType.plainLetter,
          rule: const PlainLetterRule(),
        ),
      );
      cursor = end;
    }

    return spans;
  }

  ({int wordRefStart, int wordRefEnd, List<PhoneticSpan> spans})?
      _resolveWordSpans(
    int wordId,
    String fullPhonemes,
    List<int> wordBoundaries,
    List<WordTajweedRule> expectedWordRules,
    List<int>? charRuleClasses,
    String? variantForm,
    List<int>? variantClasses,
  ) {
    final String refText = variantForm ?? fullPhonemes;
    final int wordRefStart = variantForm != null
        ? 0
        : (wordId < wordBoundaries.length
              ? wordBoundaries[wordId]
              : refText.length);
    final int wordRefEnd = variantForm != null
        ? variantForm.length
        : (wordId + 1 < wordBoundaries.length
              ? wordBoundaries[wordId + 1]
              : refText.length);
    if (wordRefStart >= refText.length) return null;
    return (
      wordRefStart: wordRefStart,
      wordRefEnd: wordRefEnd,
      spans: buildWordSpans(
        fullPhonemes: refText,
        wordRefStart: wordRefStart,
        wordRefEnd: wordRefEnd,
        expectedWordRules: expectedWordRules,
        charRuleClasses: variantForm != null ? variantClasses : charRuleClasses,
      ),
    );
  }

  List<ReciterError>? evaluateWord({
    required int wordId,
    required List<PhonemeGroupAlignment> trace,
    required String fullPhonemes,
    required List<int> wordBoundaries,
    required String currentAsrText,
    required List<double> trackingTimestamps,
    List<TokenNeuralAcoustics>? trackingAcoustics,
    List<int>? charTokenIndices,
    List<double>? tokenDurations,
    List<double>? tokenStarts,
    List<double>? tokenEnds,
    required int tokensConsumed,
    List<WordTajweedRule> expectedWordRules = const [],
    List<int>? charRuleClasses,
    String? variantForm,
    List<int>? variantClasses,
    int variantIndex = -1,
    List<PendingQalqalahSite>? pendingQalqalahOut,
  }) {
    if (!config.isAnyCheckEnabled || trace.isEmpty) return null;
    double? nextTokenStart;
    if (charTokenIndices != null &&
        tokenStarts != null &&
        tokensConsumed < charTokenIndices.length) {
      final int nextTokIdx = charTokenIndices[tokensConsumed];
      if (nextTokIdx >= 0 && nextTokIdx < tokenStarts.length) {
        nextTokenStart = tokenStarts[nextTokIdx];
      }
    }
    final resolved = _resolveWordSpans(
      wordId,
      fullPhonemes,
      wordBoundaries,
      expectedWordRules,
      charRuleClasses,
      variantForm,
      variantClasses,
    );
    if (resolved == null) return null;
    final int wordRefStart = resolved.wordRefStart;
    final int wordRefEnd = resolved.wordRefEnd;
    final spans = resolved.spans;

    final List<ReciterError> wordErrors = [];
    final List<String>? traceParts = onDebugLog != null ? [] : null;
    for (int sIdx = 0; sIdx < spans.length; sIdx++) {
      final span = spans[sIdx];
      final PhoneticSpan? prevSpan = sIdx > 0 ? spans[sIdx - 1] : null;
      final PhoneticSpan? nextSpan = sIdx + 1 < spans.length
          ? spans[sIdx + 1]
          : null;
      final spanAlignments = trace
          .where((a) => a.refIdx >= span.refStart && a.refIdx < span.refEnd)
          .toList();
      if (spanAlignments.isEmpty) continue;

      final asr = _aggregateSpanAsr(
        spanAlignments: spanAlignments,
        currentAsrText: currentAsrText,
        trackingAcoustics: trackingAcoustics,
        charTokenIndices: charTokenIndices,
      );

      final double? spanDuration = SpanDurationCalculator.measure(
        span: span,
        prevSpan: prevSpan,
        nextSpan: nextSpan,
        touchedTokens: asr.touchedTokens,
        wordRefEnd: wordRefEnd,
        tokenDurations: tokenDurations,
        tokenStarts: tokenStarts,
        tokenEnds: tokenEnds,
        trackingTimestamps: trackingTimestamps,
        speed: recitationSpeed,
        nextTokenStart: nextTokenStart,
      );

      bool qalqalahPending = false;
      final PhonemeSpan refSpan = (
        variantIndex: variantIndex,
        start: span.refStart - wordRefStart,
        end: span.refEnd - wordRefStart,
      );
      wordErrors.addAll(
        evaluateSpan(
          span: span,
          predText: asr.predText,
          spanDuration: spanDuration,
          spanAcoustics: asr.acoustics,
          wordRefEnd: wordRefEnd,
          refSpan: refSpan,
          traceOut: traceParts,
          onPendingQalqalah:
              (pendingQalqalahOut != null && asr.alignedConsIndices.isNotEmpty)
                  ? () => qalqalahPending = true
                  : null,
        ),
      );
      if (qalqalahPending && pendingQalqalahOut != null) {
        pendingQalqalahOut.add((
          predIndices: asr.alignedConsIndices,
          refText: span.refText,
          predText: asr.predText,
          rule: span.rule is QalqalahRule
              ? span.rule!
              : QalqalahRule(span.qalqalahLevel),
          refSpan: refSpan,
        ));
      }
    }

    if (traceParts != null && traceParts.isNotEmpty) {
      onDebugLog!('w$wordId ${traceParts.join(' | ')}');
    }

    return wordErrors.isEmpty
        ? null
        : (wordErrors..sort((a, b) => a.priority.compareTo(b.priority)));
  }

  List<ReciterError> evaluateSpan({
    required PhoneticSpan span,
    required String predText,
    required double? spanDuration,
    TokenNeuralAcoustics spanAcoustics = const TokenNeuralAcoustics(),
    required int wordRefEnd,
    PhonemeSpan? refSpan,
    List<String>? traceOut,
    void Function()? onPendingQalqalah,
  }) {
    if (!config.isAnyCheckEnabled) return const [];
    final List<ReciterError> errors = [];
    final List<String>? checks =
        (traceOut != null || onDebugLog != null) ? [] : null;
    void flushTrace() {
      if (checks == null || checks.isEmpty) return;
      final entry = '"${span.refText}"->"$predText" ${checks.join(',')}';
      if (traceOut != null) {
        traceOut.add(entry);
      } else {
        onDebugLog!(entry);
      }
    }

    final bool isVowelOnlySpan =
        span.baseChar.isNotEmpty &&
        PhoneticSymbols.isVowelChar(span.baseChar.codeUnitAt(0)) &&
        !span.isTajweedSite;

    // 1. Letter presence / swap (if missing or swapped, return early).
    if (!isVowelOnlySpan && span.refText.isNotEmpty) {
      final String refCons = _uniqueConsonants(span.refText);
      final String predCons = _uniqueConsonants(predText);
      final bool soundMissing =
          predText.isEmpty || (refCons.isNotEmpty && predCons.isEmpty);
      if (soundMissing) {
        final bool ruleEnabled =
            (span.isMadd && config.checkMadd) ||
            (span.isGhunnah && config.checkGhunnah) ||
            (span.isShaddah && config.checkShaddah) ||
            (span.isQalqalah && config.checkQalqalah);
        if (span.isTajweedSite && ruleEnabled) {
          final rule = (span.isQalqalah && !config.checkShaddah)
              ? QalqalahRule(span.qalqalahLevel)
              : span.rule!;
          checks?.add('${rule.ruleType.name}:del');
          errors.add(
            ReciterError(
              errorType: ErrorCategory.tajweed,
              speechErrorType: SpeechErrorType.delete,
              durationStatus: TajweedDurationStatus.underheld,
              expectedPh: span.refText,
              predictedPh: predText,
              expectedRule: rule,
              expectedDuration: rule.getRequiredDuration(recitationSpeed),
              actualDuration: 0.0,
              refSpan: refSpan,
            ),
          );
        } else if (config.checkLetterSwap && refCons.isNotEmpty) {
          checks?.add('letter:del');
          errors.add(
            ReciterError(
              errorType: ErrorCategory.normal,
              speechErrorType: SpeechErrorType.delete,
              expectedPh: span.refText,
              predictedPh: predText,
              refSpan: refSpan,
            ),
          );
        } else {
          checks?.add('letter:missing');
        }
        flushTrace();
        return errors;
      }

      if (config.checkLetterSwap && refCons.isNotEmpty) {
        final int compareLen = min(refCons.length, predCons.length);
        bool replaced = false;
        for (int i = 0; i < compareLen; i++) {
          if (refCons.codeUnitAt(i) != predCons.codeUnitAt(i)) {
            checks?.add('letter:swap');
            errors.add(
              ReciterError(
                errorType: ErrorCategory.normal,
                speechErrorType: SpeechErrorType.replace,
                expectedPh: span.refText,
                predictedPh: predText,
                refSpan: refSpan,
              ),
            );
            replaced = true;
            break;
          }
        }
        if (!replaced && predCons.length != refCons.length) {
          final isDel = predCons.length < refCons.length;
          checks?.add('letter:${isDel ? 'del' : 'ins'}');
          errors.add(
            ReciterError(
              errorType: ErrorCategory.normal,
              speechErrorType: isDel
                  ? SpeechErrorType.delete
                  : SpeechErrorType.insert,
              expectedPh: span.refText,
              predictedPh: predText,
              refSpan: refSpan,
            ),
          );
        }
        if (errors.isNotEmpty) {
          flushTrace();
          return errors;
        }
      }
    }

    // 2. Duration check (Madd, Ghunnah, Shaddah, plain letters).
    final bool checkDuration =
        (span.isMadd && config.checkMadd) ||
        (span.isGhunnah && config.checkGhunnah) ||
        (span.isShaddah && config.checkShaddah) ||
        (span.isPlainLetter && config.checkPlainLetters);
    if (checkDuration && span.rule != null) {
      final rule = span.rule!;
      if (spanDuration == null) {
        if (!span.isPlainLetter) checks?.add('${rule.ruleType.name}:noDur');
      } else {
        final double req = rule.getRequiredDuration(recitationSpeed);
        final status = rule.checkDurationStatus(spanDuration, recitationSpeed);
        if (!span.isPlainLetter || status != TajweedDurationStatus.valid) {
          checks?.add(
            '${rule.ruleType.name}:${spanDuration.toStringAsFixed(2)}/${req.toStringAsFixed(2)}:'
            '${status == TajweedDurationStatus.valid ? 'ok' : status.name}',
          );
        }
        if (status == TajweedDurationStatus.underheld ||
            status == TajweedDurationStatus.overheld) {
          errors.add(
            ReciterError(
              errorType: ErrorCategory.tajweed,
              speechErrorType: SpeechErrorType.replace,
              durationStatus: status,
              expectedPh: span.refText,
              predictedPh: predText,
              expectedRule: rule,
              expectedDuration: req,
              actualDuration: spanDuration,
              refSpan: refSpan,
            ),
          );
        }
      }
    }

    // 3. Qalqalah neural score check (independent of duration).
    if (!span.isMadd && span.isQalqalah && config.checkQalqalah) {
      final TajweedRule rule = span.rule is QalqalahRule
          ? span.rule!
          : QalqalahRule(span.qalqalahLevel);
      final double? effectiveTau = config.qalqalahTau;
      if (effectiveTau == null) {
        throw const QuranTarteelException(
          QuranTarteelErrorCode.missingCalibrationThreshold,
          'TajweedConfig.qalqalahTau is required when checkQalqalah is enabled',
        );
      }
      final double? score = spanAcoustics.qalqalahScore;
      if (score == null ||
          !spanAcoustics.isQalqalahComplete ||
          spanAcoustics.hasQalqalahGap) {
        if (!spanAcoustics.hasQalqalahGap) onPendingQalqalah?.call();
        checks?.add(
          'q:abstain(c=${spanAcoustics.isQalqalahComplete},g=${spanAcoustics.hasQalqalahGap})',
        );
      } else if (score < effectiveTau) {
        checks?.add(
          'q:${score.toStringAsFixed(3)}/${effectiveTau.toStringAsFixed(3)}:fail',
        );
        errors.add(
          ReciterError(
            errorType: ErrorCategory.tajweed,
            speechErrorType: SpeechErrorType.replace,
            durationStatus: TajweedDurationStatus.underheld,
            expectedPh: span.refText,
            predictedPh: predText,
            expectedRule: rule,
            refSpan: refSpan,
          ),
        );
      } else {
        checks?.add(
          'q:${score.toStringAsFixed(3)}/${effectiveTau.toStringAsFixed(3)}:ok',
        );
      }
    }

    // 4. Vowel / tashkeel check (ignoring terminal vowel drop at word end,
    // and length-only differences on Madd spans handled by step 2).
    if (config.checkTashkeel) {
      final String refVowels = _extractVowels(span.refText);
      final String predVowels = _extractVowels(predText);
      final bool isTerminalDrop =
          span.refEnd == wordRefEnd && predVowels.isEmpty;
      final bool sameMaddVowelOnly =
          span.isMadd &&
          refVowels.isNotEmpty &&
          predVowels.isNotEmpty &&
          refVowels.codeUnits.every((c) => c == refVowels.codeUnitAt(0)) &&
          predVowels.codeUnits.every((c) => c == refVowels.codeUnitAt(0));
      if ((refVowels.isNotEmpty || predVowels.isNotEmpty) &&
          refVowels != predVowels) {
        if (isTerminalDrop) {
          checks?.add('v:skip(terminalDrop:$refVowels)');
        } else if (sameMaddVowelOnly) {
          checks?.add('v:skip(maddOnly:$refVowels->$predVowels)');
        } else {
          checks?.add(
            'v:${predVowels.isEmpty ? 'del' : 'swap'}($refVowels->$predVowels)',
          );
          errors.add(
            ReciterError(
              errorType: ErrorCategory.tashkeel,
              speechErrorType: predVowels.isEmpty
                  ? SpeechErrorType.delete
                  : SpeechErrorType.replace,
              expectedPh: span.refText,
              predictedPh: predText,
              refSpan: refSpan,
            ),
          );
        }
      }
    }

    flushTrace();
    return errors;
  }

  static String _uniqueConsonants(String text) {
    final sb = StringBuffer();
    int lastCode = -1;
    for (int i = 0; i < text.length; i++) {
      final int code = text.codeUnitAt(i);
      if (PhoneticSymbols.isVowelChar(code)) {
        lastCode = -1;
        continue;
      }
      if (code == lastCode) continue;
      sb.writeCharCode(code);
      lastCode = code;
    }
    return sb.toString();
  }

  static String _extractVowels(String text) {
    final sb = StringBuffer();
    for (int i = 0; i < text.length; i++) {
      final int code = text.codeUnitAt(i);
      if (!PhoneticSymbols.isVowelChar(code)) continue;
      sb.writeCharCode(code);
    }
    return sb.toString();
  }

  static _AggregatedSpan _aggregateSpanAsr({
    required List<PhonemeGroupAlignment> spanAlignments,
    required String currentAsrText,
    required List<TokenNeuralAcoustics>? trackingAcoustics,
    required List<int>? charTokenIndices,
  }) {
    final predBuf = StringBuffer();
    final usedPredIndices = <int>{};
    final touchedTokens = <int>{};
    final alignedConsIndices = <int>[];
    double? maxQalqalah;
    bool qalqalahComplete = false;
    bool qalqalahGap = false;

    for (final a in spanAlignments) {
      final int predIdx = a.predIdx;
      if (predIdx < 0 || predIdx >= currentAsrText.length) continue;

      final int code = currentAsrText.codeUnitAt(predIdx);
      predBuf.writeCharCode(code);
      if (a.opType == AlignmentOp.insert) continue;
      if (usedPredIndices.add(predIdx)) {
        if (charTokenIndices != null && predIdx < charTokenIndices.length) {
          touchedTokens.add(charTokenIndices[predIdx]);
        }
        if (trackingAcoustics != null &&
            predIdx < trackingAcoustics.length &&
            !PhoneticSymbols.isVowelChar(code)) {
          alignedConsIndices.add(predIdx);
          final ac = trackingAcoustics[predIdx];
          if (ac.hasQalqalahGap) {
            qalqalahGap = true;
          }
          if (ac.isQalqalahComplete && ac.qalqalahScore != null) {
            qalqalahComplete = true;
            if (maxQalqalah == null || ac.qalqalahScore! > maxQalqalah) {
              maxQalqalah = ac.qalqalahScore;
            }
          }
        }
      }
    }

    return _AggregatedSpan(
      predText: predBuf.toString(),
      touchedTokens: touchedTokens,
      alignedConsIndices: alignedConsIndices,
      acoustics: (usedPredIndices.isNotEmpty)
          ? TokenNeuralAcoustics(
              qalqalahScore: qalqalahGap ? null : maxQalqalah,
              isQalqalahComplete: !qalqalahGap && qalqalahComplete,
              hasQalqalahGap: qalqalahGap,
            )
          : const TokenNeuralAcoustics(),
    );
  }
}

class _AggregatedSpan {
  final String predText;
  final Set<int> touchedTokens;
  final List<int> alignedConsIndices;
  final TokenNeuralAcoustics acoustics;

  const _AggregatedSpan({
    required this.predText,
    required this.touchedTokens,
    required this.alignedConsIndices,
    required this.acoustics,
  });
}
