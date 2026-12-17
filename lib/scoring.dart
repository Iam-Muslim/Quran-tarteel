// lib/scoring.dart
// Pure-Dart Quran recitation alignment, deterministic Tajweed grading, and phonetic search.

import 'dart:async';
import 'dart:math';

import 'src/config.dart';
import 'src/core_types.dart';
import 'src/dictation/worker.dart';
import 'src/reference/quran_repository.dart';
import 'src/reference/words_phonemes_loader.dart';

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
  final PhonemeAlignmentIsolate _isolate = PhonemeAlignmentIsolate();

  TrackerConfig _config;
  bool _isTajweed;
  bool _isInitialized = false;
  Future<void>? _initFuture;
  bool _isDisposed = false;
  int _targetSurah = 0;
  int? _lastStreamEpoch;
  bool _pendingNewSegment = false;
  int _currentSegmentId = 0;
  int _confirmedTrimCharOffset = 0;

  StreamSubscription<WordMatchedEvent>? _wordSub;
  StreamSubscription<AutoReanchorEvent>? _reanchorSub;
  StreamSubscription<BufferTrimmedEvent>? _trimSub;
  StreamSubscription<QuranTarteelLog>? _logSub;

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

    _wordSub = _isolate.wordStream.listen(
      _wordEventController.add,
      onError: _wordEventController.addError,
    );
    _reanchorSub = _isolate.autoReanchorStream.listen(
      _autoReanchorController.add,
      onError: _autoReanchorController.addError,
    );
    _trimSub = _isolate.bufferTrimmedStream.listen((event) {
      if (event.segmentEpoch == _currentSegmentId &&
          event.trimmedCharOffset > _confirmedTrimCharOffset) {
        _confirmedTrimCharOffset = event.trimmedCharOffset;
      }
    });
    _logSub = _isolate.logStream.listen(
      _logController.add,
      onError: _logController.addError,
    );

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
      ayahs: ayahs,
      wordsInAyah: wordsInAyah,
      wordRules: wordRules,
      charRuleClasses: charRuleClasses,
      wordForms: wordForms,
    );
  }

  /// Targets 1-based `(surahNumber, ayahNumber)`.
  void setTargetAyah(int surahNumber, int ayahNumber) {
    _requireActive();
    if (_targetSurah != surahNumber) {
      setTargetSurah(surahNumber);
    }
    final int startWord =
        repository.getAyahStartGlobalIndex(surahNumber, ayahNumber);
    jumpToWord(startWord);
  }

  /// Targets 1-based `(surah, ayah)` at 0-based [wordIndex].
  void setTargetWord({
    required int surah,
    required int ayah,
    required int wordIndex,
  }) {
    _requireActive();
    if (_targetSurah != surah) {
      setTargetSurah(surah);
    }
    final int globalWord =
        repository.getWordGlobalIndex(surah, ayah, wordIndex);
    jumpToWord(globalWord);
  }

  /// Seeks alignment cursor within the active Surah to [globalWordIndex].
  void jumpToWord(int globalWordIndex) {
    _requireActive();
    if (!_isInitialized) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    _pendingNewSegment = true;
    _currentSegmentId++;
    _confirmedTrimCharOffset = 0;
    _isolate.jumpToWord(globalWordIndex);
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

    final StringBuffer textBuf = StringBuffer();
    final List<double> timestamps = [];
    final List<TokenNeuralAcoustics> acoustics = [];
    final List<double>? sendTokenDurations = _isTajweed ? [] : null;
    final List<double>? sendTokenStarts = _isTajweed ? [] : null;
    final List<double>? sendTokenEnds = _isTajweed ? [] : null;

    for (int i = 0; i < maxCount; i++) {
      final String tok = result.tokens[i];
      if (PhoneticSymbols.isControlToken(tok)) continue;

      final double endTs = result.timestamps[i];
      textBuf.write(tok);
      timestamps.add(endTs);
      acoustics.add(
        i < result.neuralAcoustics.length
            ? result.neuralAcoustics[i]
            : const TokenNeuralAcoustics(),
      );

      if (_isTajweed) {
        final double rawDur =
            i < result.durations.length ? result.durations[i] : 0.0;
        sendTokenStarts!.add(max(0.0, endTs - rawDur));
        sendTokenEnds!.add(endTs);
        sendTokenDurations!.add(
          rawDur.clamp(0.020, _config.policy.maxTokenDurationAllowed),
        );
      }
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
    if (sendTimestamps.isNotEmpty &&
        result.audioElapsedSeconds != null &&
        result.audioElapsedSeconds! > sendTimestamps.last) {
      sendTimestamps[sendTimestamps.length - 1] = result.audioElapsedSeconds!;
    }
    final List<TokenNeuralAcoustics> sendAcoustics =
        baseOffset > 0 ? acoustics.sublist(baseOffset) : acoustics;
    final List<int>? sendTokenIndices = _isTajweed
        ? List<int>.generate(sendText.length, (i) => baseOffset + i)
        : null;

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

    _wordSub?.cancel();
    _wordSub = null;
    _reanchorSub?.cancel();
    _reanchorSub = null;
    _trimSub?.cancel();
    _trimSub = null;
    _logSub?.cancel();
    _logSub = null;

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
