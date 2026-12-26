// lib/scoring.dart
// Pure-Dart Quran recitation alignment, deterministic Tajweed grading, and phonetic search.

import 'dart:async';
import 'dart:math';

import 'src/config.dart';
import 'src/core_types.dart';
import 'src/dictation/worker.dart';
import 'src/reference/quran_repository.dart';

export 'src/calibration.dart' show CalibrationProfile;
export 'src/config.dart'
    show
        RecitationSpeed,
        TajweedConfig,
        MatchingStrictness,
        MatchingPolicy,
        ReanchorPolicy,
        TrackerConfig;
export 'src/core_types.dart'
    show
        WordEvaluationVerdict,
        SkipReason,
        QuranTarteelLogLevel,
        QuranTarteelLog,
        QuranTarteelErrorCode,
        QuranTarteelException,
        PhoneticSymbols,
        QuranWordKey,
        QuranWordKeyX,
        PhonemeSpan,
        TokenNeuralAcoustics,
        TranscriptionResult;
export 'src/dictation/worker.dart'
    show
        AyahCompletionReason,
        RecitationEvent,
        WordEvent,
        WordPlacementEvent,
        WordVerdictEvent,
        AyahCompletedEvent,
        TrackCompletedEvent,
        AutoReanchorEvent;
export 'src/reference/quran_repository.dart' show QuranRepository, QuranTrack;
export 'src/reference/words_phonemes_loader.dart'
    show WordTajweedRule, ComposedWord, QuranVerse;
export 'src/search/voice_search.dart'
    show AyahSearchMatch, VoiceSearchResult, VoiceSearchController;
export 'src/tajweed/tajweed_types.dart'
    show
        TajweedRuleType,
        TajweedDurationStatus,
        AcousticThreshold,
        TajweedRule,
        MaddRule,
        MushaddadGhunnahRule,
        ShaddahRule,
        QalqalahRule,
        PlainLetterRule,
        TajweedRuleFactory,
        ErrorCategory,
        SpeechErrorType,
        AlignmentOp,
        PhonemeGroupAlignment,
        PhoneticSpan,
        ReciterError;

/// Standalone Quran recitation evaluator and scoring system.
///
/// Consumes [TranscriptionResult]s (from `quranlab_tajweedformer` via
/// `TajweedTakeDecoder` or any compatible ASR source), aligns phonemes using
/// DTW in a background isolate, evaluates deterministic Tajweed rules, and emits
/// ordered [RecitationEvent]s on [onEvent].
class QuranScorer {
  final QuranRepository repository;
  late final PhonemeAlignmentIsolate _isolate =
      PhonemeAlignmentIsolate(onEvent: _handleWorkerEvent);

  TrackerConfig _config;
  bool _isTajweed;
  bool _isInitialized = false;
  Future<void>? _initFuture;
  bool _isDisposed = false;
  int _activeTrackId = 0;
  QuranTrack? _activeTrack;
  int? _lastStreamEpoch;
  bool _pendingNewSegment = false;
  int _currentSegmentId = 0;
  int _targetEpoch = 0;
  int _confirmedTrimCharOffset = 0;

  /// Whether whispered letters are read. It stays the same during a stream, so
  /// that the offsets keep their meaning.
  bool _readsWhispers = false;
  (int surah, int ayah)? _activeAyahKey;
  (int surah, int ayah)? _lastCompletedAyahKey;
  bool _currentAyahHadSkippedWords = false;
  bool _trackCompleted = false;

  final StreamController<RecitationEvent> _eventController =
      StreamController<RecitationEvent>.broadcast();
  final StreamController<QuranTarteelLog> _logController =
      StreamController<QuranTarteelLog>.broadcast();

  /// Single ordered broadcast stream of [RecitationEvent]s
  /// ([WordPlacementEvent], [WordVerdictEvent], [AutoReanchorEvent],
  /// [AyahCompletedEvent], [TrackCompletedEvent]).
  Stream<RecitationEvent> get onEvent => _eventController.stream;

  /// Broadcast stream of opt-in diagnostic logs emitted when
  /// `config.enableDebugLogs` is `true`.
  Stream<QuranTarteelLog> get onLog => _logController.stream;

