import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:quran_tarteel/src/tajweed/tajweed_engine.dart';

void main() {
  group('AcousticThreshold & TajweedEngine strictness', () {
    test('rejects NaN, infinite, and negative measured durations', () {
      const thresh = AcousticThreshold(0.15, 0.30, 0.70);
      expect(() => thresh.evaluate(-0.1), throwsArgumentError);
      expect(() => thresh.evaluate(double.nan), throwsArgumentError);
      expect(() => thresh.evaluate(double.infinity), throwsArgumentError);
      expect(thresh.evaluate(0.10), TajweedDurationStatus.underheld);
      expect(thresh.evaluate(0.30), TajweedDurationStatus.valid);
      expect(thresh.evaluate(0.90), TajweedDurationStatus.overheld);
    });

  });

  group('SpanDurationCalculator bidirectional blank attribution', () {
    test('captures Madd gapAfter and Ghunnah bidirectional gapBefore+gapAfter', () {
      const maddSpan = PhoneticSpan(
        refStart: 1,
        refEnd: 3,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(goldenLen: 2),
      );
      final maddDur = SpanDurationCalculator.measure(
        span: maddSpan,
        touchedTokens: {1},
        wordRefEnd: 4,
        tokenDurations: [0.06, 0.08, 0.06],
        tokenStarts: [0.00, 0.06, 0.46],
        tokenEnds: [0.06, 0.14, 0.52],
        trackingTimestamps: [0.52],
      );
      // 0.08 base + (0.46 - 0.14) = 0.40s
      expect(maddDur, closeTo(0.40, 1e-6));

      const ghunnahSpan = PhoneticSpan(
        refStart: 1,
        refEnd: 2,
        refText: 'م',
        baseChar: 'م',
        ruleType: TajweedRuleType.ghunnah,
        rule: MushaddadGhunnahRule(2),
      );
      final ghunnahDur = SpanDurationCalculator.measure(
        span: ghunnahSpan,
        touchedTokens: {1},
        wordRefEnd: 3,
        tokenDurations: [0.04, 0.04, 0.04],
        tokenStarts: [0.00, 0.24, 0.44],
        tokenEnds: [0.04, 0.28, 0.48],
        trackingTimestamps: [0.48],
      );
      // 0.04 base + gapBefore(0.20) + gapAfter(0.16) = 0.40s
      expect(ghunnahDur, closeTo(0.40, 1e-6));
    });

    test('bounds word-final Madd duration using nextTokenStart when sliced', () {
      const wordEndMaddSpan = PhoneticSpan(
        refStart: 1,
        refEnd: 3,
        refText: 'uu',
        baseChar: 'u',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(goldenLen: 2),
      );

      // Without nextTokenStart at live frontier, returns null rather than leaking.
      expect(
        SpanDurationCalculator.measure(
          span: wordEndMaddSpan,
          touchedTokens: {1},
          wordRefEnd: 3,
          tokenDurations: [0.06, 0.06],
          tokenStarts: [0.00, 0.06],
          tokenEnds: [0.06, 0.12],
          trackingTimestamps: [0.12],
        ),
        isNull,
      );

      // With nextTokenStart=0.30, ignores trailing trackingTimestamps=0.95.
      final bounded = SpanDurationCalculator.measure(
        span: wordEndMaddSpan,
        touchedTokens: {1},
        wordRefEnd: 3,
        tokenDurations: [0.06, 0.06],
        tokenStarts: [0.00, 0.06],
        tokenEnds: [0.06, 0.12],
        trackingTimestamps: [0.12, 0.95],
        nextTokenStart: 0.30,
      );
      // 0.06 base + (0.30 - 0.12) = 0.24s
      expect(bounded, closeTo(0.24, 1e-6));
    });
  });

  group('TajweedTakeDecoder standalone model output extraction', () {
    test('formats tokens, extracts Qalqalah burst window, and extracts altProbs', () {
      final tokens = [
        const TajweedToken(
          id: 2,
          name: 'ق',
          firstMs: 0,
          peakMs: 0,
          lastMs: 40,
          confidence: 0.92,
        ),
        const TajweedToken(
          id: 1,
          name: '|',
          firstMs: 40,
          peakMs: 40,
          lastMs: 40,
          confidence: 1.0,
        ),
        const TajweedToken(
          id: 3,
          name: 'ل',
          firstMs: 400,
          peakMs: 400,
          lastMs: 440,
          confidence: 0.95,
        ),
      ];

      expect(TajweedTakeDecoder.formatDecodedText(tokens), 'قل');

      // Qalqalah head at 20ms per frame: endFrame = (40+40)~/20 = 4, window [6, 18)
      final qalProbs = List<double>.filled(24, 0.05);
      for (int f = 6; f < 18; f++) {
        qalProbs[f] = 0.85;
      }
      final score = TajweedTakeDecoder.extractTokenQalqalahScore(
        tokenIndex: 0,
        tokens: tokens,
        frameProbs: qalProbs,
        frameMs: 20,
        baseFrameMs: 40,
      );
      expect(score, closeTo(0.85, 1e-6));

      final frames = [
        TajweedFrame(
          index: 0,
          top: 2,
          topLogProb: log(0.7),
          runnerUp: 3,
          runnerUpLogProb: log(0.2),
          margin: log(0.7) - log(0.2),
          topK: const [2, 3, 0],
          topKLogProbs: [log(0.7), log(0.2), log(0.1)],
        ),
        TajweedFrame(
          index: 1,
          top: 2,
          topLogProb: log(0.8),
          runnerUp: 0,
          runnerUpLogProb: log(0.15),
          margin: log(0.8) - log(0.15),
          topK: const [2, 0, 3],
          topKLogProbs: [log(0.8), log(0.15), log(0.05)],
        ),
      ];

      final alts = TajweedTakeDecoder.extractTokenAltProbs(
        token: tokens[0],
        frames: frames,
        vocabNames: const ['<blk>', '|', 'ق', 'ل'],
        blankId: 0,
        wordBarId: 1,
        frameMs: 40,
      );
      expect(alts['ق'], closeTo(0.8, 1e-6));
      expect(alts['ل'], closeTo(0.2, 1e-6));
    });

    test('extractTokenAltProbs keeps long madd tokens (aa/ii/uu) separate from short vowels (a/i/u)', () {
      const token = TajweedToken(
        id: 2,
        name: 'aa',
        firstMs: 0,
        peakMs: 0,
        lastMs: 0,
        confidence: 0.7,
      );
      final frames = [
        TajweedFrame(
          index: 0,
          top: 2,
          topLogProb: log(0.60),
          runnerUp: 3,
          runnerUpLogProb: log(0.25),
          margin: log(0.60) - log(0.25),
          topK: const [2, 3, 4, 5, 6, 7],
          topKLogProbs: [
            log(0.60), // aa
            log(0.25), // a
            log(0.06), // ii
            log(0.04), // i
            log(0.03), // uu
            log(0.02), // u
          ],
        ),
      ];
      final alts = TajweedTakeDecoder.extractTokenAltProbs(
        token: token,
        frames: frames,
        vocabNames: const ['<blk>', '|', 'aa', 'a', 'ii', 'i', 'uu', 'u'],
        blankId: 0,
        wordBarId: 1,
        frameMs: 40,
      );
      expect(alts['aa'], closeTo(0.60, 1e-6));
      expect(alts['a'], closeTo(0.25, 1e-6));
      expect(alts['ii'], closeTo(0.06, 1e-6));
      expect(alts['i'], closeTo(0.04, 1e-6));
      expect(alts['uu'], closeTo(0.03, 1e-6));
      expect(alts['u'], closeTo(0.02, 1e-6));
      expect(alts.length, 6);
    });

    test('decodes TajweedHeads directly without any QuranRepository', () {
      final vocabNames = ['<blk>', '|', 'ق', 'a'];
      final qalValues = Float32List(20 * 3);
      for (int f = 4; f < 16; f++) {
        qalValues[f * 3 + 1] = 0.70;
        qalValues[f * 3 + 2] = 0.15;
      }
      final decoded = TajweedDecoded(
        tokens: const [
          TajweedToken(
            id: 2,
            name: 'ق',
            firstMs: 0,
            peakMs: 0,
            lastMs: 0,
            confidence: 0.9,
          ),
        ],
        frames: [
          TajweedFrame(
            index: 0,
            top: 2,
            topLogProb: log(0.9),
            runnerUp: 0,
            runnerUpLogProb: log(0.05),
            margin: log(0.9) - log(0.05),
            topK: const [2, 0],
            topKLogProbs: [log(0.9), log(0.05)],
          ),
        ],
        settled: 1,
        isFinal: true,
        wordBar: 1,
      );
      final heads = TajweedHeads(
        [
          TajweedHead(
            name: 'log_probs',
            kind: TajweedHeadKind.ctc,
            frameMs: 40,
            frames: 1,
            classes: 4,
            values: Float32List(4),
          ),
          TajweedHead(
            name: 'attr_qalqalah',
            kind: TajweedHeadKind.attribute,
            frameMs: 20,
            frames: 20,
            classes: 3,
            values: qalValues,
          ),
        ],
        decoded,
        vocabNames,
        0,
        0,
      );

      // Uses public TajweedTakeDecoder directly via TajweedTokens-less static helpers
      // and verifies strict missing head check via TajweedHeads.
      expect(heads['attr_qalqalah']?.frameMs, 20);
      expect(heads.decoded().isFinal, true);

      final headsNoLogProbs = TajweedHeads(
        [
          TajweedHead(
            name: 'attr_qalqalah',
            kind: TajweedHeadKind.attribute,
            frameMs: 20,
            frames: 20,
            classes: 3,
            values: qalValues,
          ),
        ],
        decoded,
        vocabNames,
        0,
        0,
      );
      expect(headsNoLogProbs['log_probs'], isNull);
    });

    test('rejects invalid frameMs/baseFrameMs instead of clamping', () {
      const tokens = [
        TajweedToken(
          id: 2,
          name: 'ق',
          firstMs: 0,
          peakMs: 0,
          lastMs: 40,
          confidence: 0.9,
        ),
      ];
      expect(
        () => TajweedTakeDecoder.extractTokenQalqalahScore(
          tokenIndex: 0,
          tokens: tokens,
          frameProbs: const [0.5, 0.5],
          frameMs: 0,
          baseFrameMs: 40,
        ),
        throwsA(
          isA<QuranTarteelException>().having(
            (e) => e.code,
            'code',
            QuranTarteelErrorCode.missingAcousticHead,
          ),
        ),
      );
      expect(
        () => TajweedTakeDecoder.extractTokenAltProbs(
          token: tokens.first,
          frames: const [],
          vocabNames: const ['<blk>', '|', 'ق'],
          blankId: 0,
          frameMs: 0,
        ),
        throwsA(
          isA<QuranTarteelException>().having(
            (e) => e.code,
            'code',
            QuranTarteelErrorCode.missingAcousticHead,
          ),
        ),
      );
      expect(
        TajweedTakeDecoder.formatDecodedText(
          const [
            TajweedToken(
              id: 2,
              name: 'ق',
              firstMs: 0,
              peakMs: 0,
              lastMs: 40,
              confidence: 0.9,
            ),
            TajweedToken(
              id: 7,
              name: '<sep>',
              firstMs: 40,
              peakMs: 40,
              lastMs: 40,
              confidence: 1.0,
            ),
            TajweedToken(
              id: 3,
              name: 'ل',
              firstMs: 80,
              peakMs: 80,
              lastMs: 120,
              confidence: 0.9,
            ),
          ],
          wordBarId: 7,
        ),
        'قل',
      );
    });

    test(
        'resolveQalqalahTauFromCalibration reads v4.0/v4.1 contexts.<ctx>.qalqalah and legacy sites fallback',
        () {
      // Real TajweedFormer V4 calibration.json schema (both 4.0.0 and 4.1.x):
      // qalqalah sits directly under contexts.<context>.qalqalah.
      final calV41 = TajweedCalibration.internal('''
{
  "format": "quranlab.tajweed-calibration/1",
  "model_id": "v4.1",
  "default_context": "c16_l128",
  "default_preset": "balanced",
  "contexts": {
    "c16_l128": {
      "qalqalah": {
        "status": "unverified",
        "tau": 0.433,
        "preset_tau": {
          "strict": 0.433,
          "balanced": 0.433
        }
      }
    },
    "c16_l64": {
      "qalqalah": {
        "status": "unverified",
        "tau": 0.4428
      }
    }
  }
}
''', '0' * 64);

      expect(
        TajweedTakeDecoder.resolveQalqalahTauFromCalibration(
          calV41,
          context: 'c16_l128',
        ),
        0.433,
      );
      expect(
        TajweedTakeDecoder.resolveQalqalahTauFromCalibration(
          calV41,
          context: 'c16_l128',
          preset: 'missing_preset',
        ),
        isNull,
      );
      expect(
        TajweedTakeDecoder.resolveQalqalahTauFromCalibration(
          calV41,
          context: 'c16_l64',
        ),
        0.4428,
      );

      // Legacy / sites-nested calibration fixture fallback.
      final calLegacy = TajweedCalibration.internal('''
{
  "format": "quranlab.tajweed-calibration/1",
  "default_context": "c16_l64",
  "default_preset": "balanced",
  "contexts": {
    "c16_l64": {
      "sites": {
        "qalqalah": {
          "status": "experimental",
          "tau": 0.2646,
          "preset_tau": {
            "strict": 0.2646,
            "balanced": 0.2646
          }
        }
      }
    },
    "c24_l256": {
      "sites": {
        "qalqalah": {
          "status": "experimental",
          "tau": 0.2119
        }
      }
    },
    "c8_l64": {
      "sites": {
        "qalqalah": {
          "status": "validated",
          "thresholds": {
            "balanced": 0.2851
          }
        }
      }
    }
  }
}
''', '0' * 64);

      expect(
        TajweedTakeDecoder.resolveQalqalahTauFromCalibration(
          calLegacy,
          context: 'c16_l64',
        ),
        0.2646,
      );
      expect(
        TajweedTakeDecoder.resolveQalqalahTauFromCalibration(
          calLegacy,
          context: 'c16_l64',
          preset: 'missing_preset',
        ),
        isNull,
      );
      expect(
        TajweedTakeDecoder.resolveQalqalahTauFromCalibration(
          calLegacy,
          context: 'c24_l256',
        ),
        0.2119,
      );
      expect(
        TajweedTakeDecoder.resolveQalqalahTauFromCalibration(
          calLegacy,
          context: 'c8_l64',
        ),
        0.2851,
      );
      expect(
        TajweedTakeDecoder.resolveQalqalahTauFromCalibration(
          calLegacy,
          context: 'unknown_ctx',
        ),
        isNull,
      );
    });

    test('TajweedEngine honors TajweedConfig.qalqalahTau when provided', () {
      const span = PhoneticSpan(
        refStart: 0,
        refEnd: 1,
        refText: 'ق',
        baseChar: 'ق',
        ruleType: TajweedRuleType.qalqalah,
        rule: QalqalahRule(1),
        isQalqalah: true,
        qalqalahLevel: 1,
      );
      const acoustics = TokenNeuralAcoustics(
        qalqalahScore: 0.35,
        confScore: 0.99,
      );

      // Default fallback tau (0.2646): 0.35 passes.
      const engineDefault = TajweedEngine(
        config: TajweedConfig(),
      );
      final defaultErrors = engineDefault.evaluateSpan(
        span: span,
        predText: 'ق',
        spanDuration: 0.10,
        spanAcoustics: acoustics,
        wordRefEnd: 1,
      );
      expect(defaultErrors, isEmpty);

      // Model 4.1 calibrated tau (0.433): 0.35 is flagged as underheld qalqalah.
      const engineV41 = TajweedEngine(
        config: TajweedConfig(qalqalahTau: 0.433),
      );
      final v41Errors = engineV41.evaluateSpan(
        span: span,
        predText: 'ق',
        spanDuration: 0.10,
        spanAcoustics: acoustics,
        wordRefEnd: 1,
      );
      expect(v41Errors, hasLength(1));
      expect(v41Errors.single.expectedRule?.ruleType, TajweedRuleType.qalqalah);
    });

    test(
        'extractTokenQalqalahScore stays inside [e+2, e+14) without next-word bleed or partial-tail inflation',
        () {
      final tokens = [
        const TajweedToken(
          id: 2,
          name: 'د',
          firstMs: 0,
          peakMs: 0,
          lastMs: 40,
          confidence: 0.95,
        ),
        const TajweedToken(
          id: 1,
          name: '|',
          firstMs: 40,
          peakMs: 40,
          lastMs: 40,
          confidence: 1.0,
        ),
        const TajweedToken(
          id: 3,
          name: 'ل',
          firstMs: 280,
          peakMs: 280,
          lastMs: 320,
          confidence: 0.95,
        ),
      ];

      // endFrame = (40+40)~/20 = 4, canonical window = [6, 18), next word starts at 14.
      // Put strong burst ONLY after next word starts [14, 30) and zero in [6, 14).
      final lateBurstProbs = List<double>.filled(32, 0.0);
      for (int f = 14; f < 30; f++) {
        lateBurstProbs[f] = 0.95;
      }
      final scoreNextWord = TajweedTakeDecoder.extractTokenQalqalahScore(
        tokenIndex: 0,
        tokens: tokens,
        frameProbs: lateBurstProbs,
        frameMs: 20,
        baseFrameMs: 40,
      );
      expect(scoreNextWord, closeTo(0.0, 1e-6));

      // Partial tail at chunk end: only 2 frames [6, 8) exist at 0.36 noise.
      // Normalized by full 12-frame window => 0.72 / 12 = 0.06 (does not falsely pass tau=0.2646).
      final partialTailProbs = List<double>.filled(8, 0.36);
      final scorePartial = TajweedTakeDecoder.extractTokenQalqalahScore(
        tokenIndex: 0,
        tokens: tokens,
        frameProbs: partialTailProbs,
        frameMs: 20,
        baseFrameMs: 40,
      );
      expect(scorePartial, closeTo(0.06, 1e-6));
    });

    test('resolveQalqalahTauFromCalibration reads thresholds inside contexts.<ctx>.qalqalah',
        () {
      final cal = TajweedCalibration.internal('''
{
  "format": "quranlab.tajweed-calibration/1",
  "default_context": "c16_l64",
  "default_preset": "balanced",
  "contexts": {
    "c16_l64": {
      "qalqalah": {
        "thresholds": {
          "balanced": 0.3912
        }
      }
    }
  }
}
''', '0' * 64);

      expect(
        TajweedTakeDecoder.resolveQalqalahTauFromCalibration(
          cal,
          context: 'c16_l64',
        ),
        closeTo(0.3912, 1e-6),
      );
    });

    test('TajweedEngine emits Qalqalah diagnostic logs when onDebugLog is provided',
        () {
      final logs = <String>[];
      final engine = TajweedEngine(
        config: const TajweedConfig(checkQalqalah: true, qalqalahTau: 0.433),
        onDebugLog: logs.add,
      );

      final errs = engine.evaluateWordAlignments(
        alignments: const [
          PhonemeGroupAlignment(
            refIdx: 0,
            predIdx: 0,
            opType: AlignmentOp.match,
          ),
        ],
        fullPhonemes: 'د',
        wordBoundaries: const [0, 1],
        currentAsrText: 'د',
        trackingTimestamps: const [0.48],
        trackingAcoustics: const [TokenNeuralAcoustics(qalqalahScore: 0.18)],
        charTokenIndices: const [0],
        tokenDurations: const [0.04],
        tokenStarts: const [0.0],
        tokenEnds: const [0.04],
        startWordId: 0,
        nextWordId: 1,
        expectedWordRules: const [
          WordTajweedRule(
            ruleId: 8,
            goldenLen: 0,
            qalqalahExpected: 2,
          ),
        ],
        charRuleClasses: const [1],
      );

      expect(errs[0], hasLength(1));
      expect(
        logs.any((l) => l.contains('score=0.1800') && l.contains('tau=0.4330') && l.contains('pass=false')),
        isTrue,
      );

      logs.clear();
      final waslErrs = engine.evaluateWordAlignments(
        alignments: const [
          PhonemeGroupAlignment(
            refIdx: 0,
            predIdx: 0,
            opType: AlignmentOp.match,
          ),
          PhonemeGroupAlignment(
            refIdx: 1,
            predIdx: 1,
            opType: AlignmentOp.match,
          ),
        ],
        fullPhonemes: 'دu',
        wordBoundaries: const [0, 2],
        currentAsrText: 'دu',
        trackingTimestamps: const [0.04, 0.48],
        trackingAcoustics: const [
          TokenNeuralAcoustics(qalqalahScore: 0.05),
          TokenNeuralAcoustics(),
        ],
        charTokenIndices: const [0, 1],
        tokenDurations: const [0.04, 0.04],
        tokenStarts: const [0.0, 0.04],
        tokenEnds: const [0.04, 0.08],
        startWordId: 0,
        nextWordId: 1,
        expectedWordRules: const [
          WordTajweedRule(
            ruleId: 8,
            goldenLen: 0,
            qalqalahExpected: 2,
          ),
        ],
        charRuleClasses: const [1, 0],
      );

      expect(waslErrs, isEmpty);
      expect(logs, isEmpty);
    });
  });

  group('QuranRepository.loadBundled', () {
    test('loads bundled words_phonemes.json asset', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final repo = await QuranRepository.loadBundled();
      expect(repo.isLoaded, isTrue);
      expect(repo.surahCount, 114);
      expect(repo.getSurahWords(1).length, greaterThan(0));
    });
  });
}
