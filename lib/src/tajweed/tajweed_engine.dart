// lib/src/tajweed/tajweed_engine.dart
// Deterministic Tajweed grading and hold measuring.

import 'dart:math';

import '../config.dart';
import '../core_types.dart';
import '../reference/words_phonemes_loader.dart';
import 'tajweed_types.dart';

export 'tajweed_types.dart';

/// Measures how long a sound was held: the model writes a letter as a short
/// spike, and the gap up to the next spike is the rest of its sound.
class SpanDurationCalculator {
  /// Returns `null` when the hold cannot be known: no letter was heard after it
  /// yet, or none before a held consonant that opens the take (its length comes
  /// from the word before), or it lasts past its rule's limit where the reciter
  /// may have stopped ([stopsAfter]: tokens followed by a silence or by the end
  /// of an ayah).
  static double? measure({
    required PhoneticSpan span,
    PhoneticSpan? prevSpan,
    PhoneticSpan? nextSpan,
    required Set<int> touchedTokens,
    required int lastWordToken,
    required List<double> tokenStarts,
    required List<double> tokenEnds,
    RecitationSpeed speed = RecitationSpeed.normal,
    Set<int> stopsAfter = const {},
  }) {
    if (touchedTokens.isEmpty) return 0.0;
    final int firstT = touchedTokens.reduce(min);
    final int lastT = touchedTokens.reduce(max);
    if (firstT < 0 || lastT >= tokenEnds.length) return null;

    double spike(int t) => tokenEnds[t] - tokenStarts[t];
    double? gapAfter(int t) => t < 0 || t + 1 >= tokenStarts.length
        ? null
        : max(0.0, tokenStarts[t + 1] - tokenEnds[t]);

    if (span.isPlainLetter) {
      // The gap before a vowelless letter holds that letter, not the vowel.
      final bool ownsGap = lastT < lastWordToken &&
          nextSpan != null &&
          nextSpan.isPlainLetter &&
          nextSpan.refText.length > 1;
      return touchedTokens
          .map((t) =>
              spike(t) + (t < lastT || ownsGap ? gapAfter(t) ?? 0.0 : 0.0))
          .reduce(max);
    }

    final double spikes =
        touchedTokens.fold(0.0, (sum, t) => sum + spike(t));
    if (!span.isHeldDurationRule) return spikes;

    // A long vowel's spike opens its hold; a held consonant's sits inside it.
    final bool opensHold =
        PhoneticSymbols.isVowelChar(span.baseChar.codeUnitAt(0));
    final double? before = opensHold ? 0.0 : gapAfter(firstT - 1);
    final double? after = gapAfter(lastT);
    if (before == null || after == null) return null;
    final double held = spikes +
        _shareGap(before, prevSpan, span, speed, takeLeft: false) +
        _shareGap(after, span, nextSpan, speed, takeLeft: true);
    final bool crossesWord =
        lastT >= lastWordToken || (!opensHold && prevSpan == null);
    final bool mayBeStop = crossesWord &&
        (stopsAfter.contains(lastT) || stopsAfter.contains(firstT - 1));
    return mayBeStop && held > span.rule!.getThreshold(speed).maxSeconds
        ? null
        : held;
  }

