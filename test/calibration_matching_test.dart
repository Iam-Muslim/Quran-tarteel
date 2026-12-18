import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';
import 'package:quran_tarteel/src/dictation/ctc_scorer.dart';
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
      "fusion": {
        "heads": ["log_probs", "inter1_log_probs"],
        "a": {"cons_sub": 0.5, "cons_del": 0.5, "default": 0.8},
        "clip": [-30, 30]
      },
      "sites": {
        "vowel_sub": {"status": "validated", "thresholds": {"strict": -0.4281, "balanced": -1.6252, "sensitive": -3.0388, "very_sensitive": -5.0533}},
        "vowel_del": {"status": "validated", "thresholds": {"strict": 2.0384, "balanced": 0.6565, "sensitive": -0.6001, "very_sensitive": -1.8678}},
        "vowel_ins": {"status": "validated", "thresholds": {"strict": 3.1837, "balanced": 1.1164, "sensitive": -0.2814, "very_sensitive": -2.2259}},
        "short_to_long": {"status": "validated", "thresholds": {"strict": 0.0673, "balanced": -1.4355, "sensitive": -3.0256, "very_sensitive": -4.799}},
        "long_to_short": {"status": "validated", "thresholds": {"strict": 0.8842, "balanced": -0.1656, "sensitive": -1.9184, "very_sensitive": -3.6737}},
        "cons_sub": {"status": "validated", "thresholds": {"strict": 2.0911, "balanced": 0.9417, "sensitive": -0.2884, "very_sensitive": -1.8795}},
        "cons_del": {"status": "validated", "thresholds": {"strict": 2.7318, "balanced": 1.3455, "sensitive": 0.365, "very_sensitive": -1.0845}},
        "insertion": {"status": "off", "thresholds": {"strict": 20.0, "balanced": 20.0, "sensitive": 20.0, "very_sensitive": 20.0}}
      },
      "madd": {
        "status": "validated",
        "min_short_vowels": 3,
        "cuts": {
          "fixed2": {"2|4": 9.433, "4|6": 23.6},
          "muttasil": {"2|4": 3.343, "4|6": 23.6},
          "free": {"2|4": 4.7, "4|6": 23.6},
          "lazim": {"2|4": 4.7, "4|6": 23.6, "status": "off"}
        },
        "preset_cuts": {
          "balanced": {
            "fixed2": {"2|4": 9.433, "4|6": 23.6},
            "muttasil": {"2|4": 3.343, "4|6": 23.6},
            "free": {"2|4": 4.7, "4|6": 23.6},
            "lazim": {"2|4": 4.7, "4|6": 23.6, "status": "off"}
          }
        }
      },
      "qalqalah": {"status": "experimental", "tau": 0.2646},
      "gemination": {"status": "off", "tau": 0.6314},
      "word": {
        "status": "validated",
        "floor": 2.0,
        "presets": {
          "strict": {"tau": 7.0224},
          "general": {"tau": 5.5368},
          "beginner": {"tau": 3.9759}
        }
      }
    },
    "c8_l64": {
      "fusion": {"heads": ["log_probs", "inter1_log_probs"], "a": {"cons_sub": 0.5, "cons_del": 0.5, "default": 0.8}, "clip": [-30, 30]},
      "sites": {
        "vowel_sub": {"status": "validated", "thresholds": {"strict": -0.5, "balanced": -1.7, "sensitive": -3.1}},
        "vowel_del": {"status": "validated", "thresholds": {"strict": 2.0, "balanced": 0.6, "sensitive": -0.6}},
        "vowel_ins": {"status": "validated", "thresholds": {"strict": 3.0, "balanced": 1.0, "sensitive": -0.3}},
        "short_to_long": {"status": "validated", "thresholds": {"strict": 0.1, "balanced": -1.4, "sensitive": -3.0}},
        "long_to_short": {"status": "validated", "thresholds": {"strict": 0.9, "balanced": -0.2, "sensitive": -1.9}},
        "cons_sub": {"status": "validated", "thresholds": {"strict": 2.1, "balanced": 0.9, "sensitive": -0.3}},
        "cons_del": {"status": "validated", "thresholds": {"strict": 2.7, "balanced": 1.3, "sensitive": 0.35}},
        "insertion": {"status": "off", "thresholds": {"strict": 20.0, "balanced": 20.0, "sensitive": 20.0}}
      },
      "qalqalah": {"status": "experimental", "tau": 0.2851},
      "gemination": {"status": "validated", "tau": 0.5501},
      "word": {
        "status": "validated",
        "floor": 2.0,
        "presets": {"strict": {"tau": 7.016}, "general": {"tau": 5.654}, "beginner": {"tau": 4.135}}
      }
    }
  }
}
''';

const List<String> _testVocab = <String>[
  '<blk>',
  '|',
  'a',
  'i',
  'u',
  'aa',
  'ii',
  'uu',
  'م',
  'ن',
  'ء',
  'ل',
  'س',
  'ص',
  'ق',
  'ه',
];

Float32List _buildCtcMatrix({
  required List<int> frameTokens,
  required List<String> vocab,
  double peakLogProb = -0.05,
  double otherLogProb = -8.0,
  Map<int, Map<int, double>>? overrides,
}) {
  final int frames = frameTokens.length;
  final int vCount = vocab.length;
  final mat = Float32List(frames * vCount);
  for (int f = 0; f < frames; f++) {
    final int target = frameTokens[f];
    for (int v = 0; v < vCount; v++) {
      mat[f * vCount + v] = (v == target) ? peakLogProb : otherLogProb;
    }
    final ov = overrides?[f];
    if (ov != null) {
      for (final e in ov.entries) {
        mat[f * vCount + e.key] = e.value;
      }
    }
  }
  return mat;
}

void main() {
  group('CalibrationProfile & MatchingPolicy.fromCalibration', () {
    test('parses contexts, presets, fusion, and derives chunk wait', () {
      final c16 = CalibrationProfile.tryParseJson(_realCalibrationJson)!;
      expect(c16.contextId, 'c16_l64');
      expect(c16.chunkMs, 320);
      expect(c16.derivedTrailingWaitSeconds, closeTo(0.64, 1e-6));
      expect(c16.wordTauForStrictness(MatchingStrictness.strict), 7.0224);
      expect(c16.wordTauForStrictness(MatchingStrictness.general), 5.5368);
      expect(c16.wordTauForStrictness(MatchingStrictness.beginner), 3.9759);
      expect(c16.fusionWeightForClass('cons_sub'), 0.5);
      expect(c16.fusionWeightForClass('cons_del'), 0.5);
      expect(c16.fusionWeightForClass('vowel_sub'), 0.8);
      expect(c16.qalqalahTau, 0.2646);

      final c8 = CalibrationProfile.tryParseJson(
        _realCalibrationJson,
        context: 'c8_l64',
      )!;
      expect(c8.contextId, 'c8_l64');
      expect(c8.chunkMs, 160);
      expect(c8.derivedTrailingWaitSeconds, closeTo(0.32, 1e-6));
    });

    test('separates vowel_sub from vowel_del/long_to_short so المومنون vs المومنين fails while fast drops pass', () {
      final cal = CalibrationProfile.tryParseJson(_realCalibrationJson)!;
      final normalPol = MatchingPolicy.fromCalibration(
        cal,
        strictness: MatchingStrictness.general,
      );
      expect(
        normalPol.vowelSubCost,
        greaterThan(normalPol.vowelEditCost),
      );
      expect(
        normalPol.vowelEditCost,
        greaterThan(normalPol.longToShortCost),
      );

      final words = ['لمuءمiنuuنa', 'لaaهu'];
      final full = words.join('');
      final boundaries = [0, words[0].length, full.length];

      // Confident wrong vowel swap 'لمuءمiنiiنa' (المؤمنين for المؤمنون) is rejected
      // by Stage 2 CTC LLR and commits word 0 skipped once word 1 anchors.
      final wrongEvents = <IsolateEvent>[];
      final wrongSeq = DictationSequencer(wrongEvents.add)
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
      int idOfLocal(String tok) => _testVocab.indexOf(tok);
      final wrongFrameToks = [
        idOfLocal('ل'),
        idOfLocal('م'),
        idOfLocal('u'),
        idOfLocal('ء'),
        idOfLocal('م'),
        idOfLocal('i'),
        idOfLocal('ن'),
        idOfLocal('ii'),
        idOfLocal('ii'),
        idOfLocal('ن'),
        idOfLocal('a'),
        idOfLocal('ل'),
        idOfLocal('aa'),
        idOfLocal('aa'),
        idOfLocal('ه'),
        idOfLocal('u'),
      ];
      final wrongMat = _buildCtcMatrix(
        frameTokens: wrongFrameToks,
        vocab: _testVocab,
        peakLogProb: -0.02,
      );
      final wrongHeads = AcousticHeadWindow(
        frameMs: 40,
        firstFrame: 0,
        frameCount: wrongFrameToks.length,
        vocabCount: _testVocab.length,
        blankId: 0,
        wordBarId: 1,
        vocabNames: _testVocab,
        logProbs: wrongMat,
        inter1LogProbs: wrongMat,
      );
      const wrongAsr = 'لمuءمiنiiنaلaaهu';
      wrongSeq.syncStream(
        SyncStreamCommand(
          asrText: wrongAsr,
          isFinal: true,
          timestamps: List<double>.generate(wrongAsr.length, (i) => (i + 1) * 0.04),
          charTokenIndices: [0, 1, 2, 3, 4, 5, 6, 7, 7, 8, 9, 10, 11, 11, 12, 13],
          tokenStarts: [
            0.00, 0.04, 0.08, 0.12, 0.16, 0.20, 0.24, 0.28,
            0.36, 0.40, 0.44, 0.48, 0.56, 0.60,
          ],
          tokenEnds: [
            0.04, 0.08, 0.12, 0.16, 0.20, 0.24, 0.28, 0.36,
            0.40, 0.44, 0.48, 0.56, 0.60, 0.64,
          ],
          headWindow: wrongHeads,
        ),
      );
      final wrongVerdicts = wrongEvents
          .whereType<WordMatchedEvent>()
          .map((e) => (e.wordId, e.verdict))
          .toList();
      expect(wrongVerdicts, [
        (0, WordEvaluationVerdict.skipped),
        (1, WordEvaluationVerdict.correct),
      ]);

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
  });

  group('Stage 2 Dual-Head Fused CTC LLR verifier', () {
    int idOf(String tok) => _testVocab.indexOf(tok);

    test('computes fused LLR with inter1_log_probs and catches ambiguous vowel swap vs benign cons swap', () {
      final cal = CalibrationProfile.tryParseJson(_realCalibrationJson)!;
      final scorer = CtcWordScorer();

      // Frames spell: س i ق a
      final frameToks = [
        idOf('<blk>'),
        idOf('س'),
        idOf('i'),
        idOf('ق'),
        idOf('a'),
        idOf('<blk>'),
      ];

      // Case 1: Benign consonant confusion 'س' (~ -0.2) with close runner-up 'ص' (-0.5)
      // across both log_probs and inter1_log_probs -> fused LLR stays well below tau (5.5368).
      final logProbsBenign = _buildCtcMatrix(
        frameTokens: frameToks,
        vocab: _testVocab,
        peakLogProb: -0.20,
        overrides: {
          1: {idOf('س'): -0.45, idOf('ص'): -0.65},
        },
      );
      final inter1Benign = _buildCtcMatrix(
        frameTokens: frameToks,
        vocab: _testVocab,
        peakLogProb: -0.20,
        overrides: {
          1: {idOf('س'): -0.50, idOf('ص'): -0.55},
        },
      );
      final headsBenign = AcousticHeadWindow(
        frameMs: 40,
        firstFrame: 0,
        frameCount: frameToks.length,
        vocabCount: _testVocab.length,
        blankId: 0,
        wordBarId: 1,
        vocabNames: _testVocab,
        logProbs: logProbsBenign,
        inter1LogProbs: inter1Benign,
      );
      final benignDecision = scorer.evaluateWordDecision(
        heads: headsBenign,
        calibration: cal,
        strictness: MatchingStrictness.general,
        startSec: 0.04,
        endSec: 0.20,
        refWord: 'صiقa',
        altWord: 'سiقa',
      );
      expect(benignDecision, isNotNull);
      expect(benignDecision!.score, lessThan(cal.wordTauForStrictness(MatchingStrictness.general)!));

      // Case 2: Clear wrong consonant/vowel with confident rejection -> LLR >= tau.
      final logProbsWrong = _buildCtcMatrix(
        frameTokens: frameToks,
        vocab: _testVocab,
        peakLogProb: -0.02,
      );
      final inter1Wrong = _buildCtcMatrix(
        frameTokens: frameToks,
        vocab: _testVocab,
        peakLogProb: -0.02,
      );
      final headsWrong = AcousticHeadWindow(
        frameMs: 40,
        firstFrame: 0,
        frameCount: frameToks.length,
        vocabCount: _testVocab.length,
        blankId: 0,
        wordBarId: 1,
        vocabNames: _testVocab,
        logProbs: logProbsWrong,
        inter1LogProbs: inter1Wrong,
      );
      final wrongDecision = scorer.evaluateWordDecision(
        heads: headsWrong,
        calibration: cal,
        strictness: MatchingStrictness.general,
        startSec: 0.04,
        endSec: 0.20,
        refWord: 'صiقa',
        altWord: 'سiقa',
      );
      expect(wrongDecision, isNotNull);
      expect(wrongDecision!.score, greaterThanOrEqualTo(cal.wordTauForStrictness(MatchingStrictness.general)!));
    });

    test('sequencer invokes Stage 2 CTC LLR to block wrong substitution even when DP path cost passes', () {
      final cal = CalibrationProfile.tryParseJson(_realCalibrationJson)!;
      final events = <IsolateEvent>[];
      final seq = DictationSequencer(events.add)
        ..updateConfig(TrackerConfig.strict(calibration: cal))
        ..setSurahReference(
          const SetSurahReferenceCommand(
            fullPhonemes: 'صiقaمaa',
            boundaries: [0, 4, 7],
            surahNumber: 1,
            ayahs: [1, 1],
            wordsInAyah: [1, 2],
          ),
        );

      // Frame grid: 40ms frames, tokens: س(1), i(2), ق(3), a(4), م(5), aa(6,7)
      final frameToks = [
        idOf('<blk>'),
        idOf('س'),
        idOf('i'),
        idOf('ق'),
        idOf('a'),
        idOf('م'),
        idOf('aa'),
        idOf('aa'),
      ];
      final mat = _buildCtcMatrix(
        frameTokens: frameToks,
        vocab: _testVocab,
        peakLogProb: -0.02,
      );
      final heads = AcousticHeadWindow(
        frameMs: 40,
        firstFrame: 0,
        frameCount: frameToks.length,
        vocabCount: _testVocab.length,
        blankId: 0,
        wordBarId: 1,
        vocabNames: _testVocab,
        logProbs: mat,
        inter1LogProbs: mat,
      );

      // In easy mode Stage 1 allows cons_sub (0.77 <= 7.02), but Stage 2 fused LLR (~7.98 >= 7.02)
      // rejects word 0 as genuinely wrong consonant, so word 0 is skipped and word 1 commits green!
      const asr = 'سiقaمaa';
      final tokenStarts = [0.04, 0.08, 0.12, 0.16, 0.20, 0.24];
      final tokenEnds = [0.08, 0.12, 0.16, 0.20, 0.24, 0.32];
      final charToTok = [0, 1, 2, 3, 4, 5, 5];
      seq.syncStream(
        SyncStreamCommand(
          asrText: asr,
          isFinal: true,
          timestamps: [0.08, 0.12, 0.16, 0.20, 0.24, 0.32, 0.32],
          charTokenIndices: charToTok,
          tokenStarts: tokenStarts,
          tokenEnds: tokenEnds,
          headWindow: heads,
        ),
      );

      final verdicts = events
          .whereType<WordMatchedEvent>()
          .map((e) => (e.wordId, e.verdict))
          .toList();
      expect(verdicts, [
        (0, WordEvaluationVerdict.skipped),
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

    test('buildSingleEditAlternatives and evaluateWordDecision score each edit by its own calibrated class', () {
      final cal = CalibrationProfile.tryParseJson(_realCalibrationJson)!;
      final scorer = CtcWordScorer();

      // Token-level madd swap ('uu' -> 'ii') is ONE vowel_sub alternative, never split.
      final vowelSwapAlts = CtcWordScorer.buildSingleEditAlternatives(
        CtcWordScorer.tokenizePhonemes('لمuءمiنuuنa'),
        CtcWordScorer.tokenizePhonemes('لمuءمiنiiنa'),
      );
      expect(vowelSwapAlts.length, 1);
      expect(vowelSwapAlts.single.errorClass, SiteErrorClass.vowelSub);
      expect(vowelSwapAlts.single.altTokens.join(''), 'لمuءمiنiiنa');

      // Mixed edit: 'صaaل' vs 'سaل' produces one cons_sub ('سaaل') and one long_to_short ('صaل').
      final mixedAlts = CtcWordScorer.buildSingleEditAlternatives(
        CtcWordScorer.tokenizePhonemes('صaaل'),
        CtcWordScorer.tokenizePhonemes('سaل'),
      );
      expect(mixedAlts.map((e) => e.errorClass).toSet(), {
        SiteErrorClass.consSub,
        SiteErrorClass.longToShort,
      });

      // Frames strongly favor 'س' over 'ص' (real cons_sub), while 'aa' vs 'a' is near-tied.
      // Per-edit max score picks cons_sub with LLR >= tau even though long_to_short is low.
      final frameToks = [
        idOf('<blk>'),
        idOf('س'),
        idOf('aa'),
        idOf('aa'),
        idOf('ل'),
      ];
      final mat = _buildCtcMatrix(
        frameTokens: frameToks,
        vocab: _testVocab,
        peakLogProb: -0.02,
        overrides: {
          2: {idOf('aa'): -0.60, idOf('a'): -0.70},
          3: {idOf('aa'): -0.60, idOf('a'): -0.70},
        },
      );
      final heads = AcousticHeadWindow(
        frameMs: 40,
        firstFrame: 0,
        frameCount: frameToks.length,
        vocabCount: _testVocab.length,
        blankId: 0,
        wordBarId: 1,
        vocabNames: _testVocab,
        logProbs: mat,
        inter1LogProbs: mat,
      );
      final eval = scorer.evaluateWordDecision(
        heads: heads,
        calibration: cal,
        strictness: MatchingStrictness.general,
        startSec: 0.04,
        endSec: 0.20,
        refWord: 'صaaل',
        altWord: 'سaل',
      );
      expect(eval, isNotNull);
      expect(eval!.errorClass, SiteErrorClass.consSub);
      expect(
        eval.score,
        greaterThanOrEqualTo(cal.wordTauForStrictness(MatchingStrictness.general)!),
      );

      // Consonant insertion is status: "off" in calibration.sites, so it is skipped.
      final insFrameToks = [
        idOf('<blk>'),
        idOf('ق'),
        idOf('ق'),
        idOf('a'),
        idOf('ل'),
      ];
      final insMat = _buildCtcMatrix(
        frameTokens: insFrameToks,
        vocab: _testVocab,
        peakLogProb: -0.02,
      );
      final insHeads = AcousticHeadWindow(
        frameMs: 40,
        firstFrame: 0,
        frameCount: insFrameToks.length,
        vocabCount: _testVocab.length,
        blankId: 0,
        wordBarId: 1,
        vocabNames: _testVocab,
        logProbs: insMat,
        inter1LogProbs: insMat,
      );
      final insEval = scorer.evaluateWordDecision(
        heads: insHeads,
        calibration: cal,
        strictness: MatchingStrictness.general,
        startSec: 0.04,
        endSec: 0.20,
        refWord: 'قaل',
        altWord: 'ققaل',
      );
      expect(insEval, isNull);
    });
  });
}