  TrackerConfig get config => _config;
  TajweedConfig get tajweedConfig => _config.tajweed;
  QuranTrack? get activeTrack => _activeTrack;
  int get activeTrackId => _activeTrackId;
  bool get isTajweed => _isTajweed;
  bool get isInitialized => _isInitialized;
  bool get isDisposed => _isDisposed;

  QuranScorer({
    required this.repository,
    TrackerConfig config = const TrackerConfig(),
    bool isTajweed = true,
  })  : _config = config,
        _isTajweed = isTajweed;

  void _requireActive() {
    if (_isDisposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
  }

  /// Starts the background phoneme alignment isolate.
  ///
  /// [repository] must already be loaded with `words_phonemes.json`.
  Future<void> initialize() {
    _requireActive();
    if (_isInitialized) return Future.value();
    if (!repository.isLoaded) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    return _initFuture ??= _initializeImpl().whenComplete(() {
      _initFuture = null;
    });
  }

  Future<void> _initializeImpl() async {
    await _isolate.start();
    if (_isDisposed) {
      _isolate.stop();
      return;
    }

    _isolate.send(UpdateTrackerConfigCommand(config: _config));
    _isolate.send(SetTajweedModeCommand(isTajweed: _isTajweed));

    _isInitialized = true;
    _emitLog(
      QuranTarteelLogLevel.info,
      'Scorer',
      () => '• Init ${_configSummary()}',
    );
  }

  String _configSummary() {
    final tj = _config.tajweed;
    final checks = [
      if (tj.checkMadd) 'madd',
      if (tj.checkTashkeel) 'tashkeel',
      if (tj.checkGhunnah) 'ghunnah',
      if (tj.checkShaddah) 'shaddah',
      if (tj.checkQalqalah)
        'qalqalah(${tj.qalqalahTau?.toStringAsFixed(3) ?? "null"})',
      if (tj.checkLetterSwap) 'swap',
      if (tj.checkPlainLetters) 'plain',
    ];
    final tjPart =
        (!_isTajweed || checks.isEmpty) ? 'off' : checks.join(',');
    return 'mode=${_config.matchingStrictness.name} '
        'speed=${_config.recitationSpeed.name} '
        'reanchor=${_config.enableAutoReanchor} '
        'tj=$tjPart';
  }

  void _emitPublic(RecitationEvent event) {
    if (!_eventController.isClosed) {
      _eventController.add(event);
    }
  }

  /// Resolves a track-local [wordIndex] (`wordIndex` / `newWordIndex`) to its
  /// canonical 1-based [QuranWordKey] in [activeTrack].
  /// Pass [trackId] (from the event) to return `null` if the active track has
  /// already changed.
  QuranWordKey? keyOf(int wordIndex, {int? trackId}) {
    if (trackId != null && trackId != _activeTrackId) return null;
    final keys = _activeTrack?.wordKeys;
    if (keys == null || wordIndex < 0 || wordIndex >= keys.length) return null;
    return keys[wordIndex];
  }

  bool _isStale(int targetEpoch, int trackId) =>
      targetEpoch != _targetEpoch || trackId != _activeTrackId;

  void _resetProgress() {
    _activeAyahKey = null;
    _lastCompletedAyahKey = null;
    _currentAyahHadSkippedWords = false;
    _trackCompleted = false;
  }

  void _trackAyahProgress(
    QuranWordKey key,
    int eventSeq,
    int targetEpoch, {
    required bool hadSkip,
  }) {
    final ayahKey = (key.surah, key.ayah);
    if (_activeAyahKey == null) {
      _activeAyahKey = ayahKey;
      _currentAyahHadSkippedWords = hadSkip;
    } else if (_activeAyahKey != ayahKey) {
      if (_lastCompletedAyahKey != _activeAyahKey) {
        final done = _activeAyahKey!;
        _emitPublic(AyahCompletedEvent(
          surah: done.$1,
          ayah: done.$2,
          reason: AyahCompletionReason.nextAyahStarted,
          hadSkippedWords: _currentAyahHadSkippedWords,
          eventSeq: eventSeq,
          targetEpoch: targetEpoch,
        ));
      }
      _lastCompletedAyahKey = null;
      _activeAyahKey = ayahKey;
      _currentAyahHadSkippedWords = hadSkip;
    } else if (hadSkip) {
      _currentAyahHadSkippedWords = true;
    }
  }

  void _handleWorkerEvent(IsolateEvent event) {
    if (_isDisposed) return;
    switch (event) {
      case WordPlacementEvent():
        if (_isStale(event.targetEpoch, event.trackId)) return;
        _emitPublic(event);
        final key = keyOf(event.wordIndex);
        if (key != null) {
          _trackAyahProgress(
            key,
            event.eventSeq,
            event.targetEpoch,
            hadSkip: event.isStructuralSkip,
          );
        }
      case WordVerdictEvent():
        if (_isStale(event.targetEpoch, event.trackId)) return;
        _emitPublic(event);
      case AutoReanchorEvent():
        if (_isStale(event.targetEpoch, event.trackId)) return;
        final key = keyOf(event.newWordIndex);
        if (key != null) {
          final newAyah = (key.surah, key.ayah);
          if (_lastCompletedAyahKey == newAyah) _lastCompletedAyahKey = null;
          _activeAyahKey = newAyah;
          _currentAyahHadSkippedWords = false;
        }
        _trackCompleted = false;
        _emitPublic(event);
      case AyahCompletedEvent() || TrackCompletedEvent():
        break; // Emitted only by QuranScorer, never by the worker.
      case StreamFinalizedEvent():
        if (_isStale(event.targetEpoch, event.trackId)) return;
        final key = keyOf(event.lastWordIndex);
        if (key != null) {
          final next = keyOf(event.lastWordIndex + 1);
          final isAyahEnd = next == null ||
              next.surah != key.surah ||
              next.ayah != key.ayah;
          final ayahKey = (key.surah, key.ayah);
          if (isAyahEnd && _lastCompletedAyahKey != ayahKey) {
            _lastCompletedAyahKey = ayahKey;
            _emitPublic(AyahCompletedEvent(
              surah: key.surah,
              ayah: key.ayah,
              reason: AyahCompletionReason.streamFinal,
              hadSkippedWords: _currentAyahHadSkippedWords,
              eventSeq: event.eventSeq,
              targetEpoch: event.targetEpoch,
            ));
          }
        }
        final track = _activeTrack;
        if (!_trackCompleted &&
            track != null &&
            event.lastWordIndex == track.wordCount - 1) {
          _trackCompleted = true;
          _emitPublic(TrackCompletedEvent(
            trackId: event.trackId,
            lastWordIndex: event.lastWordIndex,
            eventSeq: event.eventSeq,
            targetEpoch: event.targetEpoch,
          ));
        }
      case BufferTrimmedEvent():
        if (event.segmentEpoch == _currentSegmentId &&
            event.trimmedCharOffset > _confirmedTrimCharOffset) {
          _confirmedTrimCharOffset = event.trimmedCharOffset;
        }
      case DebugLogEvent(:final entry):
        if (!_logController.isClosed) _logController.add(entry);
      case IsolateErrorEvent(:final error, :final stackTrace):
        if (!_eventController.isClosed) {
          _eventController.addError(error, stackTrace);
        }
    }
  }

  void _emitLog(
    QuranTarteelLogLevel level,
    String tag,
    String Function() build,
  ) {
    if (!_config.enableDebugLogs || _logController.isClosed) return;
    _logController.add(QuranTarteelLog(level, tag, build()));
  }

  /// Loads an arbitrary contiguous [QuranTrack] into the alignment worker.
  void setTargetTrack(QuranTrack track, {int startWordIndex = 0}) {
    _requireActive();
    if (!_isInitialized) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    RangeError.checkValueInInterval(
      startWordIndex,
      0,
      track.wordCount,
      'startWordIndex',
    );

    _activeTrack = track;
    _activeTrackId++;
    _pendingNewSegment = true;
    _currentSegmentId++;
    _targetEpoch++;
    _confirmedTrimCharOffset = 0;
    _resetProgress();

    _isolate.send(
      LoadTrackCommand(
        trackId: _activeTrackId,
        fullPhonemes: track.fullPhonemes,
        boundaries: track.wordBoundaries,
        isTajweed: _isTajweed,
        startWordIndex: startWordIndex,
        targetEpoch: _targetEpoch,
        wordRules: track.wordRules,
        charRuleClasses: track.charRuleClasses,
        wordForms: track.wordForms,
        stopWords: {
          for (int i = 0; i < track.wordCount; i++)
            if (i + 1 == track.wordCount ||
                track.wordKeys[i + 1].ayah != track.wordKeys[i].ayah)
              i,
        },
      ),
    );
  }

  /// Loads a contiguous range `[start, end]` of 1-based [QuranWordKey]s.
  void setTargetRange(
    QuranWordKey start,
    QuranWordKey end, {
    int startWordIndex = 0,
  }) =>
      setTargetTrack(
        repository.buildRangeTrack(start, end),
        startWordIndex: startWordIndex,
      );

  /// Loads 1-based [surahNumber] starting at [startGlobalWord].
  void setTargetSurah(int surahNumber, {int startGlobalWord = 0}) =>
      setTargetTrack(
        repository.buildSurahTrack(surahNumber),
        startWordIndex: startGlobalWord,
      );

  /// Targets 1-based `(surahNumber, ayahNumber)`.
  void setTargetAyah(int surahNumber, int ayahNumber) =>
      setTargetWord((surah: surahNumber, ayah: ayahNumber, word: 1));

  /// Targets 1-based [QuranWordKey] (`surah:ayah:word`).
  /// Jumps within [activeTrack] when present; otherwise loads that surah's track.
  void setTargetWord(QuranWordKey key) {
    final idx = _activeTrack?.wordKeys.indexOf(key) ?? -1;
    if (idx >= 0) {
      jumpToWord(idx);
    } else {
      setTargetSurah(
        key.surah,
        startGlobalWord:
            repository.wordOffsetInSurah(key.surah, key.ayah, key.word),
      );
    }
  }

  /// Seeks alignment cursor within the active track to [wordIndex].
  void jumpToWord(int wordIndex) {
    _requireActive();
    if (!_isInitialized) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    _pendingNewSegment = true;
    _currentSegmentId++;
    _targetEpoch++;
    _confirmedTrimCharOffset = 0;
    _resetProgress();
    _isolate.send(JumpToWordCommand(wordIndex: wordIndex, targetEpoch: _targetEpoch));
  }

  /// Feeds a cumulative partial or final [TranscriptionResult] into alignment.
  void feedTranscript(TranscriptionResult result) {
    _requireActive();
    if (!_isInitialized) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }

    final bool epochChanged =
        _lastStreamEpoch != null && result.streamEpoch != _lastStreamEpoch;
    final bool isNewSegment = _pendingNewSegment || epochChanged;
    if (isNewSegment) {
      if (epochChanged && !_pendingNewSegment) {
        _currentSegmentId++;
      }
      _confirmedTrimCharOffset = 0;
      _readsWhispers = _config.policy.maxConsonantEdits > 0;
    }
    _lastStreamEpoch = result.streamEpoch;

    final int maxCount = min(result.tokens.length, result.timestamps.length);
    final bool hasStateSignal =
        result.isFinal || !result.speech || isNewSegment;
    if (maxCount == 0) {
      if (hasStateSignal) _sendEmptyStateUpdate(result, isNewSegment);
      return;
    }

    final bool needTimingArrays = _isTajweed;

    final StringBuffer textBuf = StringBuffer();
    final List<double> timestamps = [];
    final List<TokenNeuralAcoustics> acoustics = [];
    final List<int>? tokenIndices = needTimingArrays ? [] : null;
    final List<double>? sendTokenStarts = needTimingArrays ? [] : null;
    final List<double>? sendTokenEnds = needTimingArrays ? [] : null;

    int filteredTokIdx = 0;
    for (int i = 0; i < maxCount; i++) {
      final String tok = result.tokens[i];
      if (PhoneticSymbols.isControlToken(tok)) continue;

      final double endTs = result.timestamps[i];
      final double dur =
          i < result.durations.length ? max(0.0, result.durations[i]) : 0.0;
      final TokenNeuralAcoustics ac = i < result.neuralAcoustics.length
          ? result.neuralAcoustics[i]
          : const TokenNeuralAcoustics();
      for (final (letter, start, end, sound) in [
        if (_readsWhispers)
          for (final w in ac.whisperedBefore)
            (
              w.token,
              endTs + w.start,
              endTs + w.end,
              // No qalqalah was measured, so none is waited for.
              const TokenNeuralAcoustics(
                isWhispered: true,
                hasQalqalahGap: true,
              ),
            ),
        (tok, max(0.0, endTs - dur), endTs, ac),
      ]) {
        textBuf.write(letter);
        // Expand per char so multi-char tokens (aa/ii/uu) stay 1:1 with fullText.
        for (int c = 0; c < letter.length; c++) {
          timestamps.add(end);
          acoustics.add(sound);
          tokenIndices?.add(filteredTokIdx);
        }
        sendTokenStarts?.add(start);
        sendTokenEnds?.add(end);
        filteredTokIdx++;
      }
    }
    if (timestamps.isEmpty) {
      if (hasStateSignal) _sendEmptyStateUpdate(result, isNewSegment);
      return;
    }

    final String fullText = textBuf.toString();
    final int baseOffset =
        (!isNewSegment && _confirmedTrimCharOffset <= fullText.length)
            ? _confirmedTrimCharOffset
            : 0;
    final String sendText =
        baseOffset > 0 ? fullText.substring(baseOffset) : fullText;
    final List<double> sendTimestamps =
        baseOffset > 0 ? timestamps.sublist(baseOffset) : timestamps;
    final List<TokenNeuralAcoustics> sendAcoustics =
        baseOffset > 0 ? acoustics.sublist(baseOffset) : acoustics;
    final List<int>? sendTokenIndices = tokenIndices == null
        ? null
        : (baseOffset > 0 ? tokenIndices.sublist(baseOffset) : tokenIndices);

    _pendingNewSegment = false;
    _isolate.send(
      SyncStreamCommand(
        asrText: sendText,
        baseCharOffset: baseOffset,
        segmentId: _currentSegmentId,
        timestamps: sendTimestamps,
        isNewSegment: isNewSegment,
        isFinal: result.isFinal,
        neuralAcoustics: sendAcoustics,
        charTokenIndices: sendTokenIndices,
        tokenStarts: sendTokenStarts,
        tokenEnds: sendTokenEnds,
        speech: result.speech,
      ),
    );
  }

