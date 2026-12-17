// lib/src/dictation/sequencer.dart
// Word-committing streaming DTW dictation sequencer and Tajweed frontier controller.

import 'dart:math';

import '../config.dart';
import '../core_types.dart';
import '../reference/words_phonemes_loader.dart';
import '../tajweed/tajweed_engine.dart';
import 'auto_reanchor.dart';
import 'word_matcher.dart';
import 'worker.dart';

/// Stateful word-by-word DTW alignment & Tajweed sequencing engine that consumes
/// streaming ASR phoneme segments and emits committed [WordMatchedEvent]s.
class DictationSequencer {
  static const int _slidingWindowCushion = 20;
  static const int _slidingWindowTrimBatch = 20;

  final void Function(IsolateEvent event) onEvent;

  List<int> wordBoundaries = [];
  String fullPhonemes = '';
  bool isTajweed = false;
  int currentSurahNumber = 0;
  List<int> ayahs = [];
  List<int> wordsInAyah = [];
  List<List<WordTajweedRule>>? surahWordRules;
  List<int>? surahCharRuleClasses;
  List<List<String>>? surahWordForms;

  String currentSegmentAsrText = '';
  List<double> currentSegmentTimestamps = [];
  List<TokenNeuralAcoustics> currentSegmentNeuralAcoustics = [];
  List<int> currentSegmentCharTokenIndices = [];
  List<double> currentSegmentTokenDurations = [];
  List<double> currentSegmentTokenStarts = [];
  List<double> currentSegmentTokenEnds = [];
  int asrCharAnchor = 0;
  int _trimmedOffset = 0;
  int _activeSegmentId = 0;
  int _lastReanchorAttemptOffset = -1;
  int _lastReanchorAttemptLen = -1;

  int targetWordCursor = 0;
  final Set<int> committedGreenWords = {};
  final Set<int> committedRedWords = {};
  bool _isFinal = false;

  final QuranDictationMatcher _matcher = QuranDictationMatcher();
  TrackerConfig config = const TrackerConfig();
  TajweedEngine _tajweedEngine = const TajweedEngine();

  DictationSequencer(this.onEvent);

  void _log(
    String Function() build, {
    QuranTarteelLogLevel level = QuranTarteelLogLevel.debug,
    String tag = 'Sequencer',
  }) {
    if (!config.enableDebugLogs) return;
    onEvent(
      DebugLogEvent(
        QuranTarteelLog(level, tag, build()),
      ),
    );
  }

  void _rebuildTajweedEngine() {
    _tajweedEngine = TajweedEngine(
      config: config.tajweed,
      recitationSpeed: config.recitationSpeed,
      onDebugLog: config.enableDebugLogs
          ? (msg) => _log(() => msg, tag: 'Tajweed')
          : null,
    );
  }

  void updateConfig(TrackerConfig newConfig) {
    config = newConfig;
    _rebuildTajweedEngine();
  }

  void updateTajweedConfig(TajweedConfig newTajweedConfig) {
    config = config.copyWith(tajweed: newTajweedConfig);
    _rebuildTajweedEngine();
  }

  bool handleCommand(IsolateCommand command) {
    switch (command) {
      case SetSurahReferenceCommand():
        setSurahReference(command);
      case SyncStreamCommand():
        syncStream(command);
      case JumpToWordCommand():
        jumpToWord(command);
      case SetTajweedModeCommand(:final isTajweed):
        this.isTajweed = isTajweed;
      case UpdateTrackerConfigCommand(:final config):
        updateConfig(config);
      case UpdateTajweedConfigCommand(:final tajweed):
        updateTajweedConfig(tajweed);
      case StopIsolateCommand():
        return false;
    }
    return true;
  }

  int get _wordCount => max(0, wordBoundaries.length - 1);

  void _clearSegmentStream() {
    currentSegmentAsrText = '';
    currentSegmentTimestamps = [];
    currentSegmentNeuralAcoustics = [];
    currentSegmentCharTokenIndices = [];
    currentSegmentTokenDurations = [];
    currentSegmentTokenStarts = [];
    currentSegmentTokenEnds = [];
    asrCharAnchor = 0;
    _trimmedOffset = 0;
    _lastReanchorAttemptOffset = -1;
    _lastReanchorAttemptLen = -1;
  }

