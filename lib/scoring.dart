// lib/scoring.dart
// Pure-Dart Quran recitation alignment, deterministic Tajweed grading, and phonetic search.

import 'dart:async';
import 'dart:math';

import 'src/config.dart';
import 'src/core_types.dart';
import 'src/dictation/worker.dart';
import 'src/reference/quran_repository.dart';
import 'src/reference/words_phonemes_loader.dart';

export 'src/calibration.dart'
    show CalibrationProfile, SiteErrorClass, SiteCalibration;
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
        QuranTarteelLogLevel,
        QuranTarteelLog,
        QuranTarteelErrorCode,
        QuranTarteelException,
        QuranCoordinate,
        PhoneticSymbols,
        TokenNeuralAcoustics,
        AcousticHeadWindow,
        TranscriptionResult;
export 'src/dictation/worker.dart'
    show WordEvaluationVerdict, WordMatchedEvent, AutoReanchorEvent;
export 'src/reference/quran_repository.dart' show QuranRepository;
export 'src/reference/words_phonemes_loader.dart'
    show WordTajweedRule, ComposedWord, QuranVerse, ContinuousQuranWord;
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
/// [WordMatchedEvent] and [AutoReanchorEvent] streams.
class QuranScorer {
  final QuranRepository repository;
  late final PhonemeAlignmentIsolate _isolate =
      PhonemeAlignmentIsolate(onEvent: _handleWorkerEvent);

  TrackerConfig _config;
  bool _isTajweed;
  bool _isInitialized = false;
  Future<void>? _initFuture;
  bool _isDisposed = false;
  int _targetSurah = 0;
  int? _lastStreamEpoch;
  bool _pendingNewSegment = false;
  int _currentSegmentId = 0;
  int _targetEpoch = 0;
  int _confirmedTrimCharOffset = 0;

  final StreamController<WordMatchedEvent> _wordEventController =
      StreamController<WordMatchedEvent>.broadcast();
  final StreamController<AutoReanchorEvent> _autoReanchorController =
      StreamController<AutoReanchorEvent>.broadcast();
  final StreamController<QuranTarteelLog> _logController =
      StreamController<QuranTarteelLog>.broadcast();

  /// Broadcast stream of word-level verdicts (`correct`, `tajweedWarning`, `skipped`).
  Stream<WordMatchedEvent> get onWordEvaluated => _wordEventController.stream;

  /// Broadcast stream of unambiguous forward auto-reanchor jump events.
  Stream<AutoReanchorEvent> get onAutoReanchored =>
      _autoReanchorController.stream;

  /// Broadcast stream of opt-in diagnostic logs emitted when
  /// `config.enableDebugLogs` is `true`.
  Stream<QuranTarteelLog> get onLog => _logController.stream;

  TrackerConfig get config => _config;
  TajweedConfig get tajweedConfig => _config.tajweed;
  int get targetSurah => _targetSurah;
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

    _isolate.updateConfig(_config);
    _isolate.setTajweedMode(_isTajweed);

