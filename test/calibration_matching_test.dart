import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';
import 'package:quran_tarteel/src/dictation/sequencer.dart';
import 'package:quran_tarteel/src/dictation/word_matcher.dart';
import 'package:quran_tarteel/src/dictation/worker.dart';

/// Real schema excerpt matching `natlu_calibration_4.0.0.json` (`c16_l64` and `c8_l64`).
const String _realCalibrationJson = r'''
{
  "format": "quranlab.tajweed-calibration/1",
  "model_id": "v4.0",
  "default_context": "c16_l64",
  "default_preset": "balanced",
  "contexts": {
    "c16_l64": {
      "qalqalah": {"status": "experimental", "tau": 0.2646}
    },
    "c8_l64": {
      "qalqalah": {"status": "experimental", "tau": 0.2851}
    }
  }
}
''';

void main() {
  group('CalibrationProfile & MatchingPolicy.fromCalibration', () {
    test('parses contexts, qalqalah tau, and derives chunk wait', () {
      final c16 = CalibrationProfile.tryParseJson(_realCalibrationJson)!;
      expect(c16.contextId, 'c16_l64');
      expect(c16.chunkMs, 320);
      expect(c16.derivedTrailingWaitSeconds, closeTo(0.64, 1e-6));
      expect(c16.qalqalahTau, 0.2646);

      final c8 = CalibrationProfile.tryParseJson(
        _realCalibrationJson,
        context: 'c8_l64',
      )!;
      expect(c8.contextId, 'c8_l64');
      expect(c8.chunkMs, 160);
      expect(c8.derivedTrailingWaitSeconds, closeTo(0.32, 1e-6));
      expect(c8.qalqalahTau, 0.2851);
    });

    test('separates vowel_sub from vowel_del/long_to_short and accepts fast Madd shortening', () {
      final cal = CalibrationProfile.tryParseJson(_realCalibrationJson)!;
      final normalPol = MatchingPolicy.fromCalibration(
        cal,
        strictness: MatchingStrictness.general,
      );
      expect(normalPol.vowelSubCost, greaterThan(normalPol.vowelEditCost));
      expect(normalPol.vowelEditCost, greaterThan(normalPol.longToShortCost));

      final words = ['لمuءمiنuuنa', 'لaaهu'];
      final full = words.join('');
      final boundaries = [0, words[0].length, full.length];

      // Fast recitation Madd shortening 'لمuءمiنuنa' + dropped vowel matches green cleanly.
      final fastEvents = <IsolateEvent>[];
      final fastSeq = DictationSequencer(fastEvents.add)
        ..updateConfig(TrackerConfig.general(calibration: cal))
        ..setSurahReference(
          SetSurahReferenceCommand(
            fullPhonemes: full,
            boundaries: boundaries,
            surahNumber: 23,
            ayahs: const [1, 1],
            wordsInAyah: const [1, 2],
          ),
        );
      const fastAsr = 'لمuءمiنuنلaaه';
      fastSeq.syncStream(
        SyncStreamCommand(
          asrText: fastAsr,
          isFinal: true,
          timestamps: List<double>.generate(fastAsr.length, (i) => (i + 1) * 0.05),
        ),
      );
      final fastVerdicts = fastEvents
          .whereType<WordMatchedEvent>()
          .map((e) => (e.wordId, e.verdict))
          .toList();
      expect(fastVerdicts, [
        (0, WordEvaluationVerdict.correct),
        (1, WordEvaluationVerdict.correct),
      ]);
    });

    test('matcher queries exact madd token ("aa") separately from short vowel ("a") in altProbs', () {
      final cal = CalibrationProfile.tryParseJson(_realCalibrationJson)!;
      final matcher = QuranDictationMatcher();
      final cfg = TrackerConfig.general(calibration: cal);

      // Reference word: قaaلa (madd 'aa' at positions 1-2, short 'a' at position 3).
      // ASR: قiلa — wrong vowel at madd slot.
      // Only short 'a' has prob 0.8 (madd 'aa' is 0.0), so matcher must NOT fold 'a' into 'aa'.
      final shortOnly = matcher.matchWord(
        asrText: 'قiلa',
        asrTimestamps: const [0.1, 0.2, 0.3, 0.4],
        fullPhonemes: 'قaaلa',
        refStart: 0,
        refEnd: 5,
        config: cfg,
        isFinal: true,
        asrAcoustics: const [
          TokenNeuralAcoustics(confScore: 0.95),
          TokenNeuralAcoustics(confScore: 0.4, altProbs: {'a': 0.8, 'aa': 0.0}),
          TokenNeuralAcoustics(confScore: 0.95),
          TokenNeuralAcoustics(confScore: 0.95),
        ],
      );
      final maddBacked = matcher.matchWord(
        asrText: 'قiلa',
        asrTimestamps: const [0.1, 0.2, 0.3, 0.4],
        fullPhonemes: 'قaaلa',
        refStart: 0,
        refEnd: 5,
        config: cfg,
        isFinal: true,
        asrAcoustics: const [
          TokenNeuralAcoustics(confScore: 0.95),
          TokenNeuralAcoustics(confScore: 0.4, altProbs: {'a': 0.0, 'aa': 0.8}),
          TokenNeuralAcoustics(confScore: 0.95),
          TokenNeuralAcoustics(confScore: 0.95),
        ],
      );
      expect(shortOnly, isNotNull);
      expect(maddBacked, isNotNull);
      expect(maddBacked!.pathCost, lessThan(shortOnly!.pathCost));
    });
  });
}