  void setSurahReference(SetSurahReferenceCommand cmd) {
    final normalizedPhonemes = cmd.fullPhonemes.replaceAll(' ', '');
    if (cmd.charRuleClasses != null &&
        cmd.charRuleClasses!.length < normalizedPhonemes.length) {
      throw ArgumentError.value(
        cmd.charRuleClasses!.length,
        'charRuleClasses',
        'Must cover fullPhonemes length (${normalizedPhonemes.length}).',
      );
    }

    currentSurahNumber = cmd.surahNumber;
    fullPhonemes = normalizedPhonemes;
    wordBoundaries = cmd.boundaries;
    ayahs = cmd.ayahs;
    wordsInAyah = cmd.wordsInAyah;
    isTajweed = cmd.isTajweed;
    surahWordRules = cmd.wordRules;
    surahCharRuleClasses = cmd.charRuleClasses;
    surahWordForms = cmd.wordForms;

    committedGreenWords.clear();
    committedRedWords.clear();
    _clearSegmentStream();

    targetWordCursor = cmd.startGlobalWord.clamp(0, _wordCount);
    _log(
      () =>
          'Surah $currentSurahNumber loaded ($_wordCount words, '
          'cursor=$targetWordCursor, tajweed=$isTajweed)',
      level: QuranTarteelLogLevel.info,
    );
  }

  void jumpToWord(JumpToWordCommand cmd) {
    targetWordCursor = cmd.globalWordIndex.clamp(0, _wordCount);
    _clearSegmentStream();
    committedGreenWords.removeWhere((w) => w >= targetWordCursor);
    committedRedWords.removeWhere((w) => w >= targetWordCursor);
    _log(
      () {
        final ayah = (targetWordCursor < ayahs.length) ? ayahs[targetWordCursor] : 0;
        final wInAyah = (targetWordCursor < wordsInAyah.length)
            ? wordsInAyah[targetWordCursor]
            : 0;
        return 'Jumped to word $targetWordCursor ($currentSurahNumber:$ayah:$wInAyah)';
      },
      level: QuranTarteelLogLevel.info,
    );
  }

  void syncStream(SyncStreamCommand cmd) {
    final Stopwatch? sw = config.enableDebugLogs ? (Stopwatch()..start()) : null;
    _isFinal = cmd.isFinal;
    if (cmd.isNewSegment || cmd.segmentId != _activeSegmentId) {
      _clearSegmentStream();
      _activeSegmentId = cmd.segmentId;
    }

    final int incomingEnd = cmd.baseCharOffset + cmd.asrText.length;
    if (cmd.baseCharOffset == 0 && incomingEnd <= _trimmedOffset) {
      // Same segment shrank below already-trimmed prefix: do not reset
      // _trimmedOffset (which would re-feed already-consumed words).
      currentSegmentAsrText = '';
      currentSegmentTimestamps = const [];
      currentSegmentNeuralAcoustics = const [];
      currentSegmentCharTokenIndices = const [];
      asrCharAnchor = 0;
    } else {
      final int localSkip = max(0, _trimmedOffset - cmd.baseCharOffset);
      if (localSkip == 0) {
        currentSegmentAsrText = cmd.asrText;
        currentSegmentTimestamps = cmd.timestamps;
        currentSegmentNeuralAcoustics = cmd.neuralAcoustics;
        currentSegmentCharTokenIndices = cmd.charTokenIndices ?? const [];
      } else {
        currentSegmentAsrText = localSkip < cmd.asrText.length
            ? cmd.asrText.substring(localSkip)
            : '';
        final int tsStart = min(localSkip, cmd.timestamps.length);
        currentSegmentTimestamps = cmd.timestamps.sublist(tsStart);
        final int naStart = min(localSkip, cmd.neuralAcoustics.length);
        currentSegmentNeuralAcoustics = cmd.neuralAcoustics.sublist(naStart);
        final int tiStart = min(localSkip, cmd.charTokenIndices?.length ?? 0);
        currentSegmentCharTokenIndices = cmd.charTokenIndices != null
            ? cmd.charTokenIndices!.sublist(tiStart)
            : const [];
      }
    }
    currentSegmentTokenDurations = cmd.tokenDurations ?? [];
    currentSegmentTokenStarts = cmd.tokenStarts ?? [];
    currentSegmentTokenEnds = cmd.tokenEnds ?? [];
    _processSequence();
    if (sw != null) {
      sw.stop();
      if (sw.elapsedMilliseconds >= 50) {
        _log(
          () => 'Slow syncStream: ${sw.elapsedMilliseconds}ms '
              '(asrLen=${cmd.asrText.length}, cursor=$targetWordCursor)',
          level: QuranTarteelLogLevel.warning,
        );
      }
    }
  }