  /// Splits the gap between two held sounds by their target lengths; what is
  /// left over once the second has its own belongs to the first.
  static double _shareGap(
    double gap,
    PhoneticSpan? left,
    PhoneticSpan? right,
    RecitationSpeed speed, {
    required bool takeLeft,
  }) {
    final bool shared = left != null &&
        right != null &&
        left.isHeldDurationRule &&
        (right.isShaddah || right.isGhunnah);
    if (!shared) return gap;
    final double leftT = left.rule!.getRequiredDuration(speed);
    final double rightT = right.rule!.getRequiredDuration(speed);
    final double rightGap = min(rightT, gap * rightT / (leftT + rightT));
    return takeLeft ? gap - rightGap : rightGap;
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

  /// Grades one word. `undecided` is true while a check needs sound that was not
  /// heard yet: the letter after a held one, or the rest of a qalqalah burst.
  ({List<ReciterError>? errors, bool undecided}) evaluateWord({
    required int wordId,
    required List<PhonemeGroupAlignment> trace,
    required String fullPhonemes,
    required List<int> wordBoundaries,
    required String currentAsrText,
    List<TokenNeuralAcoustics> trackingAcoustics = const [],
    List<int> charTokenIndices = const [],
    List<double> tokenStarts = const [],
    List<double> tokenEnds = const [],
    required int tokensConsumed,
    List<WordTajweedRule> expectedWordRules = const [],
    List<int>? charRuleClasses,
    String? variantForm,
    List<int>? variantClasses,
    int variantIndex = -1,
    Set<int> silentAfter = const {},
    bool endsAyah = false,
  }) {
    if (!config.isAnyCheckEnabled || trace.isEmpty) {
      return (errors: null, undecided: false);
    }
    final int lastWordToken =
        tokensConsumed > 0 && tokensConsumed <= charTokenIndices.length
            ? charTokenIndices[tokensConsumed - 1]
            : -1;
    final resolved = _resolveWordSpans(
      wordId,
      fullPhonemes,
      wordBoundaries,
      expectedWordRules,
      charRuleClasses,
      variantForm,
      variantClasses,
    );
    if (resolved == null) return (errors: null, undecided: false);
    final int wordRefStart = resolved.wordRefStart;
    final int wordRefEnd = resolved.wordRefEnd;
    final spans = resolved.spans;
    final stopsAfter = {...silentAfter, if (endsAyah) lastWordToken};

    final List<ReciterError> wordErrors = [];
    bool undecided = false;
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
      // A letter that was heard but not written is there, and cannot be graded.
      if (spanAlignments.isEmpty ||
          !span.isTajweedSite &&
              spanAlignments.any((a) => a.opType == AlignmentOp.faint)) {
        continue;
      }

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
        lastWordToken: lastWordToken,
        tokenStarts: tokenStarts,
        tokenEnds: tokenEnds,
        speed: recitationSpeed,
        stopsAfter: stopsAfter,
      );
      if (spanDuration == null &&
              asr.touchedTokens.contains(tokenEnds.length - 1) ||
          asr.touchedTokens.isNotEmpty &&
              span.isQalqalah &&
              config.checkQalqalah &&
              !asr.acoustics.isQalqalahComplete &&
              !asr.acoustics.hasQalqalahGap) {
        undecided = true;
      }

      wordErrors.addAll(
        evaluateSpan(
          span: span,
          predText: asr.predText,
          spanDuration: spanDuration,
          spanAcoustics: asr.acoustics,
          wordRefEnd: wordRefEnd,
          refSpan: (
            variantIndex: variantIndex,
            start: span.refStart - wordRefStart,
            end: span.refEnd - wordRefStart,
          ),
          traceOut: traceParts,
        ),
      );
    }

    if (traceParts != null && traceParts.isNotEmpty && !undecided) {
      onDebugLog!('w$wordId ${traceParts.join(' | ')}');
    }

