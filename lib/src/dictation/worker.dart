// lib/src/dictation/worker.dart
import 'dart:async';

import '../config.dart';
import '../core_types.dart';
import '../reference/words_phonemes_loader.dart';
import '../tajweed/tajweed_types.dart';
import 'worker_transport_io.dart'
    if (dart.library.js_interop) 'worker_transport_web.dart';

enum AyahCompletionReason {
  nextAyahStarted,
  streamFinal,
}

sealed class IsolateCommand {
  const IsolateCommand();
}

/// Pure track-loading command consumed by [DictationSequencer].
/// Contains no Surah/Ayah metadata — only flat word-indexed phonemes and rules.
class LoadTrackCommand extends IsolateCommand {
  final int trackId;
  final String fullPhonemes;
  final List<int> boundaries;
  final bool isTajweed;
  final int startWordIndex;
  final int targetEpoch;
  final List<List<WordTajweedRule>>? wordRules;
  final List<int>? charRuleClasses;
  final List<List<ComposedWord>>? wordForms;

  /// Words after which the reciter usually stops: the last one of each ayah.
  final Set<int> stopWords;

  const LoadTrackCommand({
    required this.trackId,
    required this.fullPhonemes,
    required this.boundaries,
    this.isTajweed = false,
    this.startWordIndex = 0,
    this.targetEpoch = 0,
    this.wordRules,
    this.charRuleClasses,
    this.wordForms,
    this.stopWords = const {},
  });
}

class SyncStreamCommand extends IsolateCommand {
  final String asrText;
  final int baseCharOffset;
  final int segmentId;
  final List<double> timestamps;
  final bool isNewSegment;
  final bool isFinal;
  final bool isEmptyStateUpdate;
  final List<TokenNeuralAcoustics> neuralAcoustics;
  final List<int>? charTokenIndices;
  final List<double>? tokenStarts;
  final List<double>? tokenEnds;
  final bool speech;

  const SyncStreamCommand({
    required this.asrText,
    this.baseCharOffset = 0,
    this.segmentId = 0,
    required this.timestamps,
    this.isNewSegment = false,
    this.isFinal = false,
    this.isEmptyStateUpdate = false,
    this.neuralAcoustics = const [],
    this.charTokenIndices,
    this.tokenStarts,
    this.tokenEnds,
    this.speech = false,
  });
}

class JumpToWordCommand extends IsolateCommand {
  final int wordIndex;
  final int targetEpoch;
  const JumpToWordCommand({required this.wordIndex, this.targetEpoch = 0});
}

class SetTajweedModeCommand extends IsolateCommand {
  final bool isTajweed;
  const SetTajweedModeCommand({required this.isTajweed});
}

class UpdateTrackerConfigCommand extends IsolateCommand {
  final TrackerConfig config;
  const UpdateTrackerConfigCommand({required this.config});
}

class StopIsolateCommand extends IsolateCommand {
  const StopIsolateCommand();
}

sealed class IsolateEvent {
  const IsolateEvent();
}

/// Internal signal emitted by [DictationSequencer] when a final segment
/// finishes at [lastWordIndex] so [QuranScorer] can emit [AyahCompletedEvent].
class StreamFinalizedEvent extends IsolateEvent {
  final int trackId;
  final int lastWordIndex;
  final int eventSeq;
  final int targetEpoch;

  const StreamFinalizedEvent({
    required this.trackId,
    required this.lastWordIndex,
    required this.eventSeq,
    required this.targetEpoch,
  });
}

/// Ordered recitation events emitted by [DictationSequencer] (pure track
/// indices, zero Surah/Ayah concepts) and forwarded directly by [QuranScorer].
/// Resolve `wordIndex` / `newWordIndex` via
/// `QuranScorer.keyOf(index, trackId: event.trackId)`.
sealed class RecitationEvent extends IsolateEvent {
  final int eventSeq;
  final int targetEpoch;

  const RecitationEvent({
    required this.eventSeq,
    required this.targetEpoch,
  });
}

/// Shared base for word-scoped recitation events carrying track-local [wordIndex].
sealed class WordEvent extends RecitationEvent {
  final int trackId;
  final int wordIndex;
  final int variantIndex;
  final int generation;
  final bool isStructuralSkip;
  final String cleanAsr;
  final String expectedPhonemes;

  const WordEvent({
    required this.trackId,
    required this.wordIndex,
    this.variantIndex = -1,
    required this.generation,
    required this.isStructuralSkip,
    required this.cleanAsr,
    required this.expectedPhonemes,
    required super.eventSeq,
    required super.targetEpoch,
  });
}

/// Structural word placement that advances the active cursor without carrying
/// a pronunciation or Tajweed verdict.
class WordPlacementEvent extends WordEvent {
  final double score;
  final double startTimestamp;
  final double endTimestamp;

  const WordPlacementEvent({
    required super.trackId,
    required super.wordIndex,
    super.variantIndex,
    required super.generation,
    required super.isStructuralSkip,
    required this.score,
    required super.cleanAsr,
    required super.expectedPhonemes,
    required this.startTimestamp,
    required this.endTimestamp,
    required super.eventSeq,
    required super.targetEpoch,
  });
}

/// Pronunciation/Tajweed verdict update for a placed word attempt.
/// Never moves the cursor or triggers navigation.
class WordVerdictEvent extends WordEvent {
  final int revision;
  final WordEvaluationVerdict verdict;
  final SkipReason? skipReason;
  final List<ReciterError>? tajweedErrors;

  const WordVerdictEvent({
    required super.trackId,
    required super.wordIndex,
    super.variantIndex,
    required super.generation,
    required this.revision,
    required super.isStructuralSkip,
    required this.verdict,
    this.skipReason,
    required super.cleanAsr,
    required super.expectedPhonemes,
    this.tajweedErrors,
    required super.eventSeq,
    required super.targetEpoch,
  });
}

class AyahCompletedEvent extends RecitationEvent {
  final int surah;
  final int ayah;
  final AyahCompletionReason reason;
  final bool hadSkippedWords;

  const AyahCompletedEvent({
    required this.surah,
    required this.ayah,
    required this.reason,
    required this.hadSkippedWords,
    required super.eventSeq,
    required super.targetEpoch,
  });
}

/// Emitted once per `(trackId, targetEpoch)` when a final segment finishes
/// on the last word of the active track.
class TrackCompletedEvent extends RecitationEvent {
  final int trackId;
  final int lastWordIndex;

  const TrackCompletedEvent({
    required this.trackId,
    required this.lastWordIndex,
    required super.eventSeq,
    required super.targetEpoch,
  });
}

class AutoReanchorEvent extends RecitationEvent {
  final int trackId;
  final int previousWordIndex;
  final int newWordIndex;
  final int editDistance;
  final int probeOffset;
  final Map<int, int> newGenerations;

  const AutoReanchorEvent({
    required this.trackId,
    required this.previousWordIndex,
    required this.newWordIndex,
    required this.editDistance,
    required this.probeOffset,
    required this.newGenerations,
    required super.eventSeq,
    required super.targetEpoch,
  });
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

  void stop() => _transport.stop();
}