  VariantMatchResult? _matchWordSlice(
    int wordIndex,
    int asrOffset, {
    required bool strictSkip,
  }) {
    final int refStart = wordBoundaries[wordIndex];
    final int refEnd = (wordIndex + 1 < wordBoundaries.length)
        ? wordBoundaries[wordIndex + 1]
        : fullPhonemes.length;
    return VariantWordMatcher.matchWithForms(
      matcher: _matcher,
      fullPhonemes: fullPhonemes,
      surahCharRuleClasses: surahCharRuleClasses,
      surahWordForms: surahWordForms,
      config: config,
      isTajweed: isTajweed,
      wordIndex: wordIndex,
      asrText: currentSegmentAsrText,
      asrTimestamps: currentSegmentTimestamps,
      asrAcoustics: currentSegmentNeuralAcoustics,
      refStart: refStart,
      refEnd: refEnd,
      asrOffset: asrOffset,
      strictSkip: strictSkip,
      isFinal: _isFinal,
    );
  }

  bool _confirmNextWordContiguous(int w, int nextAsrOffset) {
    if (nextAsrOffset >= currentSegmentAsrText.length) return false;
    final nextRes = _matchWordSlice(
      w + 1,
      nextAsrOffset,
      strictSkip: true,
    )?.result;
    if (nextRes == null || nextRes.tokensConsumed <= 0 || nextRes.matchStart > 2) {
      if (config.enableDebugLogs) {
        _log(
          () => 'Skip candidate w=$w rejected lookahead on w=${w + 1} '
              '(${nextRes == null ? _matcher.lastRejectReason : "gap=${nextRes.matchStart}"})',
        );
      }
      return false;
    }
    return true;
  }