    wordErrors.sort((a, b) => a.priority.compareTo(b.priority));
    return (
      errors: wordErrors.isEmpty ? null : wordErrors,
      undecided: undecided,
    );
  }

  List<ReciterError> evaluateSpan({
    required PhoneticSpan span,
    required String predText,
    required double? spanDuration,
    TokenNeuralAcoustics spanAcoustics = const TokenNeuralAcoustics(),
    required int wordRefEnd,
    PhonemeSpan? refSpan,
    List<String>? traceOut,
  }) {
    if (!config.isAnyCheckEnabled) return const [];
    final List<ReciterError> errors = [];
    final List<String>? checks =
        (traceOut != null || onDebugLog != null) ? [] : null;
    void addError(
      ErrorCategory type,
      SpeechErrorType speechType, {
      TajweedDurationStatus? status,
      TajweedRule? rule,
      double? actual,
    }) =>
        errors.add(
          ReciterError(
            errorType: type,
            speechErrorType: speechType,
            durationStatus: status,
            expectedPh: span.refText,
            predictedPh: predText,
            expectedRule: rule,
            expectedDuration:
                actual == null ? null : rule?.getRequiredDuration(recitationSpeed),
            actualDuration: actual,
            refSpan: refSpan,
          ),
        );
    List<ReciterError> finish() {
      if (checks != null && checks.isNotEmpty) {
        final entry = '"${span.refText}"->"$predText" ${checks.join(',')}';
        traceOut != null ? traceOut.add(entry) : onDebugLog!(entry);
      }
      return errors;
    }

    final bool checkDuration = (span.isMadd && config.checkMadd) ||
        (span.isGhunnah && config.checkGhunnah) ||
        (span.isShaddah && config.checkShaddah) ||
        (span.isPlainLetter && config.checkPlainLetters);
    final bool checkQalqalah = span.isQalqalah && config.checkQalqalah;
    final bool isVowelOnlySpan =
        span.baseChar.isNotEmpty &&
        PhoneticSymbols.isVowelChar(span.baseChar.codeUnitAt(0)) &&
        !span.isTajweedSite;

    // 1. Letter presence / swap (if missing or swapped, return early).
    if (!isVowelOnlySpan && span.refText.isNotEmpty) {
      final String refCons = _uniqueConsonants(span.refText);
      final String predCons = _uniqueConsonants(predText);
      if (predText.isEmpty || (refCons.isNotEmpty && predCons.isEmpty)) {
        if (span.isTajweedSite && (checkDuration || checkQalqalah)) {
          final rule = (span.isQalqalah && !config.checkShaddah)
              ? QalqalahRule(span.qalqalahLevel)
              : span.rule!;
          checks?.add('${rule.ruleType.name}:del');
          addError(
            ErrorCategory.tajweed,
            SpeechErrorType.delete,
            status: TajweedDurationStatus.underheld,
            rule: rule,
            actual: 0.0,
          );
        } else if (config.checkLetterSwap && refCons.isNotEmpty) {
          checks?.add('letter:del');
          addError(ErrorCategory.normal, SpeechErrorType.delete);
        } else {
          checks?.add('letter:missing');
        }
        return finish();
      }

      if (config.checkLetterSwap &&
          refCons.isNotEmpty &&
          predCons != refCons) {
        final int compareLen = min(refCons.length, predCons.length);
        final (label, type) = refCons.substring(0, compareLen) !=
                predCons.substring(0, compareLen)
            ? ('swap', SpeechErrorType.replace)
            : predCons.length < refCons.length
                ? ('del', SpeechErrorType.delete)
                : ('ins', SpeechErrorType.insert);
        checks?.add('letter:$label');
        addError(ErrorCategory.normal, type);
        return finish();
      }
    }

    // 2. Duration check (Madd, Ghunnah, Shaddah, plain letters).
    if (checkDuration && span.rule != null) {
      final rule = span.rule!;
      if (spanDuration == null) {
        if (!span.isPlainLetter) checks?.add('${rule.ruleType.name}:noDur');
      } else {
        final status = rule.checkDurationStatus(spanDuration, recitationSpeed);
        final bool valid = status == TajweedDurationStatus.valid;
        if (!span.isPlainLetter || !valid) {
          checks?.add(
            '${rule.ruleType.name}:${spanDuration.toStringAsFixed(2)}/'
            '${rule.getRequiredDuration(recitationSpeed).toStringAsFixed(2)}:'
            '${valid ? 'ok' : status.name}',
          );
        }
        if (!valid) {
          addError(
            ErrorCategory.tajweed,
            SpeechErrorType.replace,
            status: status,
            rule: rule,
            actual: spanDuration,
          );
        }
      }
    }

    // 3. Qalqalah neural score check (independent of duration).
    if (!span.isMadd && checkQalqalah) {
      final double? tau = config.qalqalahTau;
      if (tau == null) {
        throw const QuranTarteelException(
          QuranTarteelErrorCode.missingCalibrationThreshold,
          'TajweedConfig.qalqalahTau is required when checkQalqalah is enabled',
        );
      }
      final double? score = spanAcoustics.qalqalahScore;
      if (score == null ||
          !spanAcoustics.isQalqalahComplete ||
          spanAcoustics.hasQalqalahGap) {
        checks?.add(
          'q:abstain(c=${spanAcoustics.isQalqalahComplete},g=${spanAcoustics.hasQalqalahGap})',
        );
      } else {
        checks?.add(
          'q:${score.toStringAsFixed(3)}/${tau.toStringAsFixed(3)}:'
          '${score < tau ? 'fail' : 'ok'}',
        );
        if (score < tau) {
          addError(
            ErrorCategory.tajweed,
            SpeechErrorType.replace,
            status: TajweedDurationStatus.underheld,
            rule: span.rule is QalqalahRule
                ? span.rule!
                : QalqalahRule(span.qalqalahLevel),
          );
        }
      }
    }

    // 4. Vowel / tashkeel check (ignoring terminal vowel drop at word end,
    // and length-only differences on Madd spans handled by step 2).
    if (config.checkTashkeel) {
      final String refVowels = _extractVowels(span.refText);
      final String predVowels = _extractVowels(predText);
      if (refVowels != predVowels) {
        final bool sameMaddVowelOnly = span.isMadd &&
            refVowels.isNotEmpty &&
            predVowels.isNotEmpty &&
            (refVowels + predVowels)
                .codeUnits
                .every((c) => c == refVowels.codeUnitAt(0));
        if (span.refEnd == wordRefEnd && predVowels.isEmpty) {
          checks?.add('v:skip(terminalDrop:$refVowels)');
        } else if (sameMaddVowelOnly) {
          checks?.add('v:skip(maddOnly:$refVowels->$predVowels)');
        } else {
          checks?.add(
            'v:${predVowels.isEmpty ? 'del' : 'swap'}($refVowels->$predVowels)',
          );
          addError(
            ErrorCategory.tashkeel,
            predVowels.isEmpty
                ? SpeechErrorType.delete
                : SpeechErrorType.replace,
          );
        }
      }
    }

    return finish();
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

  static ({
    String predText,
    Set<int> touchedTokens,
    TokenNeuralAcoustics acoustics,
  }) _aggregateSpanAsr({
    required List<PhonemeGroupAlignment> spanAlignments,
    required String currentAsrText,
    required List<TokenNeuralAcoustics> trackingAcoustics,
    required List<int> charTokenIndices,
  }) {
    final predBuf = StringBuffer();
    final usedPredIndices = <int>{};
    final touchedTokens = <int>{};
    double? qalqalah;
    bool hasGap = false;

    for (final a in spanAlignments) {
      final int predIdx = a.predIdx;
      if (predIdx < 0 || predIdx >= currentAsrText.length) continue;

      final int code = currentAsrText.codeUnitAt(predIdx);
      predBuf.writeCharCode(code);
      if (a.opType == AlignmentOp.insert || !usedPredIndices.add(predIdx)) {
        continue;
      }
      if (predIdx < charTokenIndices.length) {
        touchedTokens.add(charTokenIndices[predIdx]);
      }
      if (predIdx < trackingAcoustics.length &&
          !PhoneticSymbols.isVowelChar(code)) {
        final ac = trackingAcoustics[predIdx];
        if (ac.hasQalqalahGap) hasGap = true;
        if (ac.isQalqalahComplete && ac.qalqalahScore != null) {
          qalqalah = max(qalqalah ?? 0.0, ac.qalqalahScore!);
        }
      }
    }

    return (
      predText: predBuf.toString(),
      touchedTokens: touchedTokens,
      acoustics: TokenNeuralAcoustics(
        qalqalahScore: hasGap ? null : qalqalah,
        isQalqalahComplete: !hasGap && qalqalah != null,
        hasQalqalahGap: hasGap,
      ),
    );
  }
}
