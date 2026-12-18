// lib/src/dictation/worker.dart
import 'dart:async';

import '../config.dart';
import '../core_types.dart';
import '../reference/words_phonemes_loader.dart';
import '../tajweed/tajweed_types.dart';
import 'worker_transport_io.dart'
    if (dart.library.js_interop) 'worker_transport_web.dart';

enum WordEvaluationVerdict {
  correct,
  tajweedWarning,
  skipped,
}

sealed class IsolateCommand {
  const IsolateCommand();
}

class SetSurahReferenceCommand extends IsolateCommand {
  final String fullPhonemes;
  final List<int> boundaries;
  final int surahNumber;
  final List<int> ayahs;
  final List<int> wordsInAyah;
  final bool isTajweed;
  final int startGlobalWord;
  final int targetEpoch;
  final List<List<WordTajweedRule>>? wordRules;
  final List<int>? charRuleClasses;
  final List<List<String>>? wordForms;

  const SetSurahReferenceCommand({
    required this.fullPhonemes,
    required this.boundaries,
    required this.surahNumber,
    this.ayahs = const [],
    this.wordsInAyah = const [],
    this.isTajweed = false,
    this.startGlobalWord = 0,
    this.targetEpoch = 0,
    this.wordRules,
    this.charRuleClasses,
    this.wordForms,
  });
}

class SyncStreamCommand extends IsolateCommand {
  final String asrText;
  final int baseCharOffset;
  final int segmentId;
  final List<double> timestamps;
  final bool isNewSegment;
  final bool isFinal;
  final List<TokenNeuralAcoustics> neuralAcoustics;
  final List<int>? charTokenIndices;
  final List<double>? tokenDurations;
  final List<double>? tokenStarts;
  final List<double>? tokenEnds;
  final double tailSilenceSeconds;
  final AcousticHeadWindow? headWindow;

  const SyncStreamCommand({
    required this.asrText,
    this.baseCharOffset = 0,
    this.segmentId = 0,
    required this.timestamps,
    this.isNewSegment = false,
    this.isFinal = false,
    this.neuralAcoustics = const [],
    this.charTokenIndices,
    this.tokenDurations,
    this.tokenStarts,
    this.tokenEnds,
    this.tailSilenceSeconds = 0.0,
    this.headWindow,
  });
}

class JumpToWordCommand extends IsolateCommand {
  final int globalWordIndex;
  final int targetEpoch;
  const JumpToWordCommand({required this.globalWordIndex, this.targetEpoch = 0});
}

class SetTajweedModeCommand extends IsolateCommand {
  final bool isTajweed;
  const SetTajweedModeCommand({required this.isTajweed});
}

class UpdateTrackerConfigCommand extends IsolateCommand {
  final TrackerConfig config;
  const UpdateTrackerConfigCommand({required this.config});
}

class UpdateTajweedConfigCommand extends IsolateCommand {
  final TajweedConfig tajweed;
  const UpdateTajweedConfigCommand({required this.tajweed});
}

class StopIsolateCommand extends IsolateCommand {
  const StopIsolateCommand();
}

sealed class IsolateEvent {
  const IsolateEvent();
}

class WordMatchedEvent extends IsolateEvent {
  final int wordId;
  final int surah;
  final int ayah;
  final int wordInAyah;
  final WordEvaluationVerdict verdict;
  final double score;
  final String cleanAsr;
  final String expectedPhonemes;
  final List<ReciterError>? tajweedErrors;
  final double startTimestamp;
  final double endTimestamp;
  final int targetEpoch;

  const WordMatchedEvent({
    required this.wordId,
    this.surah = 0,
    this.ayah = 0,
    this.wordInAyah = 0,
    this.verdict = WordEvaluationVerdict.correct,
    this.score = 0.0,
    required this.cleanAsr,
    this.expectedPhonemes = '',
    this.tajweedErrors,
    this.startTimestamp = 0.0,
    this.endTimestamp = 0.0,
    this.targetEpoch = 0,
  });

  bool get isRight =>
      verdict == WordEvaluationVerdict.correct ||
      verdict == WordEvaluationVerdict.tajweedWarning;
  int get packedWordKey => QuranCoordinate.packWordKey(surah, ayah, wordInAyah);
  int get wordIndex => wordInAyah;
}