  void _processSequence() {
    final int wordCount = _wordCount;

    while (asrCharAnchor < currentSegmentAsrText.length &&
        targetWordCursor < wordCount) {
      final int remainingLen = currentSegmentAsrText.length - asrCharAnchor;
      bool matched = false;
      String? skip0RejectReason;

      for (
        int skip = 0;
        skip <= config.policy.maxSkipWords && targetWordCursor + skip < wordCount;
        skip++
      ) {
        final int w = targetWordCursor + skip;
        final int refEnd = (w + 1 < wordBoundaries.length)
            ? wordBoundaries[w + 1]
            : fullPhonemes.length;

        final matchInfo = _matchWordSlice(
          w,
          asrCharAnchor,
          strictSkip: skip > 0,
        );

        if (matchInfo == null) {
          if (skip == 0 && config.enableDebugLogs) {
            skip0RejectReason = _matcher.lastRejectReason;
          }
          continue;
        }
        final result = matchInfo.result;
        if (result.tokensConsumed <= 0) continue;

        // If skip == 0 jumped over >= 2 consonants to match a downstream repeat
        // (e.g. repeated words within an ayah), verify that w + 1 doesn't cleanly
        // own the skipped prefix before stealing downstream speech.
        if (skip == 0 && result.matchStart > 0 && w + 1 < wordCount) {
          int skippedCons = 0;
          for (int i = 0; i < result.matchStart; i++) {
            if (!PhoneticSymbols.isVowelChar(
              currentSegmentAsrText.codeUnitAt(asrCharAnchor + i),
            )) {
              skippedCons++;
            }
          }
          if (skippedCons >= 2 && config.policy.maxSkipWords >= 1) {
            final skip1 = _matchWordSlice(
              w + 1,
              asrCharAnchor,
              strictSkip: true,
            )?.result;
            if (skip1 != null &&
                skip1.tokensConsumed > 0 &&
                skip1.matchStart + 2 <= result.matchStart &&
                (w + 2 >= wordCount ||
                    _confirmNextWordContiguous(
                      w + 1,
                      asrCharAnchor + skip1.tokensConsumed,
                    ))) {
              skip0RejectReason = 'prefixOwnedByNextWord';
              continue;
            }
          }
        }

        if (isTajweed &&
            skip == 0 &&
            !_isFinal &&
            HeldFrontierShield.shouldHold(
              trace: result.trace,
              refPhonemes: matchInfo.variantForm ?? fullPhonemes,
              refEnd: matchInfo.variantForm?.length ?? refEnd,
              charRuleClasses: matchInfo.variantClasses ?? surahCharRuleClasses,
              wordRules: (surahWordRules != null && w < surahWordRules!.length)
                  ? surahWordRules![w]
                  : const [],
              tajweedConfig: config.tajweed,
              recitationSpeed: config.recitationSpeed,
              asrCharAnchor: asrCharAnchor,
              segmentTimestamps: currentSegmentTimestamps,
              segmentCharTokenIndices: currentSegmentCharTokenIndices,
              segmentTokenStarts: currentSegmentTokenStarts,
              segmentTokenEnds: currentSegmentTokenEnds,
              checkFrontier:
                  result.tokensConsumed >= remainingLen &&
                  !matchInfo.frontierIsNonCanonicalVariant,
            )) {
          break;
        }

        final bool isLastInSurah = w + 1 >= wordCount;
        if (skip > 0 &&
            !isLastInSurah &&
            !_confirmNextWordContiguous(w, asrCharAnchor + result.tokensConsumed)) {
          continue;
        }

        final String skippedAsr = (result.matchStart > 0 &&
                (skip > 0 || config.enableDebugLogs))
            ? currentSegmentAsrText.substring(
                asrCharAnchor,
                min(asrCharAnchor + result.matchStart, currentSegmentAsrText.length),
              )
            : '';
        for (int s = 0; s < skip; s++) {
          _commitSkipped(
            targetWordCursor + s,
            matchedWordIndex: w,
            matchedAsr: result.cleanAsr,
            asrSkipped: skippedAsr,
            rejectReason: s == 0 ? skip0RejectReason : null,
          );
        }

        final bool needTajweedSlice =
            isTajweed &&
            config.tajweed.isAnyCheckEnabled &&
            result.trace.isNotEmpty;
        _commitGreen(
          w,
          result,
          needTajweedSlice ? currentSegmentAsrText.substring(asrCharAnchor) : '',
          needTajweedSlice
              ? currentSegmentTimestamps.sublist(
                  min(asrCharAnchor, currentSegmentTimestamps.length),
                )
              : const [],
          needTajweedSlice
              ? currentSegmentNeuralAcoustics.sublist(
                  min(asrCharAnchor, currentSegmentNeuralAcoustics.length),
                )
              : const [],
          needTajweedSlice
              ? currentSegmentCharTokenIndices.sublist(
                  min(asrCharAnchor, currentSegmentCharTokenIndices.length),
                )
              : const [],
          matchInfo.variantForm,
          matchInfo.variantClasses,
          skip == 0 ? skippedAsr : '',
        );

        asrCharAnchor += result.tokensConsumed;
        targetWordCursor = w + 1;
        matched = true;
        _lastReanchorAttemptOffset = -1;
        _lastReanchorAttemptLen = -1;
        break;
      }

      if (!matched) {
        if (config.enableAutoReanchor) {
          final int oldCursor = targetWordCursor;
          _attemptAutoReanchor();
          if (targetWordCursor != oldCursor) {
            continue;
          }
        }
        break;
      }
    }

    if (asrCharAnchor > _slidingWindowCushion + _slidingWindowTrimBatch) {
      final int trim = asrCharAnchor - _slidingWindowCushion;
      _trimmedOffset += trim;
      currentSegmentAsrText = currentSegmentAsrText.substring(trim);
      currentSegmentTimestamps = currentSegmentTimestamps.sublist(
        min(trim, currentSegmentTimestamps.length),
      );
      currentSegmentNeuralAcoustics = currentSegmentNeuralAcoustics.sublist(
        min(trim, currentSegmentNeuralAcoustics.length),
      );
      currentSegmentCharTokenIndices = currentSegmentCharTokenIndices.sublist(
        min(trim, currentSegmentCharTokenIndices.length),
      );
      asrCharAnchor = _slidingWindowCushion;
      onEvent(
        BufferTrimmedEvent(
          segmentEpoch: _activeSegmentId,
          trimmedCharOffset: _trimmedOffset,
        ),
      );
    }
  }

