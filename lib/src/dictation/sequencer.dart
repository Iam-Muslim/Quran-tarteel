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

  /// Consonants that must match in a row before tracking goes back: two short
  /// words are found by chance in what is read next.
  static const int _minLookbackCons = 6;

  final void Function(IsolateEvent event) onEvent;

  int trackId = 0;
  List<int> wordBoundaries = [];
  String fullPhonemes = '';
  bool isTajweed = false;
  List<List<WordTajweedRule>>? trackWordRules;
  List<int>? trackCharRuleClasses;
  List<List<ComposedWord>>? trackWordForms;
  Set<int> _stopWords = const {};

  String currentSegmentAsrText = '';
  List<double> currentSegmentTimestamps = [];
  List<TokenNeuralAcoustics> currentSegmentNeuralAcoustics = [];
  List<int> currentSegmentCharTokenIndices = [];
  List<double> currentSegmentTokenStarts = [];
  List<double> currentSegmentTokenEnds = [];
  int asrCharAnchor = 0;
  int _trimmedOffset = 0;
  int _activeSegmentId = 0;
  int _targetEpoch = 0;
  int _eventSeq = 0;
  int _lastReanchorAttemptOffset = -1;
  int _lastReanchorAttemptLen = -1;

  /// The last global jump, or its undo when [from] is after [to].
  ({int from, int to})? _lastJump;

  int targetWordCursor = 0;
  final Map<int, WordEvaluationVerdict> _committedVerdicts = {};
  final Map<int, int> _wordGenerations = {};
  final Map<int, int> _wordRevisions = {};

  /// Committed words with a check that needs sound not heard yet; graded again
  /// on every sync and corrected with a verdict of a higher `revision`.
  final List<({int wordId, int asrStart, VariantMatchResult match, int errors})>
      _undecided = [];
  bool _isFinal = false;
  bool _speech = false;
  bool _stopped = false;

  /// The last token heard before each silent chunk.
  final Set<int> _silentAfter = {};
  // Where the text ended when speech stopped.
  final Set<int> _stops = {};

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

  void _rebuildTajweedEngine([TajweedConfig? tajweed]) {
    _tajweedEngine = TajweedEngine(
      config: tajweed ?? config.tajweed,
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
    currentSegmentTokenStarts = [];
    currentSegmentTokenEnds = [];
    asrCharAnchor = 0;
    _trimmedOffset = 0;
    _undecided.clear();
    _resetReanchorAttempt();
    _speech = _stopped = false;
    _silentAfter.clear();
    _stops.clear();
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
    _wordRevisions.removeWhere((w, _) => w >= fromWordIndex);
    _undecided.removeWhere((p) => p.wordId >= fromWordIndex);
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
    _stopWords = cmd.stopWords;

    _committedVerdicts.clear();
    _wordGenerations.clear();
    _wordRevisions.clear();
    _lastJump = null;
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
    _lastJump = null;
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
    // One silent chunk also shows up inside a long Madd, two in a row do not.
    _stopped = _isFinal || !(_speech || cmd.speech);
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
      currentSegmentTokenStarts = cmd.tokenStarts ?? [];
      currentSegmentTokenEnds = cmd.tokenEnds ?? [];
    }
    if (!_speech) {
      _silentAfter.add(currentSegmentTokenEnds.length - 1);
      _stops.add(_trimmedOffset + currentSegmentAsrText.length);
    }
    _regradeUndecided();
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

  /// With [gapEnd], the word is looked for only before the word found there.
  VariantMatchResult? _matchWordSlice(
    int wordIndex,
    int asrOffset, {
    required bool strictSkip,
    int? gapEnd,
  }) {
    final bool inGap = gapEnd != null;
    final range = _wordRefRange(wordIndex);
    return VariantWordMatcher.matchWithForms(
      matcher: _matcher,
      fullPhonemes: fullPhonemes,
      wordForms: trackWordForms,
      config: config,
      isTajweed: _isTajweedActive,
      wordIndex: wordIndex,
      asrText: currentSegmentAsrText.substring(0, gapEnd),
      asrTimestamps: currentSegmentTimestamps,
      asrAcoustics: currentSegmentNeuralAcoustics,
      refStart: range.start,
      refEnd: range.end,
      asrOffset: asrOffset,
      strictSkip: strictSkip,
      isFinal: inGap || _stopped,
      speech: !inGap && _speech,
      inGap: inGap,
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

  /// Grades [matchInfo] at [anchorOffset], and keeps the word for another look
  /// while one of its checks is undecided.
  List<ReciterError>? _gradeWord(
    int w,
    int anchorOffset,
    VariantMatchResult matchInfo,
  ) {
    final result = matchInfo.result;
    if (!_isTajweedActive || result.trace.isEmpty) return null;
    final List<ReciterError>? errors;
    final bool undecided;
    try {
      (:errors, :undecided) = _tajweedEngine.evaluateWord(
        wordId: w,
        trace: result.trace,
        fullPhonemes: fullPhonemes,
        wordBoundaries: wordBoundaries,
        currentAsrText: currentSegmentAsrText.substring(anchorOffset),
        trackingAcoustics: currentSegmentNeuralAcoustics.sublist(
          min(anchorOffset, currentSegmentNeuralAcoustics.length),
        ),
        charTokenIndices: currentSegmentCharTokenIndices.sublist(
          min(anchorOffset, currentSegmentCharTokenIndices.length),
        ),
        tokenStarts: currentSegmentTokenStarts,
        tokenEnds: currentSegmentTokenEnds,
        tokensConsumed: result.tokensConsumed,
        expectedWordRules: _expectedWordRules(w, matchInfo),
        charRuleClasses: trackCharRuleClasses,
        variantForm: matchInfo.variantForm,
        variantClasses: matchInfo.variantClasses,
        variantIndex: matchInfo.variantIndex,
        silentAfter: _silentAfter,
        endsAyah: _stopWords.contains(w),
      );
    } catch (e, stack) {
      // A word that cannot be graded is reported, and still tracked.
      onEvent(IsolateErrorEvent(e, stack));
      if (e is! QuranTarteelException ||
          e.code != QuranTarteelErrorCode.missingCalibrationThreshold) {
        return null;
      }
      // Without its threshold only the Qalqalah check is left out.
      _rebuildTajweedEngine(
        _tajweedEngine.config.copyWith(checkQalqalah: false),
      );
      return _gradeWord(w, anchorOffset, matchInfo);
    }
    if (undecided && !_isFinal) {
      _undecided.add((
        wordId: w,
        asrStart: _trimmedOffset + anchorOffset,
        match: matchInfo,
        errors: errors?.length ?? 0,
      ));
    }
    return errors;
  }

  void _regradeUndecided() {
    final waiting = [..._undecided];
    _undecided.clear();
    for (final p in waiting) {
      final int anchorOffset = p.asrStart - _trimmedOffset;
      final heard = p.match.result;
      if (anchorOffset < 0 ||
          anchorOffset + heard.tokensConsumed > currentSegmentAsrText.length ||
          !currentSegmentAsrText.startsWith(
            heard.cleanAsr,
            anchorOffset + heard.matchStart,
          )) {
        continue;
      }
      final errors = _gradeWord(p.wordId, anchorOffset, p.match);
      if (errors == null || errors.length <= p.errors) continue;
      final int revision = _wordRevisions.update(
        p.wordId,
        (r) => r + 1,
        ifAbsent: () => 2,
      );
      _log(
        () => '⚠ w${p.wordId} rev=$revision [${errors.map(_tjErr).join(',')}]',
        level: QuranTarteelLogLevel.warning,
      );
      _committedVerdicts[p.wordId] = WordEvaluationVerdict.tajweedWarning;
      _emitVerdict(
        p.wordId,
        _wordGenerations[p.wordId]!,
        false,
        WordEvaluationVerdict.tajweedWarning,
        heard.cleanAsr,
        _getWordReference(p.wordId),
        variantIndex: p.match.variantIndex,
        revision: revision,
        errors: errors,
      );
    }
  }

  void _commitGreenAtAnchor(
    int w,
    int anchorOffset,
    VariantMatchResult matchInfo,
  ) {
    final prev = _committedVerdicts[w];
    if (prev != null && prev != WordEvaluationVerdict.skipped) return;
    final int generation = _wordGenerations.putIfAbsent(w, () => 1);
    final result = matchInfo.result;
    final tajweedErrors = _gradeWord(w, anchorOffset, matchInfo);
    final String refText = _getWordReference(w);

    final verdict = tajweedErrors == null
        ? WordEvaluationVerdict.correct
        : WordEvaluationVerdict.tajweedWarning;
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
  }

  void _commitSkippedAndAnchor({
    required int startWord,
    required int anchorWord,
    required int gapStart,
    required int gapEnd,
    required VariantMatchResult anchorMatch,
    required String? skip0RejectReason,
  }) {
    int from = gapStart;
    String skippedSlice = currentSegmentAsrText.substring(from, gapEnd);
    for (int w = startWord; w < anchorWord; w++) {
      // The words around the gap are known now: what was heard in it is matched
      // once more, so that one bad word does not turn the next one red too.
      // Exact matching only takes a word that ends where the reader stopped.
      VariantMatchResult? heard;
      for (final int end in config.policy.maxConsonantEdits > 0
          ? [gapEnd]
          : _stops.map((s) => s - _trimmedOffset)) {
        if (heard != null || end <= from || end > gapEnd) continue;
        heard = _matchWordSlice(w, from, strictSkip: false, gapEnd: end);
        if (config.policy.maxConsonantEdits == 0 &&
            heard?.result.tokensConsumed != end - from) {
          heard = null;
        }
      }
      if (heard != null) {
        _commitGreenAtAnchor(w, from, heard);
        from += heard.result.tokensConsumed;
        skippedSlice = currentSegmentAsrText.substring(from, gapEnd);
        continue;
      }
      _commitSkipped(
        w,
        matchedWordIndex: anchorWord,
        matchedAsr: anchorMatch.result.cleanAsr,
        asrSkipped: skippedSlice,
        rejectReason: w == startWord ? skip0RejectReason : null,
      );
      skippedSlice = '';
    }
    _commitGreenAtAnchor(anchorWord, gapStart, anchorMatch);
    asrCharAnchor = gapStart + anchorMatch.result.tokensConsumed;
    targetWordCursor = anchorWord + 1;
  }

  /// Whether the next word follows [w] at once, and further words too until
  /// [minCons] consonants are heard or the reader stops.
  bool _confirmChainAfter(int w, int nextAsrOffset, [int minCons = 0]) {
    final int checkWord = w + 1;
    if (checkWord >= _wordCount || nextAsrOffset >= currentSegmentAsrText.length) {
      return false;
    }
    final nextRes = _matchWordSlice(
      checkWord,
      nextAsrOffset,
      strictSkip: true,
    )?.result;
    if (nextRes == null || nextRes.tokensConsumed <= 0 || nextRes.matchStart > 2) {
      return false;
    }
    final int end = nextAsrOffset + nextRes.tokensConsumed;
    final int left = minCons - PhoneticSymbols.countConsonants(nextRes.cleanAsr);
    return left <= 0 ||
        (!_speech || _isFinal) && end >= currentSegmentAsrText.length ||
        _confirmChainAfter(checkWord, end, left);
  }

  VariantMatchResult? _matchConfirmedAnchor(
    int w, {
    required bool disallowSkippedCons,
    int minCons = 0,
  }) {
    final anchorInfo = _matchWordSlice(w, asrCharAnchor, strictSkip: true);
    final anchorRes = anchorInfo?.result;
    if (anchorRes == null || anchorRes.tokensConsumed <= 0) return null;
    // When m0 matched with edits or skipped prefix, only skip cursor if
    // the later word starts immediately at asrCharAnchor.
    if (disallowSkippedCons && anchorRes.skippedCons > 0) return null;

    final int afterK = asrCharAnchor + anchorRes.tokensConsumed;
    if (!_confirmChainAfter(
      w,
      afterK,
      minCons - PhoneticSymbols.countConsonants(anchorRes.cleanAsr),
    )) {
      return null;
    }
    return anchorInfo;
  }

  void _commitM0(int cursor, VariantMatchResult m0Info) {
    _commitGreenAtAnchor(cursor, asrCharAnchor, m0Info);
    asrCharAnchor += m0Info.result.tokensConsumed;
    targetWordCursor = cursor + 1;
    _resetReanchorAttempt();
  }

  /// The Madd that joins [w] to the next word is heard at its start, and lasts
  /// until the next letter or a silence: the word is not over before that.
  bool _isMaddStillHeld(int w, VariantMatchResult match) {
    if (!_speech ||
        _isFinal ||
        !isTajweed ||
        !config.tajweed.checkMadd ||
        asrCharAnchor + match.result.tokensConsumed <
            currentSegmentAsrText.length) {
      return false;
    }
    final classes =
        match.variantForm != null ? match.variantClasses : trackCharRuleClasses;
    final int end = match.variantForm?.length ?? _wordRefRange(w).end;
    final int cls =
        classes == null || end > classes.length ? 0 : classes[end - 1];
    final rules = _expectedWordRules(w, match);
    return cls > 0 &&
        cls <= rules.length &&
        rules[cls - 1].ruleId == TajweedRuleType.maddMonfasel.ruleId;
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
      // After the last word, only a jump can still be undone.
      final bool canReanchor = config.enableAutoReanchor &&
          (!atEnd ||
              config.reanchor.allowBackward ||
              canLookback && _lastJump != null);
      if (atEnd && !canLookback && !canReanchor) break;

      VariantMatchResult? m0Info = atEnd
          ? null
          : _matchWordSlice(cursor, asrCharAnchor, strictSkip: false);
      String? skip0RejectReason =
          m0Info == null ? _matcher.lastRejectReason : null;
      final m0 = m0Info?.result;
      VariantMatchResult? waiting;
      // A word of one or two consonants is also found inside other words: after
      // skipped letters it counts once the next word follows, or at a stop. A
      // jump may land up to two consonants before its word.
      if (m0 != null &&
          m0.skippedCons > (_lastJump?.to == cursor ? 2 : 0) &&
          PhoneticSymbols.countConsonants(m0.cleanAsr) <= 2 &&
          _speech &&
          !_isFinal &&
          cursor + 1 < wordCount &&
          !_confirmChainAfter(cursor, asrCharAnchor + m0.tokensConsumed)) {
        waiting = m0Info;
        m0Info = null;
        skip0RejectReason = 'waitingNextWord';
      }
      final bool m0ExactCons = m0Info != null &&
          m0Info.result.consEdits == 0 &&
          m0Info.result.skippedCons == 0;
      if (m0ExactCons) {
        if (_isMaddStillHeld(cursor, m0Info)) break;
        _commitM0(cursor, m0Info);
        continue;
      }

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
        // Much more was heard than the words left out. Unless the last word was
        // read again, an ayah was left out: that is found by a reanchor.
        if (canReanchor &&
            anchorInfo.result.skippedCons >
                PhoneticSymbols.countConsonants(
                      fullPhonemes,
                      wordBoundaries[cursor],
                      wordBoundaries[w],
                    ) +
                    4) {
          final again = cursor == 0
              ? null
              : _matchWordSlice(cursor - 1, asrCharAnchor, strictSkip: true);
          if (again == null ||
              again.result.tokensConsumed > anchorInfo.result.matchStart) {
            continue;
          }
        }

        // The short word that waited was read if a later word is heard after it.
        if (waiting != null &&
            anchorInfo.result.matchStart >= waiting.result.tokensConsumed) {
          _commitM0(cursor, waiting);
        } else {
          _commitSkippedAndAnchor(
            startWord: cursor,
            anchorWord: w,
            gapStart: asrCharAnchor,
            gapEnd: asrCharAnchor + anchorInfo.result.matchStart,
            anchorMatch: anchorInfo,
            skip0RejectReason: skip0RejectReason,
          );
        }
        committed = true;
        _resetReanchorAttempt();
        break;
      }

      if (committed) continue;

      bool lookedBack = false;
      if (canLookback) {
        final jump = _lastJump;
        // The place whose first word is heard first, the nearest of equals.
        VariantMatchResult? back;
        int w = cursor;
        for (final int place in [
          for (int n = 1; n <= maxLookbackWords && n <= cursor; n++)
            if (lookbackTargets.contains(_committedVerdicts[cursor - n]))
              cursor - n,
          // A jump just made is undone if the reader is still where it left.
          if (jump != null &&
              jump.from < jump.to &&
              cursor - jump.to <= maxLookbackWords)
            for (
              int n = 0;
              n <= maxLookbackWords && n <= jump.from;
              n++
            )
              jump.from - n,
        ]) {
          final bool strictLookback =
              _committedVerdicts[place] == WordEvaluationVerdict.correct;
          final anchorInfo = _matchConfirmedAnchor(
            place,
            disallowSkippedCons: m0Info != null || strictLookback,
            minCons: _minLookbackCons,
          );
          if (anchorInfo != null &&
              (back == null ||
                  anchorInfo.result.matchStart < back.result.matchStart)) {
            back = anchorInfo;
            w = place;
          }
        }
        for (int f = maxLookaheadWords + 1;
            back != null && f <= maxLookbackWords && cursor + f < wordCount;
            f++) {
          if (_matchConfirmedAnchor(cursor + f, disallowSkippedCons: true) !=
              null) {
            back = null;
          }
        }
        if (back != null) {
          final newGenerations = _invalidateFrom(w);
          _log(
            () => '↻ Lookback $cursor->$w',
            level: QuranTarteelLogLevel.info,
          );
          _emitReanchor(
            previousWordIndex: cursor,
            newWordIndex: w,
            editDistance: 0,
            probeOffset: back.result.matchStart,
            newGenerations: newGenerations,
          );
          _commitM0(w, back);
          if (jump != null && jump.from < jump.to && w <= jump.from) {
            _lastJump = (from: jump.to, to: w);
          }
          lookedBack = true;
        }
      }
      if (lookedBack) continue;

      if (m0Info != null) {
        if (_isMaddStillHeld(cursor, m0Info)) break;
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
      // A word still waiting for its grade stays in the window.
      final int trim = _undecided.fold(
        asrCharAnchor - _slidingWindowCushion,
        (int t, p) => min(t, p.asrStart - _trimmedOffset),
      );
      if (trim > 0 && trim <= currentSegmentAsrText.length) {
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

    final jump = _lastJump;
    final int near = config.policy.lookbackTargetVerdicts.isEmpty
        ? 0
        : config.policy.maxLookbackWords;
    // Where the reader was before the jump. It is kept until they have clearly
    // read on, so that a slip into a similar ayah can be undone.
    final int home = jump != null &&
            near > 0 &&
            jump.from < jump.to &&
            targetWordCursor - jump.to <= 4 * near
        ? jump.from
        : targetWordCursor;
    final String rawQuery = currentSegmentAsrText.substring(asrCharAnchor);
    final result = AutoReanchorFinder.findReanchor(
      rawQuery: rawQuery,
      fullPhonemes: fullPhonemes,
      wordBoundaries: wordBoundaries,
      wordCount: _wordCount,
      targetWordCursor: targetWordCursor,
      minWordIndex: home,
      config: config,
    );

    if (result == null) return;

    final int candidateOffset = asrCharAnchor + result.probeOffset;
    // The probe may start inside a word, or with words the model misheard: land
    // on the first one that is heard, not on a later repeat of it.
    int? startOf(int w) => w < _wordCount
        ? _matchWordSlice(w, candidateOffset, strictSkip: false)
            ?.result
            .matchStart
        : null;
    int verifiedWord = result.wordIndex;
    int? here;
    while ((here = startOf(verifiedWord)) == null) {
      if (++verifiedWord > result.wordIndex + 3) return;
    }
    final int? next = startOf(verifiedWord + 1);
    if (next != null && next < here!) verifiedWord++;
    if (verifiedWord == targetWordCursor) return;
    // Back to that place or after it, never into the words read since the jump.
    if (jump != null &&
        !config.reanchor.allowBackward &&
        verifiedWord < targetWordCursor &&
        verifiedWord >= jump.to) {
      return;
    }
    // After an undo, no jump to the same place until the reader has read on.
    if (jump != null &&
        jump.from > jump.to &&
        targetWordCursor - jump.to <= near &&
        (verifiedWord - jump.from).abs() <= near) {
      return;
    }

    final int oldCursor = targetWordCursor;
    asrCharAnchor = candidateOffset;
    targetWordCursor = verifiedWord;
    _lastJump = jump != null && home < oldCursor && verifiedWord <= home + near
        ? (from: jump.to, to: verifiedWord)
        : verifiedWord > home
            ? (from: home, to: verifiedWord)
            : null;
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