class AutoReanchorEvent extends IsolateEvent {
  final int previousWordIndex;
  final int newWordIndex;
  final int surah;
  final int ayah;
  final int wordInAyah;
  final int editDistance;
  final int probeOffset;
  final int targetEpoch;

  const AutoReanchorEvent({
    required this.previousWordIndex,
    required this.newWordIndex,
    required this.surah,
    required this.ayah,
    required this.wordInAyah,
    required this.editDistance,
    required this.probeOffset,
    this.targetEpoch = 0,
  });

  int get packedWordKey => QuranCoordinate.packWordKey(surah, ayah, wordInAyah);
  int get packedAyahKey => QuranCoordinate.packAyahKey(surah, ayah);
}

class BufferTrimmedEvent extends IsolateEvent {
  final int segmentEpoch;
  final int trimmedCharOffset;

  const BufferTrimmedEvent({
    required this.segmentEpoch,
    required this.trimmedCharOffset,
  });
}

class DebugLogEvent extends IsolateEvent {
  final QuranTarteelLog entry;

  const DebugLogEvent(this.entry);
}

class IsolateErrorEvent extends IsolateEvent {
  final Object error;
  final StackTrace? stackTrace;

  const IsolateErrorEvent(this.error, [this.stackTrace]);
}

class PhonemeAlignmentIsolate {
  final AlignmentWorkerTransport _transport;

  PhonemeAlignmentIsolate({required void Function(IsolateEvent) onEvent})
      : _transport = AlignmentWorkerTransport(onEvent: onEvent);

  Future<void> start() => _transport.start();

  void send(IsolateCommand command) => _transport.send(command);

  void setSurahReference(
    String expectedPhonemes,
    List<int> wordBoundaries, {
    bool isTajweed = false,
    int startGlobalWord = 0,
    int surahNumber = 0,
    int targetEpoch = 0,
    List<int> ayahs = const [],
    List<int> wordsInAyah = const [],
    List<List<WordTajweedRule>>? wordRules,
    List<int>? charRuleClasses,
    List<List<String>>? wordForms,
  }) {
    send(
      SetSurahReferenceCommand(
        fullPhonemes: expectedPhonemes,
        boundaries: wordBoundaries,
        surahNumber: surahNumber,
        ayahs: ayahs,
        wordsInAyah: wordsInAyah,
        isTajweed: isTajweed,
        startGlobalWord: startGlobalWord,
        targetEpoch: targetEpoch,
        wordRules: wordRules,
        charRuleClasses: charRuleClasses,
        wordForms: wordForms,
      ),
    );
  }

  void jumpToWord(int globalWordIndex, {int targetEpoch = 0}) {
    send(
      JumpToWordCommand(
        globalWordIndex: globalWordIndex,
        targetEpoch: targetEpoch,
      ),
    );
  }

  void syncStream(
    String segmentText,
    List<double>? segmentTimestamps, [
    bool isNewSegment = false,
    List<TokenNeuralAcoustics>? neuralAcoustics,
    List<int>? charTokenIndices,
    List<double>? tokenDurations,
    List<double>? tokenStarts,
    List<double>? tokenEnds,
    bool isFinal = false,
    int baseCharOffset = 0,
    int segmentId = 0,
    double tailSilenceSeconds = 0.0,
    AcousticHeadWindow? headWindow,
  ]) {
    send(
      SyncStreamCommand(
        asrText: segmentText,
        baseCharOffset: baseCharOffset,
        segmentId: segmentId,
        timestamps: segmentTimestamps ?? const [],
        isNewSegment: isNewSegment,
        isFinal: isFinal,
        neuralAcoustics: neuralAcoustics ?? const [],
        charTokenIndices: charTokenIndices,
        tokenDurations: tokenDurations,
        tokenStarts: tokenStarts,
        tokenEnds: tokenEnds,
        tailSilenceSeconds: tailSilenceSeconds,
        headWindow: headWindow,
      ),
    );
  }

  void setTajweedMode(bool isTajweed) {
    send(SetTajweedModeCommand(isTajweed: isTajweed));
  }

  void updateConfig(TrackerConfig config) {
    send(UpdateTrackerConfigCommand(config: config));
  }

  void updateTajweedConfig(TajweedConfig tajweedConfig) {
    send(UpdateTajweedConfigCommand(tajweed: tajweedConfig));
  }

  void stop() => _transport.stop();
}