  void _attemptAutoReanchor() {
    if (!config.enableAutoReanchor) return;
    if (wordBoundaries.isEmpty || fullPhonemes.isEmpty) return;

    final int unconsumedLen = currentSegmentAsrText.length - asrCharAnchor;
    if (unconsumedLen < config.reanchorStallThreshold) return;

    final int currentTotalLen = currentSegmentAsrText.length;
    if (_lastReanchorAttemptOffset == asrCharAnchor &&
        _lastReanchorAttemptLen == currentTotalLen) {
      return;
    }
    _lastReanchorAttemptOffset = asrCharAnchor;
    _lastReanchorAttemptLen = currentTotalLen;

    final String rawQuery = currentSegmentAsrText.substring(asrCharAnchor);
    final result = AutoReanchorFinder.findForwardReanchor(
      rawQuery: rawQuery,
      fullPhonemes: fullPhonemes,
      wordBoundaries: wordBoundaries,
      wordCount: _wordCount,
      targetWordCursor: targetWordCursor,
      config: config,
    );

    if (result == null) return;

    final int oldCursor = targetWordCursor;
    asrCharAnchor += result.probeOffset;
    targetWordCursor = result.wordIndex;
    committedGreenWords.removeWhere((w) => w >= targetWordCursor);
    committedRedWords.removeWhere((w) => w >= targetWordCursor);

    final int surah = currentSurahNumber;
    final int ayah = (result.wordIndex < ayahs.length)
        ? ayahs[result.wordIndex]
        : 0;
    final int wInAyah = (result.wordIndex < wordsInAyah.length)
        ? wordsInAyah[result.wordIndex]
        : 0;

    _log(
      () =>
          'Auto-reanchored $oldCursor -> ${result.wordIndex} '
          '($surah:$ayah:$wInAyah, dist=${result.dist}, '
          'offset=${result.probeOffset})',
      level: QuranTarteelLogLevel.info,
      tag: 'Reanchor',
    );

    onEvent(
      AutoReanchorEvent(
        previousWordIndex: oldCursor,
        newWordIndex: result.wordIndex,
        surah: surah,
        ayah: ayah,
        wordInAyah: wInAyah,
        editDistance: result.dist,
        probeOffset: result.probeOffset,
      ),
    );
  }