    _isInitialized = true;
    _emitLog(
      QuranTarteelLogLevel.info,
      'Scorer',
      () => 'Initialized (tajweed=$_isTajweed, '
          'speed=${_config.recitationSpeed.name}, '
          'strictness=${_config.matchingStrictness.name}, '
          'autoReanchor=${_config.enableAutoReanchor})',
    );
  }

  void _handleWorkerEvent(IsolateEvent event) {
    if (_isDisposed) return;
    switch (event) {
      case WordMatchedEvent():
        if (event.targetEpoch == _targetEpoch &&
            !_wordEventController.isClosed) {
          _wordEventController.add(event);
        }
      case AutoReanchorEvent():
        if (event.targetEpoch == _targetEpoch &&
            !_autoReanchorController.isClosed) {
          _autoReanchorController.add(event);
        }
      case BufferTrimmedEvent():
        if (event.segmentEpoch == _currentSegmentId &&
            event.trimmedCharOffset > _confirmedTrimCharOffset) {
          _confirmedTrimCharOffset = event.trimmedCharOffset;
        }
      case DebugLogEvent(:final entry):
        if (!_logController.isClosed) {
          _logController.add(entry);
        }
      case IsolateErrorEvent(:final error, :final stackTrace):
        if (!_wordEventController.isClosed) {
          _wordEventController.addError(error, stackTrace);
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

  /// Targets [surah] and optionally seeks to [ayah] / 0-based [wordIndex].
  void setTarget({
    required int surah,
    int? ayah,
    int? wordIndex,
  }) {
    _requireActive();
    if (ayah == null && wordIndex == null) {
      setTargetSurah(surah);
    } else if (wordIndex == null) {
      setTargetAyah(surah, ayah!);
    } else {
      setTargetWord(surah: surah, ayah: ayah ?? 1, wordIndex: wordIndex);
    }
  }

  /// Loads 1-based [surahNumber] into the alignment worker starting at [startGlobalWord].
  void setTargetSurah(
    int surahNumber, {
    int startGlobalWord = 0,
  }) {
    _requireActive();
    if (!_isInitialized || !repository.isLoaded) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }

    final words = repository.getSurahWords(surahNumber);
    RangeError.checkValueInInterval(
      startGlobalWord,
      0,
      words.length,
      'startGlobalWord',
    );

    _targetSurah = surahNumber;
    _pendingNewSegment = true;
    _currentSegmentId++;
    _targetEpoch++;
    _confirmedTrimCharOffset = 0;

    final List<String> phonemeWords = words.map((w) => w.phoneme).toList();
    final List<List<WordTajweedRule>> wordRules =
        words.map((w) => w.rules).toList();
    final List<int> charRuleClasses =
        words.expand((w) => w.charRuleClasses).toList();
    final List<List<String>> wordForms =
        words.map((w) => w.alternateForms).toList();
    final List<int> boundaries = _calculateBoundaries(phonemeWords);
    final String fullPhonemes = phonemeWords.join('');
    final List<int> ayahs = words.map((w) => w.ayah).toList();
    final List<int> wordsInAyah = words.map((w) => w.wordInAyah).toList();

    _isolate.setSurahReference(
      fullPhonemes,
      boundaries,
      isTajweed: _isTajweed,
      startGlobalWord: startGlobalWord,
      surahNumber: surahNumber,
      targetEpoch: _targetEpoch,
      ayahs: ayahs,
      wordsInAyah: wordsInAyah,
      wordRules: wordRules,
      charRuleClasses: charRuleClasses,
      wordForms: wordForms,
    );
  }

  void _setTargetAt(int surahNumber, int globalWordIndex) {
    if (_targetSurah != surahNumber) {
      setTargetSurah(surahNumber, startGlobalWord: globalWordIndex);
    } else {
      jumpToWord(globalWordIndex);
    }
  }

  /// Targets 1-based `(surahNumber, ayahNumber)`.
  void setTargetAyah(int surahNumber, int ayahNumber) {
    _requireActive();
    if (!_isInitialized || !repository.isLoaded) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    _setTargetAt(
      surahNumber,
      repository.getAyahStartGlobalIndex(surahNumber, ayahNumber),
    );
  }

  /// Targets 1-based `(surah, ayah)` at 0-based [wordIndex].
  void setTargetWord({
    required int surah,
    required int ayah,
    required int wordIndex,
  }) {
    _requireActive();
    if (!_isInitialized || !repository.isLoaded) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    _setTargetAt(
      surah,
      repository.getWordGlobalIndex(surah, ayah, wordIndex),
    );
  }

  /// Seeks alignment cursor within the active Surah to [globalWordIndex].
  void jumpToWord(int globalWordIndex) {
    _requireActive();
    if (!_isInitialized) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    _pendingNewSegment = true;
    _currentSegmentId++;
    _targetEpoch++;
    _confirmedTrimCharOffset = 0;
    _isolate.jumpToWord(globalWordIndex, targetEpoch: _targetEpoch);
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
    }
    _lastStreamEpoch = result.streamEpoch;

    final int maxCount = min(result.tokens.length, result.timestamps.length);
    if (maxCount == 0) return;

    final AcousticHeadWindow? rawHeadWindow = result.headWindow;
    final bool needTimingArrays = _isTajweed || rawHeadWindow != null;

    final StringBuffer textBuf = StringBuffer();
    final List<double> timestamps = [];
    final List<TokenNeuralAcoustics> acoustics = [];
    final List<int>? tokenIndices = needTimingArrays ? [] : null;
    final List<double>? sendTokenDurations = needTimingArrays ? [] : null;
    final List<double>? sendTokenStarts = needTimingArrays ? [] : null;
    final List<double>? sendTokenEnds = needTimingArrays ? [] : null;

    int filteredTokIdx = 0;
    for (int i = 0; i < maxCount; i++) {
      final String tok = result.tokens[i];
      if (PhoneticSymbols.isControlToken(tok)) continue;

      final double endTs = result.timestamps[i];
      final TokenNeuralAcoustics ac = i < result.neuralAcoustics.length
          ? result.neuralAcoustics[i]
          : const TokenNeuralAcoustics();
      textBuf.write(tok);
      // Expand per char so multi-char tokens (aa/ii/uu) stay 1:1 with fullText.
      for (int c = 0; c < tok.length; c++) {
        timestamps.add(endTs);
        acoustics.add(ac);
        tokenIndices?.add(filteredTokIdx);
      }

      if (needTimingArrays) {
        final double rawDur =
            i < result.durations.length ? result.durations[i] : 0.0;
        final double dur = rawDur > 0.0 ? rawDur : 0.0;
        sendTokenStarts!.add(max(0.0, endTs - rawDur));
        sendTokenEnds!.add(endTs);
        sendTokenDurations!.add(dur);
      }
      filteredTokIdx++;
    }
    if (timestamps.isEmpty) return;

    final String fullText = textBuf.toString();
    final int baseOffset =
        (!isNewSegment && _confirmedTrimCharOffset <= fullText.length)
            ? _confirmedTrimCharOffset
            : 0;
    final String sendText =
        baseOffset > 0 ? fullText.substring(baseOffset) : fullText;
    final List<double> sendTimestamps =
        baseOffset > 0 ? timestamps.sublist(baseOffset) : timestamps;
    final double tailSilenceSeconds =
        (sendTimestamps.isNotEmpty && result.audioElapsedSeconds != null)
            ? max(0.0, result.audioElapsedSeconds! - sendTimestamps.last)
            : 0.0;
    if (sendTimestamps.isNotEmpty &&
        result.audioElapsedSeconds != null &&
        result.audioElapsedSeconds! > sendTimestamps.last) {
      sendTimestamps[sendTimestamps.length - 1] = result.audioElapsedSeconds!;
    }
    final List<TokenNeuralAcoustics> sendAcoustics =
        baseOffset > 0 ? acoustics.sublist(baseOffset) : acoustics;
    final List<int>? sendTokenIndices = tokenIndices == null
        ? null
        : (baseOffset > 0 ? tokenIndices.sublist(baseOffset) : tokenIndices);

    AcousticHeadWindow? sendHeadWindow;
    if (rawHeadWindow != null &&
        rawHeadWindow.frameMs > 0 &&
        sendTokenIndices != null &&
        sendTokenIndices.isNotEmpty &&
        sendTokenStarts != null) {
      final int firstTok = sendTokenIndices.first;
      int trimFrame = rawHeadWindow.firstFrame;
      if (firstTok >= 0 && firstTok < sendTokenStarts.length) {
        final int startFrame =
            ((sendTokenStarts[firstTok] * 1000.0) ~/ rawHeadWindow.frameMs) - 2;
        if (startFrame > trimFrame) trimFrame = startFrame;
      }
      sendHeadWindow = rawHeadWindow.sliceFromGlobalFrame(trimFrame);
    } else {
      sendHeadWindow = rawHeadWindow;
    }

    _pendingNewSegment = false;
    _isolate.syncStream(
      sendText,
      sendTimestamps,
      isNewSegment,
      sendAcoustics,
      sendTokenIndices,
      sendTokenDurations,
      sendTokenStarts,
      sendTokenEnds,
      result.isFinal,
      baseOffset,
      _currentSegmentId,
      tailSilenceSeconds,
      sendHeadWindow,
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
      _isolate.setTajweedMode(active);
    }
  }

  /// Updates alignment, speed, and Tajweed policies at runtime.
  void updateConfig(TrackerConfig newConfig) {
    _requireActive();
    final bool enabledNow = newConfig.enableDebugLogs && !_config.enableDebugLogs;
    _config = newConfig;
    if (_isInitialized) {
      _isolate.updateConfig(newConfig);
    }
    if (enabledNow) {
      _emitLog(
        QuranTarteelLogLevel.info,
        'Scorer',
        () => 'Debug logging enabled (speed=${_config.recitationSpeed.name}, '
            'strictness=${_config.matchingStrictness.name}, '
            'autoReanchor=${_config.enableAutoReanchor})',
      );
    }
  }

  /// Updates active Tajweed rule checks and calibrated thresholds at runtime.
  void updateTajweedConfig(TajweedConfig newTajweedConfig) {
    _requireActive();
    _config = _config.copyWith(tajweed: newTajweedConfig);
    if (_isInitialized) {
      _isolate.updateTajweedConfig(newTajweedConfig);
    }
  }

  List<int> _calculateBoundaries(List<String> phonemeWords) {
    final List<int> boundaries = [0];
    int currentOffset = 0;
    for (final w in phonemeWords) {
      currentOffset += w.length;
      boundaries.add(currentOffset);
    }
    return boundaries;
  }

  /// Terminates the alignment isolate and closes output streams.
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _isInitialized = false;

    _isolate.stop();

    if (!_wordEventController.isClosed) {
      _wordEventController.close();
    }
    if (!_autoReanchorController.isClosed) {
      _autoReanchorController.close();
    }
    if (!_logController.isClosed) {
      _logController.close();
    }
  }
}
