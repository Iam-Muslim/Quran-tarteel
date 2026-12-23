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
/// streaming ASR phoneme segments and emits pure track-indexed [RecitationEvent]s.
class DictationSequencer {
  static const int _slidingWindowCushion = 20;
  static const int _slidingWindowTrimBatch = 20;

  final void Function(IsolateEvent event) onEvent;

  int trackId = 0;
  List<int> wordBoundaries = [];
  String fullPhonemes = '';
  bool isTajweed = false;
  List<List<WordTajweedRule>>? trackWordRules;
  List<int>? trackCharRuleClasses;
  List<List<ComposedWord>>? trackWordForms;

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
  int _targetEpoch = 0;
  int _eventSeq = 0;
  int _lastReanchorAttemptOffset = -1;
  int _lastReanchorAttemptLen = -1;

  int targetWordCursor = 0;
  final Map<int, WordEvaluationVerdict> _committedVerdicts = {};
  final Map<int, int> _wordGenerations = {};
  final List<
      ({
        int wordId,
        int gen,
        int variantIndex,
        String cleanAsr,
        List<ReciterError> base,
        List<PendingQalqalahSite> sites,
      })> _pendingQalqalah = [];
  bool _isFinal = false;
  bool _speech = false;

  final QuranDictationMatcher _matcher = QuranDictationMatcher();
  TrackerConfig config = const TrackerConfig();
  TajweedEngine _tajweedEngine = const TajweedEngine();

  bool get _isTajweedActive => isTajweed && config.tajweed.isAnyCheckEnabled;

  DictationSequencer(this.onEvent);