  void _commitGreen(
    int w,
    WordMatchResult result,
    String slicedAsr,
    List<double> slicedTs, [
    List<TokenNeuralAcoustics>? slicedAcoustics,
    List<int>? slicedTokenIndices,
    String? variantForm,
    List<int>? variantClasses,
    String skippedLeadingAsr = '',
  ]) {
    if (committedGreenWords.contains(w)) return;
    committedGreenWords.add(w);
    committedRedWords.remove(w);

    List<ReciterError>? tajweedErrors;
    if (isTajweed &&
        config.tajweed.isAnyCheckEnabled &&
        result.trace.isNotEmpty) {
      final List<WordTajweedRule> expectedWordRules =
          (surahWordRules != null && w < surahWordRules!.length)
          ? surahWordRules![w]
          : const [];

      final List<int>? wordCharClasses = variantForm != null
          ? variantClasses
          : surahCharRuleClasses;

      final errors = _tajweedEngine.evaluateWordAlignments(
        alignments: result.trace,
        fullPhonemes: variantForm ?? fullPhonemes,
        wordBoundaries: variantForm != null
            ? [0, variantForm.length]
            : wordBoundaries,
        currentAsrText: slicedAsr,
        trackingTimestamps: slicedTs,
        trackingAcoustics: slicedAcoustics,
        charTokenIndices: slicedTokenIndices,
        tokenDurations: currentSegmentTokenDurations,
        tokenStarts: currentSegmentTokenStarts,
        tokenEnds: currentSegmentTokenEnds,
        startWordId: variantForm != null ? 0 : w,
        nextWordId: variantForm != null ? 1 : w + 1,
        expectedWordRules: expectedWordRules,
        charRuleClasses: wordCharClasses,
      );
      final int errorWordKey = variantForm != null ? 0 : w;
      if (errors.containsKey(errorWordKey)) {
        tajweedErrors = errors[errorWordKey];
      }
    }

    final String refText = _getWordReference(w);
    final int surah = currentSurahNumber;
    final int ayah = (w < ayahs.length) ? ayahs[w] : 0;
    final int wInAyah = (w < wordsInAyah.length) ? wordsInAyah[w] : 0;

    final bool hasTajweedErrors =
        isTajweed &&
        config.tajweed.isAnyCheckEnabled &&
        tajweedErrors != null &&
        tajweedErrors.isNotEmpty;
    final verdict = hasTajweedErrors
        ? WordEvaluationVerdict.tajweedWarning
        : WordEvaluationVerdict.correct;

    final double startTs = result.timestamps.isNotEmpty
        ? result.timestamps.first
        : 0.0;
    final double endTs = result.timestamps.isNotEmpty
        ? result.timestamps.last
        : 0.0;

    final double score = max(0.0, 1.0 - result.pathCost);
    _log(() {
      final String formPart = variantForm != null ? ' form="$variantForm"' : '';
      final String skippedPart =
          skippedLeadingAsr.isNotEmpty ? ' skippedAsr="$skippedLeadingAsr"' : '';
      final String costPart =
          result.pathCost > 0.0 ? ' cost=${result.pathCost.toStringAsFixed(2)}' : '';
      final String base =
          'Matched word $w ($surah:$ayah:$wInAyah) '
          'ref="$refText"$formPart asr="${result.cleanAsr}"'
          '$skippedPart$costPart';
      if (!hasTajweedErrors) return base;
      final rules = tajweedErrors!
          .map((e) => e.expectedRule?.ruleType.name ?? e.speechErrorType.name)
          .join(',');
      return '$base tajweed=[$rules]';
    });

    onEvent(
      WordMatchedEvent(
        wordId: w,
        surah: surah,
        ayah: ayah,
        wordInAyah: wInAyah,
        verdict: verdict,
        score: score,
        cleanAsr: result.cleanAsr,
        expectedPhonemes: refText,
        tajweedErrors: tajweedErrors,
        startTimestamp: startTs,
        endTimestamp: endTs,
      ),
    );
  }

  void _commitSkipped(
    int w, {
    required int matchedWordIndex,
    required String matchedAsr,
    String asrSkipped = '',
    String? rejectReason,
  }) {
    if (committedRedWords.contains(w) || committedGreenWords.contains(w)) {
      return;
    }
    committedRedWords.add(w);

    final String refText = _getWordReference(w);
    final int surah = currentSurahNumber;
    final int ayah = (w < ayahs.length) ? ayahs[w] : 0;
    final int wInAyah = (w < wordsInAyah.length) ? wordsInAyah[w] : 0;

    _log(
      () {
        final String matchedRef = _getWordReference(matchedWordIndex);
        final int mAyah =
            (matchedWordIndex < ayahs.length) ? ayahs[matchedWordIndex] : 0;
        final int mWInAyah = (matchedWordIndex < wordsInAyah.length)
            ? wordsInAyah[matchedWordIndex]
            : 0;
        final String reasonPart =
            rejectReason != null ? ' reason=$rejectReason' : '';
        return 'Skipped word $w ($surah:$ayah:$wInAyah) '
            'ref="$refText"$reasonPart asrSkipped="$asrSkipped" -> matched word '
            '$matchedWordIndex ($surah:$mAyah:$mWInAyah) '
            'ref="$matchedRef" asr="$matchedAsr"';
      },
      level: QuranTarteelLogLevel.warning,
    );

    onEvent(
      WordMatchedEvent(
        wordId: w,
        surah: surah,
        ayah: ayah,
        wordInAyah: wInAyah,
        verdict: WordEvaluationVerdict.skipped,
        score: 0.0,
        cleanAsr: '',
        expectedPhonemes: refText,
        tajweedErrors: [
          ReciterError(
            errorType: ErrorCategory.normal,
            speechErrorType: SpeechErrorType.delete,
            expectedPh: refText,
            predictedPh: '',
          ),
        ],
      ),
    );
  }

  String _getWordReference(int w) {
    if (w < 0 || w >= _wordCount) return '';
    final start = wordBoundaries[w];
    final end = (w + 1 < wordBoundaries.length)
        ? wordBoundaries[w + 1]
        : fullPhonemes.length;
    return fullPhonemes.substring(start, min(end, fullPhonemes.length));
  }
}