  void _sendEmptyStateUpdate(TranscriptionResult result, bool isNewSegment) {
    _pendingNewSegment = false;
    _isolate.send(
      SyncStreamCommand(
        asrText: '',
        baseCharOffset: _confirmedTrimCharOffset,
        segmentId: _currentSegmentId,
        timestamps: const [],
        isNewSegment: isNewSegment,
        isFinal: result.isFinal,
        isEmptyStateUpdate: !isNewSegment,
        speech: result.speech,
      ),
    );
  }

  /// Starts a new ASR stream segment without losing committed Surah word progress.
  void resetBuffer() {
    _requireActive();
    _pendingNewSegment = true;
    _currentSegmentId++;
    _confirmedTrimCharOffset = 0;
  }

  /// Toggles Tajweed evaluation mode at runtime.
  void setTajweedMode(bool active) {
    _requireActive();
    _isTajweed = active;
    if (_isInitialized) {
      _isolate.send(SetTajweedModeCommand(isTajweed: active));
    }
  }

  /// Updates alignment, speed, and Tajweed policies at runtime.
  void updateConfig(TrackerConfig newConfig) {
    _requireActive();
    final bool changed = newConfig != _config;
    _config = newConfig;
    if (_isInitialized) {
      _isolate.send(UpdateTrackerConfigCommand(config: newConfig));
    }
    if (changed && _config.enableDebugLogs) {
      _emitLog(
        QuranTarteelLogLevel.info,
        'Scorer',
        () => '• Config ${_configSummary()}',
      );
    }
  }

  /// Updates active Tajweed rule checks and calibrated thresholds at runtime.
  void updateTajweedConfig(TajweedConfig newTajweedConfig) {
    _requireActive();
    _config = _config.copyWith(tajweed: newTajweedConfig);
    if (_isInitialized) {
      _isolate.send(UpdateTrackerConfigCommand(config: _config));
    }
  }

  /// Terminates the alignment isolate and closes output streams.
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _isInitialized = false;

    _isolate.stop();

    if (!_eventController.isClosed) {
      _eventController.close();
    }
    if (!_logController.isClosed) {
      _logController.close();
    }
  }
}