  void _log(
    String Function() build, {
    QuranTarteelLogLevel level = QuranTarteelLogLevel.debug,
    String tag = 'Seq',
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

  bool handleCommand(IsolateCommand command) {
    switch (command) {
      case LoadTrackCommand():
        loadTrack(command);
      case SyncStreamCommand():
        syncStream(command);
      case JumpToWordCommand():
        jumpToWord(command);
      case SetTajweedModeCommand(:final isTajweed):
        if (this.isTajweed != isTajweed) {
          this.isTajweed = isTajweed;
          _log(() => '• tajweed=$isTajweed', level: QuranTarteelLogLevel.info);
        }
      case UpdateTrackerConfigCommand(:final config):
        updateConfig(config);
      case StopIsolateCommand():
        return false;
    }
    return true;
  }

  int get _wordCount => max(0, wordBoundaries.length - 1);

  void _resetReanchorAttempt() {
    _lastReanchorAttemptOffset = -1;
    _lastReanchorAttemptLen = -1;
  }

  ({int start, int end}) _wordRefRange(int w) {
    final int start = wordBoundaries[w];
    final int end = (w + 1 < wordBoundaries.length)
        ? wordBoundaries[w + 1]
        : fullPhonemes.length;
    return (start: start, end: min(end, fullPhonemes.length));
  }

  void _emitWordAttempt({
    required int wordIndex,
    required int generation,
    required bool isStructuralSkip,
    int variantIndex = -1,
    required double score,
    required WordEvaluationVerdict verdict,
    required String cleanAsr,
    required String expectedPhonemes,
    double startTimestamp = 0.0,
    double endTimestamp = 0.0,
    SkipReason? skipReason,
    List<ReciterError>? tajweedErrors,
  }) {
    onEvent(
      WordPlacementEvent(
        trackId: trackId,
        wordIndex: wordIndex,
        generation: generation,
        isStructuralSkip: isStructuralSkip,
        variantIndex: variantIndex,
        score: score,
        cleanAsr: cleanAsr,
        expectedPhonemes: expectedPhonemes,
        startTimestamp: startTimestamp,
        endTimestamp: endTimestamp,
        eventSeq: ++_eventSeq,
        targetEpoch: _targetEpoch,
      ),
    );
    _emitVerdict(
      wordIndex,
      generation,
      isStructuralSkip,
      verdict,
      cleanAsr,
      expectedPhonemes,
      variantIndex: variantIndex,
      skipReason: skipReason,
      errors: tajweedErrors,
    );
  }

  void _emitVerdict(
    int wordIndex,
    int gen,
    bool isSkip,
    WordEvaluationVerdict verdict,
    String cleanAsr,
    String expected, {
    int variantIndex = -1,
    int revision = 1,
    SkipReason? skipReason,
    List<ReciterError>? errors,
  }) {
    onEvent(
      WordVerdictEvent(
        trackId: trackId,
        wordIndex: wordIndex,
        generation: gen,
        revision: revision,
        isStructuralSkip: isSkip,
        variantIndex: variantIndex,
        verdict: verdict,
        skipReason: skipReason,
        cleanAsr: cleanAsr,
        expectedPhonemes: expected,
        tajweedErrors: errors,
        eventSeq: ++_eventSeq,
        targetEpoch: _targetEpoch,
      ),
    );
  }

  void _emitReanchor({
    required int previousWordIndex,
    required int newWordIndex,
    required int editDistance,
    required int probeOffset,
    required Map<int, int> newGenerations,
  }) {
    onEvent(
      AutoReanchorEvent(
        trackId: trackId,
        previousWordIndex: previousWordIndex,
        newWordIndex: newWordIndex,
        editDistance: editDistance,
        probeOffset: probeOffset,
        newGenerations: newGenerations,
        eventSeq: ++_eventSeq,
        targetEpoch: _targetEpoch,
      ),
    );
  }

  void _setStreamWindow(
    int skip,
    String text,
    List<double> timestamps,
    List<TokenNeuralAcoustics> acoustics,
    List<int> tokenIndices,
  ) {
    if (skip == 0) {
      currentSegmentAsrText = text;
      currentSegmentTimestamps = timestamps;
      currentSegmentNeuralAcoustics = acoustics;
      currentSegmentCharTokenIndices = tokenIndices;
    } else {
      currentSegmentAsrText = skip < text.length ? text.substring(skip) : '';
      currentSegmentTimestamps = timestamps.sublist(min(skip, timestamps.length));
      currentSegmentNeuralAcoustics =
          acoustics.sublist(min(skip, acoustics.length));
      currentSegmentCharTokenIndices =
          tokenIndices.sublist(min(skip, tokenIndices.length));
    }
  }

  void _clearSegmentStream() {
    _setStreamWindow(0, '', [], [], []);
    currentSegmentTokenDurations = [];
    currentSegmentTokenStarts = [];
    currentSegmentTokenEnds = [];
    asrCharAnchor = 0;
    _trimmedOffset = 0;
    _pendingQalqalah.clear();
    _resetReanchorAttempt();
    _speech = false;
  }

  Map<int, int> _invalidateFrom(int fromWordIndex) {
    final Map<int, int> newGenerations = {};
    final invalidated =
        _committedVerdicts.keys.where((w) => w >= fromWordIndex).toList();
    for (final w in invalidated) {
      final int nextGen = (_wordGenerations[w] ?? 1) + 1;
      _wordGenerations[w] = nextGen;
      newGenerations[w] = nextGen;
    }
    _committedVerdicts.removeWhere((w, _) => w >= fromWordIndex);
    _pendingQalqalah.removeWhere((p) => p.wordId >= fromWordIndex);
    return newGenerations;
  }

  void loadTrack(LoadTrackCommand cmd) {
    if (cmd.fullPhonemes.contains(' ')) {
      throw ArgumentError.value(
        cmd.fullPhonemes,
        'fullPhonemes',
        'Must not contain spaces; boundaries are offsets into fullPhonemes.',
      );
    }
    if (cmd.boundaries.isEmpty ||
        cmd.boundaries.first != 0 ||
        cmd.boundaries.last != cmd.fullPhonemes.length) {
      throw ArgumentError.value(
        cmd.boundaries,
        'boundaries',
        'Must start at 0 and end at fullPhonemes.length (${cmd.fullPhonemes.length}).',
      );
    }
    if (cmd.charRuleClasses != null &&
        cmd.charRuleClasses!.length < cmd.fullPhonemes.length) {
      throw ArgumentError.value(
        cmd.charRuleClasses!.length,
        'charRuleClasses',
        'Must cover fullPhonemes length (${cmd.fullPhonemes.length}).',
      );
    }

    trackId = cmd.trackId;
    fullPhonemes = cmd.fullPhonemes;
    wordBoundaries = cmd.boundaries;
    isTajweed = cmd.isTajweed;
    trackWordRules = cmd.wordRules;
    trackCharRuleClasses = cmd.charRuleClasses;
    trackWordForms = cmd.wordForms;

    _committedVerdicts.clear();
    _wordGenerations.clear();
    _clearSegmentStream();
    _targetEpoch = cmd.targetEpoch;

    targetWordCursor = cmd.startWordIndex.clamp(0, _wordCount);
    _log(
      () => '• Track t$trackId ${_wordCount}w cursor=$targetWordCursor '
          'tj=$isTajweed',
      level: QuranTarteelLogLevel.info,
    );
  }

  void jumpToWord(JumpToWordCommand cmd) {
    _targetEpoch = cmd.targetEpoch;
    targetWordCursor = cmd.wordIndex.clamp(0, _wordCount);
    _clearSegmentStream();
    _invalidateFrom(targetWordCursor);
    _log(
      () => '• Jump w$targetWordCursor',
      level: QuranTarteelLogLevel.info,
    );
  }

  void syncStream(SyncStreamCommand cmd) {
    final Stopwatch? sw = config.enableDebugLogs ? (Stopwatch()..start()) : null;
    if (cmd.isNewSegment || cmd.segmentId != _activeSegmentId) {
      _clearSegmentStream();
      _activeSegmentId = cmd.segmentId;
    }
    final bool prevSpeech = _speech;
    _isFinal = cmd.isFinal;
    _speech = cmd.speech;

    if (!cmd.isEmptyStateUpdate) {
      final int incomingEnd = cmd.baseCharOffset + cmd.asrText.length;
      if (cmd.baseCharOffset == 0 && incomingEnd <= _trimmedOffset) {
        // Same segment shrank below already-trimmed prefix: do not reset
        // _trimmedOffset (which would re-feed already-consumed words).
        _setStreamWindow(0, '', const [], const [], const []);
        asrCharAnchor = 0;
      } else {
        _setStreamWindow(
          max(0, _trimmedOffset - cmd.baseCharOffset),
          cmd.asrText,
          cmd.timestamps,
          cmd.neuralAcoustics,
          cmd.charTokenIndices ?? const [],
        );
      }
      currentSegmentTokenDurations = cmd.tokenDurations ?? [];
      currentSegmentTokenStarts = cmd.tokenStarts ?? [];
      currentSegmentTokenEnds = cmd.tokenEnds ?? [];
    }
    _resolvePendingQalqalah();
    _processSequence();
    _logSpeech(prevSpeech);
    if (_isFinal && targetWordCursor > 0) {
      final int lastWord = targetWordCursor - 1;
      if (_committedVerdicts.containsKey(lastWord)) {
        onEvent(
          StreamFinalizedEvent(
            trackId: trackId,
            lastWordIndex: lastWord,
            eventSeq: ++_eventSeq,
            targetEpoch: _targetEpoch,
          ),
        );
      }
    }
    if (sw != null && sw.elapsedMilliseconds >= 50) {
      _log(
        () => '⚠ Slow sync ${sw.elapsedMilliseconds}ms '
            'asr=${cmd.asrText.length} w$targetWordCursor',
        level: QuranTarteelLogLevel.warning,
      );
    }
  }

  VariantMatchResult? _matchWordSlice(
    int wordIndex,
    int asrOffset, {
    required bool strictSkip,
  }) {
    final range = _wordRefRange(wordIndex);
    return VariantWordMatcher.matchWithForms(
      matcher: _matcher,
      fullPhonemes: fullPhonemes,
      wordForms: trackWordForms,
      config: config,
      isTajweed: _isTajweedActive,
      wordIndex: wordIndex,
      asrText: currentSegmentAsrText,
      asrTimestamps: currentSegmentTimestamps,
      asrAcoustics: currentSegmentNeuralAcoustics,
      refStart: range.start,
      refEnd: range.end,
      asrOffset: asrOffset,
      strictSkip: strictSkip,
      isFinal: _isFinal,
      speech: _speech,
    );
  }

  List<WordTajweedRule> _expectedWordRules(
    int w,
    VariantMatchResult matchInfo,
  ) =>
      matchInfo.variantForm != null
          ? (matchInfo.variantRules ?? const [])
          : ((trackWordRules != null && w < trackWordRules!.length)
              ? trackWordRules![w]
              : const []);

  void _commitGreenAtAnchor(
    int w,
    int anchorOffset,
    VariantMatchResult matchInfo,
  ) {
    final prev = _committedVerdicts[w];
    if (prev != null && prev != WordEvaluationVerdict.skipped) return;
    final int generation = _wordGenerations.putIfAbsent(w, () => 1);
    final result = matchInfo.result;
    final List<WordTajweedRule> expectedWordRules =
        _expectedWordRules(w, matchInfo);

    List<ReciterError>? tajweedErrors;
    final List<PendingQalqalahSite>? pendingSites =
        (_isTajweedActive && config.tajweed.checkQalqalah && !_isFinal && _speech)
            ? []
            : null;
    if (_isTajweedActive && result.trace.isNotEmpty) {
      tajweedErrors = _tajweedEngine.evaluateWord(
        wordId: w,
        trace: result.trace,
        fullPhonemes: fullPhonemes,
        wordBoundaries: wordBoundaries,
        currentAsrText: currentSegmentAsrText.substring(anchorOffset),
        trackingTimestamps: currentSegmentTimestamps.sublist(
          min(anchorOffset, currentSegmentTimestamps.length),
        ),
        trackingAcoustics: currentSegmentNeuralAcoustics.sublist(
          min(anchorOffset, currentSegmentNeuralAcoustics.length),
        ),
        charTokenIndices: currentSegmentCharTokenIndices.sublist(
          min(anchorOffset, currentSegmentCharTokenIndices.length),
        ),
        tokenDurations: currentSegmentTokenDurations,
        tokenStarts: currentSegmentTokenStarts,
        tokenEnds: currentSegmentTokenEnds,
        tokensConsumed: result.tokensConsumed,
        expectedWordRules: expectedWordRules,
        charRuleClasses: trackCharRuleClasses,
        variantForm: matchInfo.variantForm,
        variantClasses: matchInfo.variantClasses,
        variantIndex: matchInfo.variantIndex,
        pendingQalqalahOut: pendingSites,
      );
    }

    final String refText = _getWordReference(w);

    final bool hasTajweedErrors =
        tajweedErrors != null && tajweedErrors.isNotEmpty;
    final verdict = hasTajweedErrors
        ? WordEvaluationVerdict.tajweedWarning
        : WordEvaluationVerdict.correct;
    _committedVerdicts[w] = verdict;

    final double startTs = result.timestamps.isNotEmpty
        ? result.timestamps.first
        : 0.0;
    final double endTs = result.timestamps.isNotEmpty
        ? result.timestamps.last
        : 0.0;
    final double score = max(0.0, 1.0 - result.pathCost);

    _logMatch(w, anchorOffset, matchInfo, refText, tajweedErrors);

    _emitWordAttempt(
      wordIndex: w,
      generation: generation,
      isStructuralSkip: false,
      variantIndex: matchInfo.variantIndex,
      score: score,
      verdict: verdict,
      cleanAsr: result.cleanAsr,
      expectedPhonemes: refText,
      startTimestamp: startTs,
      endTimestamp: endTs,
      tajweedErrors: tajweedErrors,
    );
    if (pendingSites != null && pendingSites.isNotEmpty) {
      final int absBase = _trimmedOffset + anchorOffset;
      _pendingQalqalah.add((
        wordId: w,
        gen: generation,
        variantIndex: matchInfo.variantIndex,
        cleanAsr: result.cleanAsr,
        base: [...?tajweedErrors],
        sites: [
          for (final s in pendingSites)
            (
              predIndices: [for (final idx in s.predIndices) absBase + idx],
              refText: s.refText,
              predText: s.predText,
              rule: s.rule,
              refSpan: s.refSpan,
            ),
        ],
      ));
    }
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
    _commitGreenAtAnchor(anchorWord, gapStart, anchorMatch);
    asrCharAnchor = gapStart + anchorMatch.result.tokensConsumed;
    targetWordCursor = anchorWord + 1;
  }

  bool _confirmChainAfter(int w, int nextAsrOffset) {
    final int checkWord = w + 1;
    if (checkWord >= _wordCount || nextAsrOffset >= currentSegmentAsrText.length) {
      return false;
    }
    final nextRes = _matchWordSlice(
      checkWord,
      nextAsrOffset,
      strictSkip: true,
    )?.result;
    return nextRes != null && nextRes.tokensConsumed > 0 && nextRes.matchStart <= 2;
  }

  VariantMatchResult? _matchConfirmedAnchor(
    int w, {
    required bool disallowSkippedCons,
  }) {
    final anchorInfo = _matchWordSlice(w, asrCharAnchor, strictSkip: true);
    final anchorRes = anchorInfo?.result;
    if (anchorRes == null || anchorRes.tokensConsumed <= 0) return null;
    // When m0 matched with edits or skipped prefix, only skip cursor if
    // the later word starts immediately at asrCharAnchor.
    if (disallowSkippedCons && anchorRes.skippedCons > 0) return null;

    final int afterK = asrCharAnchor + anchorRes.tokensConsumed;
    if (!_confirmChainAfter(w, afterK)) {
      return null;
    }
    return anchorInfo;
  }

  void _resolvePendingQalqalah({int? dropBeforeAbsOffset}) {
    if (_pendingQalqalah.isEmpty) return;
    final double? tau = config.tajweed.qalqalahTau;
    final bool canWait =
        _isTajweedActive && config.tajweed.checkQalqalah && !_isFinal && _speech;

    for (int i = _pendingQalqalah.length - 1; i >= 0; i--) {
      final p = _pendingQalqalah[i];
      if (dropBeforeAbsOffset != null &&
          p.sites.every((s) => s.predIndices.every((idx) => idx >= dropBeforeAbsOffset))) {
        continue;
      }
      final added = <ReciterError>[];
      bool waiting = false;
      for (final s in p.sites) {
        double? score;
        bool gap = false;
        for (final absIdx in s.predIndices) {
          final int rel = absIdx - _trimmedOffset;
          if (rel < 0 || rel >= currentSegmentNeuralAcoustics.length) {
            gap = true;
            break;
          }
          final ac = currentSegmentNeuralAcoustics[rel];
          if (ac.hasQalqalahGap) {
            gap = true;
            break;
          }
          if (ac.isQalqalahComplete && ac.qalqalahScore != null) {
            score = score == null ? ac.qalqalahScore : max(score, ac.qalqalahScore!);
          }
        }
        if (gap) continue;
        if (score == null) {
          if (canWait && dropBeforeAbsOffset == null) waiting = true;
          continue;
        }
        if (tau != null && score < tau) {
          added.add(ReciterError(
            errorType: ErrorCategory.tajweed,
            speechErrorType: SpeechErrorType.replace,
            durationStatus: TajweedDurationStatus.underheld,
            expectedPh: s.refText,
            predictedPh: s.predText,
            expectedRule: s.rule,
            refSpan: s.refSpan,
          ));
        }
      }
      if (waiting) continue;
      _pendingQalqalah.removeAt(i);
      if (added.isNotEmpty) {
        _log(() => '⚠ w${p.wordId} qalqalah rev=2 [${added.map(_tjErr).join(',')}]', level: QuranTarteelLogLevel.warning);
        _committedVerdicts[p.wordId] = WordEvaluationVerdict.tajweedWarning;
        _emitVerdict(
          p.wordId,
          p.gen,
          false,
          WordEvaluationVerdict.tajweedWarning,
          p.cleanAsr,
          _getWordReference(p.wordId),
          variantIndex: p.variantIndex,
          revision: 2,
          errors: [...p.base, ...added]..sort((a, b) => a.priority.compareTo(b.priority)),
        );
      }
    }
  }

  void _commitM0(int cursor, VariantMatchResult m0Info) {
    _commitGreenAtAnchor(cursor, asrCharAnchor, m0Info);
    asrCharAnchor += m0Info.result.tokensConsumed;
    targetWordCursor = cursor + 1;
    _resetReanchorAttempt();
  }

  void _processSequence() {
    final int wordCount = _wordCount;
    final int maxLookaheadWords = config.policy.maxLookaheadWords;
    final int maxLookbackWords = config.policy.maxLookbackWords;
    final lookbackTargets = config.policy.lookbackTargetVerdicts;
    final bool canLookback = maxLookbackWords > 0 && lookbackTargets.isNotEmpty;

    while (asrCharAnchor < currentSegmentAsrText.length &&
        targetWordCursor <= wordCount) {
      final int cursor = targetWordCursor;
      final bool atEnd = cursor >= wordCount;
      final bool canReanchor = config.enableAutoReanchor &&
          (!atEnd || config.reanchor.allowBackward);
      if (atEnd && !canLookback && !canReanchor) break;

      final VariantMatchResult? m0Info = atEnd
          ? null
          : _matchWordSlice(cursor, asrCharAnchor, strictSkip: false);
      final bool m0ExactCons = m0Info != null &&
          m0Info.result.consEdits == 0 &&
          m0Info.result.skippedCons == 0;
      if (m0ExactCons) {
        _commitM0(cursor, m0Info);
        continue;
      }

      final String? skip0RejectReason =
          m0Info == null ? _matcher.lastRejectReason : null;

      bool committed = false;
      for (
        int skip = 1;
        skip <= maxLookaheadWords && cursor + skip < wordCount;
        skip++
      ) {
        final int w = cursor + skip;
        final anchorInfo = _matchConfirmedAnchor(
          w,
          disallowSkippedCons: m0Info != null,
        );
        if (anchorInfo == null) continue;

        _commitSkippedAndAnchor(
          startWord: cursor,
          anchorWord: w,
          gapStart: asrCharAnchor,
          gapEnd: asrCharAnchor + anchorInfo.result.matchStart,
          anchorMatch: anchorInfo,
          skip0RejectReason: skip0RejectReason,
        );
        committed = true;
        _resetReanchorAttempt();
        break;
      }

      if (committed) continue;

      bool lookedBack = false;
      if (canLookback) {
        for (
          int back = 1;
          back <= maxLookbackWords && cursor - back >= 0;
          back++
        ) {
          final int w = cursor - back;
          final prevVerdict = _committedVerdicts[w];
          if (prevVerdict == null || !lookbackTargets.contains(prevVerdict)) {
            continue;
          }

          final bool strictLookback =
              prevVerdict == WordEvaluationVerdict.correct;
          final anchorInfo = _matchConfirmedAnchor(
            w,
            disallowSkippedCons: m0Info != null || strictLookback,
          );
          if (anchorInfo == null) continue;

          bool forwardInScope = false;
          for (int f = maxLookaheadWords + 1;
              f <= maxLookbackWords && cursor + f < wordCount;
              f++) {
            if (_matchConfirmedAnchor(
                  cursor + f,
                  disallowSkippedCons: true,
                ) !=
                null) {
              forwardInScope = true;
              break;
            }
          }
          if (forwardInScope) break;

          final newGenerations = _invalidateFrom(w);
          _log(
            () => '↻ Lookback $cursor->$w',
            level: QuranTarteelLogLevel.info,
          );
          _emitReanchor(
            previousWordIndex: cursor,
            newWordIndex: w,
            editDistance: 0,
            probeOffset: anchorInfo.result.matchStart,
            newGenerations: newGenerations,
          );
          _commitM0(w, anchorInfo);
          lookedBack = true;
          break;
        }
      }
      if (lookedBack) continue;

      if (m0Info != null) {
        _commitM0(cursor, m0Info);
        continue;
      }

      if (canReanchor) {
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
      if (trim > 0 && trim <= currentSegmentAsrText.length) {
        _resolvePendingQalqalah(dropBeforeAbsOffset: _trimmedOffset + trim);
        _trimmedOffset += trim;
        _setStreamWindow(
          trim,
          currentSegmentAsrText,
          currentSegmentTimestamps,
          currentSegmentNeuralAcoustics,
          currentSegmentCharTokenIndices,
        );
        asrCharAnchor -= trim;
        onEvent(
          BufferTrimmedEvent(
            segmentEpoch: _activeSegmentId,
            trimmedCharOffset: _trimmedOffset,
          ),
        );
      }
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
    final result = AutoReanchorFinder.findReanchor(
      rawQuery: rawQuery,
      fullPhonemes: fullPhonemes,
      wordBoundaries: wordBoundaries,
      wordCount: _wordCount,
      targetWordCursor: targetWordCursor,
      config: config,
    );

    if (result == null) return;

    final int candidateOffset = asrCharAnchor + result.probeOffset;
    int verifiedWord = result.wordIndex;
    if (_matchWordSlice(verifiedWord, candidateOffset, strictSkip: false) == null) {
      if (++verifiedWord >= _wordCount ||
          _matchWordSlice(verifiedWord, candidateOffset, strictSkip: false) == null) {
        return;
      }
    }
    if (verifiedWord == targetWordCursor) return;

    final int oldCursor = targetWordCursor;
    asrCharAnchor = candidateOffset;
    targetWordCursor = verifiedWord;
    final newGenerations = _invalidateFrom(targetWordCursor);
    _resetReanchorAttempt();

    _log(
      () => '↻ Reanchor $oldCursor->$verifiedWord '
          'dist=${result.dist} off=${result.probeOffset}',
      level: QuranTarteelLogLevel.info,
    );

    _emitReanchor(
      previousWordIndex: oldCursor,
      newWordIndex: verifiedWord,
      editDistance: result.dist,
      probeOffset: result.probeOffset,
      newGenerations: newGenerations,
    );
  }

  void _commitSkipped(
    int w, {
    required int matchedWordIndex,
    required String matchedAsr,
    String asrSkipped = '',
    String? rejectReason,
  }) {
    if (_committedVerdicts.containsKey(w)) return;
    _committedVerdicts[w] = WordEvaluationVerdict.skipped;
    final int generation = _wordGenerations.putIfAbsent(w, () => 1);

    final String refText = _getWordReference(w);
    final SkipReason skipReason =
        asrSkipped.isEmpty ? SkipReason.skipped : SkipReason.mismatch;

    _logSkip(w, refText, skipReason, asrSkipped, rejectReason, matchedWordIndex);

    _emitWordAttempt(
      wordIndex: w,
      generation: generation,
      isStructuralSkip: true,
      score: 0.0,
      verdict: WordEvaluationVerdict.skipped,
      skipReason: skipReason,
      cleanAsr: asrSkipped,
      expectedPhonemes: refText,
    );
  }

  String _getWordReference(int w) {
    if (w < 0 || w >= _wordCount) return '';
    final range = _wordRefRange(w);
    return fullPhonemes.substring(range.start, range.end);
  }

  // --- Debug logging ---
  String get _flags => '${_speech ? '' : ' sp=0'}${_isFinal ? ' final' : ''}';

  void _logSpeech(bool prev) {
    if (prev == _speech) return;
    _log(() {
      if (_speech) return '• sp 0->1 w$targetWordCursor';
      final rem = asrCharAnchor < currentSegmentAsrText.length
          ? currentSegmentAsrText.substring(asrCharAnchor)
          : '';
      final s = rem.length > 24 ? '${rem.substring(0, 24)}…' : rem;
      return '• sp 1->0 w$targetWordCursor${s.isEmpty ? '' : ' rem="$s"'}${_isFinal ? ' final' : ''}';
    }, level: QuranTarteelLogLevel.info);
  }

  void _logMatch(int w, int anchorOffset, VariantMatchResult m, String refText, List<ReciterError>? tj) {
    _log(() {
      final r = m.result;
      final ref = m.variantForm ?? refText;
      final hasTj = tj != null && tj.isNotEmpty;
      final skip = r.matchStart > 0
          ? currentSegmentAsrText.substring(anchorOffset, min(anchorOffset + r.matchStart, currentSegmentAsrText.length))
          : '';
      final waqf = r.consEdits == 0 && r.vowelEdits == 0 && ref.length == r.cleanAsr.length + 1 &&
          PhoneticSymbols.isVowelChar(ref.codeUnitAt(ref.length - 1)) && ref.startsWith(r.cleanAsr);
      return '${hasTj ? '⚠' : '✓'} w$w${m.variantIndex >= 0 ? ' v${m.variantIndex}' : ''} ref="$ref"'
          '${r.cleanAsr == ref ? '' : ' asr="${r.cleanAsr}"'}${waqf ? ' waqf' : ''}'
          '${skip.isEmpty ? '' : ' skip="$skip"'}'
          '${r.consEdits > 0 || r.vowelEdits > 0 ? ' edits=c${r.consEdits}/v${r.vowelEdits}' : ''}'
          '${r.pathCost > 0 ? ' cost=${r.pathCost.toStringAsFixed(2)}' : ''}$_flags'
          '${hasTj ? ' tj=[${tj.map(_tjErr).join(',')}]' : ''}';
    });
  }

  void _logSkip(int w, String ref, SkipReason kind, String got, String? reason, int to) {
    _log(
      () => '✗ w$w ref="$ref" ${kind.name}${reason == null ? '' : ' reason=$reason'}'
          '${got.isEmpty ? '' : ' got="$got"'}$_flags -> w$to',
      level: QuranTarteelLogLevel.warning,
    );
  }

  static String _tjErr(ReciterError e) {
    final name = e.expectedRule?.ruleType.name ?? e.errorType.name;
    final st = e.durationStatus?.name ?? e.speechErrorType.name;
    final d = e.actualDuration != null && e.expectedDuration != null
        ? '${e.actualDuration!.toStringAsFixed(2)}s/${e.expectedDuration!.toStringAsFixed(2)}s'
        : '${e.expectedPh}->${e.predictedPh}';
    return '$name:$st($d)';
  }
}
