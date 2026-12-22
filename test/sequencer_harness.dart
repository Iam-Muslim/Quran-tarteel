import 'package:quran_tarteel/scoring.dart';
import 'package:quran_tarteel/src/dictation/sequencer.dart';
import 'package:quran_tarteel/src/dictation/worker.dart';

/// Shared lightweight driver for [DictationSequencer] unit and regression tests.
class SequencerHarness {
  final DictationSequencer seq;
  final List<IsolateEvent> events;
  final QuranTrack track;
  int _segId = 0;

  SequencerHarness._(this.seq, this.events, this.track);

  factory SequencerHarness.fromTrack(
    QuranTrack track, {
    int startWord = 0,
    bool isTajweed = false,
    TrackerConfig config = const TrackerConfig(),
    int targetEpoch = 1,
    int trackId = 1,
  }) {
    final events = <IsolateEvent>[];
    final seq = DictationSequencer(events.add);
    seq.updateConfig(config);
    seq.loadTrack(
      LoadTrackCommand(
        trackId: trackId,
        fullPhonemes: track.fullPhonemes,
        boundaries: track.wordBoundaries,
        isTajweed: isTajweed,
        wordRules: track.wordRules,
        charRuleClasses: track.charRuleClasses,
        wordForms: track.wordForms,
        startWordIndex: startWord,
        targetEpoch: targetEpoch,
      ),
    );
    return SequencerHarness._(seq, events, track);
  }

  factory SequencerHarness.fromWords(
    List<String> words, {
    List<int>? ayahs,
    int startWord = 0,
    bool isTajweed = false,
    List<List<WordTajweedRule>>? wordRules,
    List<int>? charRuleClasses,
    List<List<ComposedWord>>? wordForms,
    TrackerConfig config = const TrackerConfig(),
  }) {
    final a = ayahs ?? List<int>.filled(words.length, 1);
    final boundaries = <int>[];
    final buf = StringBuffer();
    final keys = <QuranWordKey>[];
    int prevAyah = -1;
    int wi = 0;
    for (int i = 0; i < words.length; i++) {
      boundaries.add(buf.length);
      buf.write(words[i]);
      if (a[i] != prevAyah) {
        prevAyah = a[i];
        wi = 1;
      } else {
        wi++;
      }
      keys.add((surah: 1, ayah: a[i], word: wi));
    }
    boundaries.add(buf.length);
    final track = QuranTrack(
      fullPhonemes: buf.toString(),
      wordBoundaries: boundaries,
      wordKeys: keys,
      wordRules: wordRules ?? List.generate(words.length, (_) => const []),
      charRuleClasses: charRuleClasses ?? List.filled(buf.length, 0),
      wordForms: wordForms ?? List.generate(words.length, (_) => const []),
    );
    return SequencerHarness.fromTrack(
      track,
      startWord: startWord,
      isTajweed: isTajweed,
      config: config,
    );
  }

  void feed(
    String text, {
    bool isNewSegment = true,
    bool isFinal = false,
    bool speech = true,
    int baseCharOffset = 0,
    List<double>? timestamps,
    List<TokenNeuralAcoustics>? neuralAcoustics,
    List<int>? charTokenIndices,
    List<double>? tokenDurations,
    List<double>? tokenStarts,
    List<double>? tokenEnds,
  }) {
    if (isNewSegment) _segId++;
    final n = text.length;
    seq.syncStream(
      SyncStreamCommand(
        segmentId: _segId,
        isNewSegment: isNewSegment,
        baseCharOffset: baseCharOffset,
        asrText: text,
        timestamps: timestamps ?? List.generate(n, (i) => (i + 1) * 0.04),
        neuralAcoustics:
            neuralAcoustics ?? List.filled(n, const TokenNeuralAcoustics()),
        charTokenIndices: charTokenIndices ?? List.generate(n, (i) => i),
        tokenDurations: tokenDurations,
        tokenStarts: tokenStarts,
        tokenEnds: tokenEnds,
        isFinal: isFinal,
        speech: speech,
      ),
    );
  }

  String word(int i) => track.fullPhonemes
      .substring(track.wordBoundaries[i], track.wordBoundaries[i + 1]);

  List<AutoReanchorEvent> get reanchors =>
      events.whereType<AutoReanchorEvent>().toList();

  List<WordPlacementEvent> get placements =>
      events.whereType<WordPlacementEvent>().toList();

  List<WordVerdictEvent> get verdicts =>
      events.whereType<WordVerdictEvent>().toList();

  Map<int, WordEvaluationVerdict> get latestVerdicts {
    final m = <int, WordEvaluationVerdict>{};
    for (final v in verdicts) {
      m[v.wordIndex] = v.verdict;
    }
    return m;
  }

  int get skippedCount => latestVerdicts.values
      .where((v) => v == WordEvaluationVerdict.skipped)
      .length;
}
