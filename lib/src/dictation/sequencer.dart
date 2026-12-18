// lib/src/dictation/sequencer.dart
// Word-committing streaming DTW dictation sequencer and Tajweed frontier controller.

import 'dart:math';

import '../calibration.dart';
import '../config.dart';
import '../core_types.dart';
import '../reference/words_phonemes_loader.dart';
import '../tajweed/tajweed_engine.dart';
import 'auto_reanchor.dart';
import 'ctc_scorer.dart';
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
  AcousticHeadWindow? _headWindow;
  int asrCharAnchor = 0;
  int _trimmedOffset = 0;
  int _activeSegmentId = 0;
  int _targetEpoch = 0;
  int _lastReanchorAttemptOffset = -1;
  int _lastReanchorAttemptLen = -1;

  int targetWordCursor = 0;
  final Set<int> committedGreenWords = {};
  final Set<int> committedRedWords = {};
  bool _isFinal = false;
  double _tailSilenceSeconds = 0.0;

  final QuranDictationMatcher _matcher = QuranDictationMatcher();
  final CtcWordScorer _ctcScorer = CtcWordScorer();
  TrackerConfig config = const TrackerConfig();
  MatchingPolicy? _cachedPolicy;
  double? _cachedTrailingWaitSeconds;
  final Map<String, CtcWordDecision?> _ctcCache = {};
  int _syncCtcUs = 0;
  int _syncCtcCalls = 0;
  int _syncMaxCtcFrames = 0;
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
    _cachedPolicy = null;
    _cachedTrailingWaitSeconds = null;
    _rebuildTajweedEngine();
  }

  MatchingPolicy get _resolvedPolicy => _cachedPolicy ??= config.policy;

  double get _resolvedTrailingWaitSeconds =>
      _cachedTrailingWaitSeconds ??= config.trailingWaitSeconds;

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
    _headWindow = null;
    asrCharAnchor = 0;
    _trimmedOffset = 0;
    _lastReanchorAttemptOffset = -1;
    _lastReanchorAttemptLen = -1;
    _tailSilenceSeconds = 0.0;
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
    _targetEpoch = cmd.targetEpoch;

    targetWordCursor = cmd.startGlobalWord.clamp(0, _wordCount);
    _log(
      () =>
          'Surah $currentSurahNumber loaded ($_wordCount words, '
          'cursor=$targetWordCursor, tajweed=$isTajweed)',
      level: QuranTarteelLogLevel.info,
    );
  }

  void jumpToWord(JumpToWordCommand cmd) {
    _targetEpoch = cmd.targetEpoch;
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
    if (cmd.isNewSegment || cmd.segmentId != _activeSegmentId) {
      _clearSegmentStream();
      _activeSegmentId = cmd.segmentId;
    }
    _isFinal = cmd.isFinal;
    _tailSilenceSeconds = cmd.tailSilenceSeconds;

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
    if (cmd.headWindow != null || cmd.isNewSegment) {
      _headWindow = cmd.headWindow;
    }
    _ctcCache.clear();
    _syncCtcUs = 0;
    _syncCtcCalls = 0;
    _syncMaxCtcFrames = 0;
    _processSequence();
    if (sw != null) {
      sw.stop();
      if (sw.elapsedMilliseconds >= 50) {
        final int ctcMs = _syncCtcUs ~/ 1000;
        _log(
          () => 'Slow syncStream: ${sw.elapsedMilliseconds}ms '
              '(asrLen=${cmd.asrText.length}, cursor=$targetWordCursor, '
              'ctcMs=$ctcMs, ctcCalls=$_syncCtcCalls, '
              'maxCtcFrames=$_syncMaxCtcFrames)',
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
    final VariantMatchResult? candidate = VariantWordMatcher.matchWithForms(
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
      tailSilenceSeconds: _tailSilenceSeconds,
      resolvedPolicy: _resolvedPolicy,
      resolvedTrailingWaitSeconds: _resolvedTrailingWaitSeconds,
    );
    if (candidate == null) return null;

    final CalibrationProfile? cal = config.calibration;
    final AcousticHeadWindow? heads = _headWindow;
    final res = candidate.result;
    final bool isStrict = config.matchingStrictness == MatchingStrictness.strict;
    final bool hasEdits = res.consEdits > 0 || res.vowelEdits > 0;
    if (hasEdits && config.matchingStrictness != MatchingStrictness.beginner) {
      CtcWordDecision? decision;
      bool verified = false;
      if (cal != null && heads != null && cal.wordValidated) {
        final int firstChar = asrOffset + res.matchStart;
        final int lastChar = asrOffset + res.tokensConsumed - 1;
        if (firstChar >= 0 &&
            lastChar >= firstChar &&
            lastChar < currentSegmentCharTokenIndices.length) {
          final int firstTok = currentSegmentCharTokenIndices[firstChar];
          final int lastTok = currentSegmentCharTokenIndices[lastChar];
          if (firstTok >= 0 &&
              lastTok >= firstTok &&
              lastTok < currentSegmentTokenEnds.length &&
              firstTok < currentSegmentTokenStarts.length) {
            final String refWord =
                candidate.variantForm ?? _getWordReference(wordIndex);
            final String cacheKey =
                '$wordIndex:$firstTok:$lastTok:$refWord:${res.cleanAsr}';
            if (_ctcCache.containsKey(cacheKey)) {
              decision = _ctcCache[cacheKey];
            } else {
              final Stopwatch? ctcSw =
                  config.enableDebugLogs ? (Stopwatch()..start()) : null;
              decision = _ctcScorer.evaluateWordDecision(
                heads: heads,
                calibration: cal,
                strictness: config.matchingStrictness,
                startSec: currentSegmentTokenStarts[firstTok],
                endSec: currentSegmentTokenEnds[lastTok],
                refWord: refWord,
                altWord: res.cleanAsr,
              );
              if (ctcSw != null) {
                ctcSw.stop();
                _syncCtcUs += ctcSw.elapsedMicroseconds;
                _syncCtcCalls++;
                if (decision != null && decision.frames > _syncMaxCtcFrames) {
                  _syncMaxCtcFrames = decision.frames;
                }
              }
              _ctcCache[cacheKey] = decision;
            }
            verified = decision != null;
          }
        }
      }
      if (decision != null && decision.rejected) {
        _matcher.lastRejectReason =
            'ctcLlr[${decision.errorClass.jsonKey}](${decision.score.toStringAsFixed(2)}>=${decision.threshold.toStringAsFixed(2)})';
        return null;
      }
      if (isStrict && !verified) {
        _matcher.lastRejectReason = 'strictUnverifiedEdit';
        return null;
      }
    }
    return candidate;
  }

  void _commitGreenAtAnchor(
    int w,
    int anchorOffset,
    VariantMatchResult matchInfo,
    String skippedLeadingAsr,
  ) {
    final result = matchInfo.result;
    final bool needTajweedSlice =
        isTajweed &&
        config.tajweed.isAnyCheckEnabled &&
        result.trace.isNotEmpty;
    _commitGreen(
      w,
      result,
      needTajweedSlice ? currentSegmentAsrText.substring(anchorOffset) : '',
      needTajweedSlice
          ? currentSegmentTimestamps.sublist(
              min(anchorOffset, currentSegmentTimestamps.length),
            )
          : const [],
      needTajweedSlice
          ? currentSegmentNeuralAcoustics.sublist(
              min(anchorOffset, currentSegmentNeuralAcoustics.length),
            )
          : const [],
      needTajweedSlice
          ? currentSegmentCharTokenIndices.sublist(
              min(anchorOffset, currentSegmentCharTokenIndices.length),
            )
          : const [],
      matchInfo.variantForm,
      matchInfo.variantClasses,
      skippedLeadingAsr,
    );
  }

  void _commitSkippedAndAnchor({
    required int startWord,
    required int anchorWord,
    required int gapStart,
    required int gapEnd,
    required VariantMatchResult anchorMatch,
    required String? skip0RejectReason,
  }) {
    final String skippedSlice = gapEnd > gapStart
        ? currentSegmentAsrText.substring(gapStart, gapEnd)
        : '';
    for (int w = startWord; w < anchorWord; w++) {
      _commitSkipped(
        w,
        matchedWordIndex: anchorWord,
        matchedAsr: anchorMatch.result.cleanAsr,
        asrSkipped: w == startWord ? skippedSlice : '',
        rejectReason: w == startWord ? skip0RejectReason : null,
      );
    }
    _commitGreenAtAnchor(anchorWord, gapStart, anchorMatch, '');
    asrCharAnchor = gapStart + anchorMatch.result.tokensConsumed;
    targetWordCursor = anchorWord + 1;
  }

  bool _confirmChainAfter(int w, int nextAsrOffset) {
    if (nextAsrOffset >= currentSegmentAsrText.length) return false;
    final nextRes = _matchWordSlice(
      w + 1,
      nextAsrOffset,
      strictSkip: true,
    )?.result;
    if (nextRes != null && nextRes.tokensConsumed > 0 && nextRes.matchStart <= 2) {
      return true;
    }

    if (config.enableDebugLogs) {
      _log(
        () => 'Skip candidate w=$w rejected lookahead on w=${w + 1} '
            '(${nextRes == null ? _matcher.lastRejectReason : "gap=${nextRes.matchStart}"})',
      );
    }
    return false;
  }

  static bool _canBypassFrontier(WordMatchResult m) =>
      m.skippedCons == 0 && m.consEdits == 0;

  bool _shouldHoldTajweedFrontier(
    int w,
    VariantMatchResult matchInfo,
    int asrOffset,
  ) {
    if (!isTajweed || _isFinal) return false;
    final int refEnd = (w + 1 < wordBoundaries.length)
        ? wordBoundaries[w + 1]
        : fullPhonemes.length;
    final int unconsumedLen = currentSegmentAsrText.length - asrOffset;
    final bool held = HeldFrontierShield.shouldHold(
      trace: matchInfo.result.trace,
      refPhonemes: matchInfo.variantForm ?? fullPhonemes,
      refEnd: matchInfo.variantForm?.length ?? refEnd,
      charRuleClasses: matchInfo.variantClasses ?? surahCharRuleClasses,
      wordRules: (surahWordRules != null && w < surahWordRules!.length)
          ? surahWordRules![w]
          : const [],
      tajweedConfig: config.tajweed,
      recitationSpeed: config.recitationSpeed,
      asrCharAnchor: asrOffset,
      segmentTimestamps: currentSegmentTimestamps,
      segmentCharTokenIndices: currentSegmentCharTokenIndices,
      segmentTokenStarts: currentSegmentTokenStarts,
      segmentTokenEnds: currentSegmentTokenEnds,
      checkFrontier:
          matchInfo.result.tokensConsumed >= unconsumedLen &&
          !matchInfo.frontierIsNonCanonicalVariant,
    );
    if (held) {
      _log(() => 'Holding word $w at live frontier');
    }
    return held;
  }

  static bool _anchorBeatsFrontier(WordMatchResult anchor, WordMatchResult m0) {
    final bool vulnerable =
        m0.skippedCons >= 2 ||
        (m0.skippedCons >= 1 && m0.pathCost > 0.0) ||
        (m0.matchStart == 0 && m0.consEdits > 0);
    if (!vulnerable) return false;
    final bool cleanerAtSameOffset =
        anchor.matchStart <= m0.matchStart &&
        anchor.pathCost <= 1e-6 &&
        anchor.pathCost + 1e-6 < m0.pathCost;
    final bool strictlyEarlier =
        anchor.matchStart + 2 <= m0.matchStart ||
        (anchor.matchStart < m0.matchStart &&
            anchor.pathCost + 1e-6 < m0.pathCost);
    return cleanerAtSameOffset || strictlyEarlier;
  }

  void _processSequence() {
    final int wordCount = _wordCount;

    while (asrCharAnchor < currentSegmentAsrText.length &&
        targetWordCursor < wordCount) {
      final int cursor = targetWordCursor;
      final VariantMatchResult? m0Info = _matchWordSlice(
        cursor,
        asrCharAnchor,
        strictSkip: false,
      );
      final String? skip0RejectReason =
          m0Info == null ? _matcher.lastRejectReason : null;
      if (m0Info == null && config.enableDebugLogs) {
        _log(() => 'skip=0 w=$cursor rejected: $skip0RejectReason');
      }

      if (m0Info != null && _canBypassFrontier(m0Info.result)) {
        if (_shouldHoldTajweedFrontier(cursor, m0Info, asrCharAnchor)) {
          break;
        }
        _commitGreenAtAnchor(cursor, asrCharAnchor, m0Info, '');
        asrCharAnchor += m0Info.result.tokensConsumed;
        targetWordCursor = cursor + 1;
        _lastReanchorAttemptOffset = -1;
        _lastReanchorAttemptLen = -1;
        continue;
      }

      // While cursor is only waiting for its own trailing phoneme/consonant
      // at the live frontier (buffer ends inside cursor with no trailing cons),
      // hold rather than letting lookahead steal pieces of this partial word.
      if ((skip0RejectReason == 'waitingTrailingPhoneme' ||
              skip0RejectReason == 'waitingTrailingConsonant') &&
          _isAsrVowelAlignedPrefixOfWord(cursor, asrCharAnchor)) {
        break;
      }

      bool committed = false;
      bool heldForLookahead = false;
      for (
        int skip = 1;
        skip <= _resolvedPolicy.maxSkipWords && cursor + skip < wordCount;
        skip++
      ) {
        final int w = cursor + skip;
        final anchorInfo = _matchWordSlice(w, asrCharAnchor, strictSkip: true);
        final anchorRes = anchorInfo?.result;
        if (anchorRes == null || anchorRes.tokensConsumed <= 0) continue;

        final bool beatsM0 =
            m0Info != null && _anchorBeatsFrontier(anchorRes, m0Info.result);
        if (m0Info != null && !beatsM0) continue;

        final int afterK = asrCharAnchor + anchorRes.tokensConsumed;
        final bool isLastInSurah = w + 1 >= wordCount;
        if (isLastInSurah) {
          if (!_isFinal &&
              _tailSilenceSeconds < _resolvedTrailingWaitSeconds &&
              _isAsrVowelAlignedPrefixOfWord(cursor, asrCharAnchor)) {
            heldForLookahead = true;
            break;
          }
        } else if (!_confirmChainAfter(w, afterK)) {
          if (beatsM0 &&
              !_isFinal &&
              PhoneticSymbols.countConsonants(
                    currentSegmentAsrText,
                    afterK,
                    currentSegmentAsrText.length,
                  ) <
                  PhoneticSymbols.countConsonants(_getWordReference(w + 1))) {
            heldForLookahead = true;
            break;
          }
          continue;
        }

        _commitSkippedAndAnchor(
          startWord: cursor,
          anchorWord: w,
          gapStart: asrCharAnchor,
          gapEnd: asrCharAnchor + anchorRes.matchStart,
          anchorMatch: anchorInfo!,
          skip0RejectReason: beatsM0 ? 'prefixOwnedByNextWord' : skip0RejectReason,
        );
        committed = true;
        _lastReanchorAttemptOffset = -1;
        _lastReanchorAttemptLen = -1;
        break;
      }

      if (heldForLookahead) return;
      if (committed) continue;

      if (m0Info != null) {
        if (_shouldHoldTajweedFrontier(cursor, m0Info, asrCharAnchor)) {
          break;
        }
        final String skippedAsr =
            (m0Info.result.matchStart > 0 && config.enableDebugLogs)
                ? currentSegmentAsrText.substring(
                    asrCharAnchor,
                    min(
                      asrCharAnchor + m0Info.result.matchStart,
                      currentSegmentAsrText.length,
                    ),
                  )
                : '';
        _commitGreenAtAnchor(cursor, asrCharAnchor, m0Info, skippedAsr);
        asrCharAnchor += m0Info.result.tokensConsumed;
        targetWordCursor = cursor + 1;
        _lastReanchorAttemptOffset = -1;
        _lastReanchorAttemptLen = -1;
        continue;
      }

      if (config.enableAutoReanchor) {
        final int oldCursor = targetWordCursor;
        _attemptAutoReanchor();
        if (targetWordCursor != oldCursor) {
          continue;
        }
      }
      break;
    }

    if (asrCharAnchor > _slidingWindowCushion + _slidingWindowTrimBatch &&
        asrCharAnchor <= currentSegmentAsrText.length) {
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
        targetEpoch: _targetEpoch,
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

      double? nextTokenStart;
      if (slicedTokenIndices != null &&
          result.tokensConsumed < slicedTokenIndices.length) {
        final int nextTokIdx = slicedTokenIndices[result.tokensConsumed];
        if (nextTokIdx >= 0 && nextTokIdx < currentSegmentTokenStarts.length) {
          nextTokenStart = currentSegmentTokenStarts[nextTokIdx];
        }
      }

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
        nextTokenStart: nextTokenStart,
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
        targetEpoch: _targetEpoch,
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
        targetEpoch: _targetEpoch,
      ),
    );
  }

  bool _isAsrVowelAlignedPrefixOfWord(int w, int asrOffset) {
    final int end = currentSegmentAsrText.length;
    int start = asrOffset;
    while (start < end &&
        PhoneticSymbols.isVowelChar(currentSegmentAsrText.codeUnitAt(start))) {
      start++;
    }
    if (start >= end) return false;
    if (_isVowelSubseqPrefix(
      currentSegmentAsrText,
      start,
      end,
      _getWordReference(w),
    )) {
      return true;
    }
    final forms = surahWordForms;
    if (forms != null && w < forms.length) {
      for (final alt in forms[w]) {
        if (_isVowelSubseqPrefix(currentSegmentAsrText, start, end, alt)) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _isVowelSubseqPrefix(
    String text,
    int start,
    int end,
    String ref,
  ) {
    int j = 0;
    for (int i = start; i < end; i++) {
      final int ch = text.codeUnitAt(i);
      while (j < ref.length &&
          ref.codeUnitAt(j) != ch &&
          PhoneticSymbols.isVowelChar(ref.codeUnitAt(j))) {
        j++;
      }
      if (j >= ref.length || ref.codeUnitAt(j) != ch) return false;
      j++;
    }
    return true;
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
