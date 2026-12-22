import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:quran_tarteel/src/tajweed/tajweed_engine.dart';

import 'sequencer_harness.dart';

void main() {
  group('CalibrationProfile & qalqalahTau defaults', () {
    test('TajweedConfig.qalqalahTau defaults to null (no fabricated fallback)', () {
      const cfg = TajweedConfig();
      expect(cfg.qalqalahTau, isNull);
    });

    test('parses valid calibration JSON and resolves presets', () {
      const json = '''
      {
        "model_id": "test-model",
        "default_context": "stream",
        "default_preset": "balanced",
        "contexts": {
          "stream": {
            "qalqalah": {
              "status": "ok",
              "tau": 0.42,
              "preset_tau": {
                "strict": 0.65,
                "balanced": 0.45,
                "lenient": 0.25
              }
            }
          },
          "off_ctx": {
            "qalqalah": { "status": "off", "tau": 0.5 }
          }
        }
      }
      ''';

      final profile = CalibrationProfile.tryParseJson(json);
      expect(profile, isNotNull);
      expect(profile!.modelId, 'test-model');
      expect(profile.contextId, 'stream');
      expect(profile.qalqalahTau, 0.42);
      expect(profile.resolvedQalqalahTau(), 0.45);
      expect(profile.resolvedQalqalahTau('strict'), 0.65);
      expect(profile.resolvedQalqalahTau('unknown_preset'), isNull);

      final offProfile =
          CalibrationProfile.tryParseJson(json, context: 'off_ctx');
      expect(offProfile, isNotNull);
      expect(offProfile!.qalqalahTau, isNull);
      expect(offProfile.resolvedQalqalahTau(), isNull);
    });

    test('returns null on malformed JSON or unknown context', () {
      expect(CalibrationProfile.tryParseJson(''), isNull);
      expect(CalibrationProfile.tryParseJson('{bad json'), isNull);
      expect(
        CalibrationProfile.tryParseJson(
          '{"contexts": {"a": {}}}',
          context: 'missing',
        ),
        isNull,
      );
    });
  });

  group('TajweedTakeDecoder extractors', () {
    TajweedToken tok(int id, String name, int firstMs, int lastMs) =>
        TajweedToken(
          id: id,
          name: name,
          firstMs: firstMs,
          lastMs: lastMs,
          peakMs: firstMs,
          confidence: 0.99,
        );

    test('extractTokenQalqalah computes mean over 240ms window [e+2, e+14)', () {
      // baseFrameMs=20, lastMs=0 -> e=1, winStart=3, windowFrames=12 -> [3, 15)
      final probs = List<double>.filled(20, 0.0);
      for (int f = 3; f < 15; f++) {
        probs[f] = 0.6;
      }
      final covered = List<bool>.filled(20, true);
      final complete = TajweedTakeDecoder.extractTokenQalqalah(
        tokenIndex: 0,
        tokens: [tok(1, 'ق', 0, 0)],
        frameProbs: probs,
        frameCovered: covered,
        frameMs: 20,
        baseFrameMs: 20,
      );
      expect(complete.isComplete, isTrue);
      expect(complete.hasGap, isFalse);
      expect(complete.coveredFrames, 12);
      expect(complete.expectedFrames, 12);
      expect(complete.score, closeTo(0.6, 1e-9));

      // Incomplete trailing window
      final incomplete = TajweedTakeDecoder.extractTokenQalqalah(
        tokenIndex: 0,
        tokens: [tok(1, 'ق', 0, 0)],
        frameProbs: probs.sublist(0, 10),
        frameCovered: covered.sublist(0, 10),
        frameMs: 20,
        baseFrameMs: 20,
      );
      expect(incomplete.isComplete, isFalse);
      expect(incomplete.hasGap, isFalse);
      expect(incomplete.score, isNull);

      // Gapped window
      final gappedCovered = List<bool>.from(covered)..[7] = false;
      final gapped = TajweedTakeDecoder.extractTokenQalqalah(
        tokenIndex: 0,
        tokens: [tok(1, 'ق', 0, 0)],
        frameProbs: probs,
        frameCovered: gappedCovered,
        frameMs: 20,
        baseFrameMs: 20,
      );
      expect(gapped.isComplete, isFalse);
      expect(gapped.hasGap, isTrue);
      expect(gapped.score, isNull);

      // winStart past end
      final beyond = TajweedTakeDecoder.extractTokenQalqalah(
        tokenIndex: 0,
        tokens: [tok(1, 'ق', 0, 0)],
        frameProbs: [0.5],
        frameCovered: [true],
        frameMs: 20,
        baseFrameMs: 20,
      );
      expect(beyond.isComplete, isFalse);
      expect(beyond.score, isNull);

      // Invalid frameMs throws missingAcousticHead
      expect(
        () => TajweedTakeDecoder.extractTokenQalqalah(
          tokenIndex: 0,
          tokens: [tok(1, 'ق', 0, 0)],
          frameProbs: probs,
          frameCovered: covered,
          frameMs: 0,
          baseFrameMs: 20,
        ),
        throwsA(
          isA<QuranTarteelException>().having(
            (e) => e.code,
            'code',
            QuranTarteelErrorCode.missingAcousticHead,
          ),
        ),
      );
    });

    test('extractTokenAltProbs takes peak prob, skips blank/wordBar, enforces minKeepProb', () {
      const vocab = ['<blank>', '|', 'a', 'aa', 'ق', '<pad>'];
      final frames = [
        TajweedFrame(
          index: 0,
          top: 0,
          topLogProb: log(0.9),
          runnerUp: 1,
          runnerUpLogProb: log(0.8),
          margin: log(0.9) - log(0.8),
          topK: [0, 1, 2, 3, 5],
          topKLogProbs: [log(0.9), log(0.8), log(0.2), log(0.001), log(0.5)],
        ),
        TajweedFrame(
          index: 1,
          top: 2,
          topLogProb: log(0.7),
          runnerUp: 4,
          runnerUpLogProb: log(0.4),
          margin: log(0.7) - log(0.4),
          topK: [2, 4],
          topKLogProbs: [log(0.7), log(0.4)],
        ),
      ];
      final probs = TajweedTakeDecoder.extractTokenAltProbs(
        token: tok(2, 'a', 0, 20),
        frames: frames,
        vocabNames: vocab,
        blankId: 0,
        wordBarId: 1,
        minKeepProb: 0.01,
        frameMs: 20,
      );
      expect(probs.containsKey('<blank>'), isFalse);
      expect(probs.containsKey('|'), isFalse);
      expect(probs.containsKey('<pad>'), isFalse);
      expect(probs.containsKey('aa'), isFalse); // below minKeepProb
      expect(probs['a'], closeTo(0.7, 1e-6)); // peak across frames 0..1
      expect(probs['ق'], closeTo(0.4, 1e-6));

      // Mismatched topK / topKLogProbs throws
      expect(
        () => TajweedTakeDecoder.extractTokenAltProbs(
          token: tok(2, 'a', 0, 20),
          frames: [
            TajweedFrame(
              index: 0,
              top: 2,
              topLogProb: log(0.5),
              runnerUp: 3,
              runnerUpLogProb: log(0.1),
              margin: log(0.5) - log(0.1),
              topK: [2, 3],
              topKLogProbs: [log(0.5)],
            ),
          ],
          vocabNames: vocab,
          blankId: 0,
          frameMs: 20,
        ),
        throwsA(isA<QuranTarteelException>()),
      );
    });
  });

  group('TajweedEngine rules & SpanDurationCalculator', () {
    test('evaluates Madd, Shaddah, Ghunnah, and PlainLetter durations by speed', () {
      const engineNormal = TajweedEngine(
        config: TajweedConfig(
          checkMadd: true,
          checkShaddah: true,
          checkGhunnah: true,
          checkPlainLetters: true,
          checkQalqalah: false,
          checkTashkeel: false,
          checkLetterSwap: false,
        ),
        recitationSpeed: RecitationSpeed.normal,
      );

      final maddSpan = PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: TajweedRuleFactory.instantiateFromId(1, RecitationSpeed.normal),
      );
      expect(
        engineNormal.evaluateSpan(
          span: maddSpan,
          predText: 'aa',
          spanDuration: 0.05,
          wordRefEnd: 4,
        ).single.durationStatus,
        TajweedDurationStatus.underheld,
      );
      expect(
        engineNormal.evaluateSpan(
          span: maddSpan,
          predText: 'aa',
          spanDuration: 0.30,
          wordRefEnd: 4,
        ),
        isEmpty,
      );
      expect(
        engineNormal.evaluateSpan(
          span: maddSpan,
          predText: 'aa',
          spanDuration: 1.20,
          wordRefEnd: 4,
        ).single.durationStatus,
        TajweedDurationStatus.overheld,
      );

      // Slow speed expects longer Madd (normal min=0.15, slow min=0.18)
      final ghunnahSpan = PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'نن',
        baseChar: 'ن',
        ruleType: TajweedRuleType.ghunnah,
        rule: TajweedRuleFactory.instantiateFromId(10, RecitationSpeed.normal, 2),
      );
      expect(
        engineNormal.evaluateSpan(
          span: ghunnahSpan,
          predText: 'نن',
          spanDuration: 0.15,
          wordRefEnd: 4,
        ).single.durationStatus,
        TajweedDurationStatus.underheld,
      );
      expect(
        engineNormal.evaluateSpan(
          span: ghunnahSpan,
          predText: 'نن',
          spanDuration: 0.30,
          wordRefEnd: 4,
        ),
        isEmpty,
      );

      final shaddahSpan = PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'بب',
        baseChar: 'ب',
        ruleType: TajweedRuleType.shaddah,
        rule: TajweedRuleFactory.instantiateFromId(9, RecitationSpeed.normal),
      );
      expect(
        engineNormal.evaluateSpan(
          span: shaddahSpan,
          predText: 'بب',
          spanDuration: 0.10,
          wordRefEnd: 4,
        ).single.durationStatus,
        TajweedDurationStatus.underheld,
      );

      final plainSpan = const PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'كa',
        baseChar: 'ك',
        ruleType: TajweedRuleType.plainLetter,
        rule: PlainLetterRule(),
      );
      expect(
        engineNormal.evaluateSpan(
          span: plainSpan,
          predText: 'كa',
          spanDuration: 0.60,
          wordRefEnd: 4,
        ).single.durationStatus,
        TajweedDurationStatus.overheld,
      );
      expect(
        engineNormal.evaluateSpan(
          span: plainSpan,
          predText: 'كa',
          spanDuration: 0.12,
          wordRefEnd: 4,
        ),
        isEmpty,
      );
    });

    test('distinguishes tashkeel swap from terminal vowel drop and detects letter swap', () {
      const engine = TajweedEngine(
        config: TajweedConfig(
          checkMadd: false,
          checkShaddah: false,
          checkGhunnah: false,
          checkQalqalah: false,
          checkTashkeel: true,
          checkLetterSwap: true,
        ),
      );
      const midSpan = PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'كa',
        baseChar: 'ك',
        ruleType: TajweedRuleType.plainLetter,
        rule: PlainLetterRule(),
      );
      // Vowel swap
      final vSwap = engine.evaluateSpan(
        span: midSpan,
        predText: 'كi',
        spanDuration: 0.1,
        wordRefEnd: 4,
      );
      expect(vSwap.single.errorType, ErrorCategory.tashkeel);
      expect(vSwap.single.speechErrorType, SpeechErrorType.replace);

      // Terminal vowel drop at word end is ignored
      const endSpan = PhoneticSpan(
        refStart: 2,
        refEnd: 4,
        refText: 'بa',
        baseChar: 'ب',
        ruleType: TajweedRuleType.plainLetter,
        rule: PlainLetterRule(),
      );
      expect(
        engine.evaluateSpan(
          span: endSpan,
          predText: 'ب',
          spanDuration: 0.1,
          wordRefEnd: 4,
        ),
        isEmpty,
      );

      // Letter swap
      final lSwap = engine.evaluateSpan(
        span: midSpan,
        predText: 'قa',
        spanDuration: 0.1,
        wordRefEnd: 4,
      );
      expect(lSwap.single.errorType, ErrorCategory.normal);
      expect(lSwap.single.speechErrorType, SpeechErrorType.replace);
    });

    test('missing qalqalahTau throws when checkQalqalah is enabled', () {
      const engine = TajweedEngine(
        config: TajweedConfig(
          checkMadd: false,
          checkShaddah: false,
          checkGhunnah: false,
          checkQalqalah: true,
          checkTashkeel: false,
          checkLetterSwap: false,
          qalqalahTau: null,
        ),
      );
      const qSpan = PhoneticSpan(
        refStart: 0,
        refEnd: 1,
        refText: 'ق',
        baseChar: 'ق',
        ruleType: TajweedRuleType.qalqalah,
        rule: QalqalahRule(2),
        isQalqalah: true,
        qalqalahLevel: 2,
      );
      expect(
        () => engine.evaluateSpan(
          span: qSpan,
          predText: 'ق',
          spanDuration: 0.1,
          wordRefEnd: 1,
        ),
        throwsA(
          isA<QuranTarteelException>().having(
            (e) => e.code,
            'code',
            QuranTarteelErrorCode.missingCalibrationThreshold,
          ),
        ),
      );
    });

    test('SpanDurationCalculator returns null at live word-end pause frontier', () {
      const maddSpan = PhoneticSpan(
        refStart: 0,
        refEnd: 2,
        refText: 'aa',
        baseChar: 'a',
        ruleType: TajweedRuleType.maddNormal,
        rule: MaddRule(goldenLen: 2),
      );
      final dur = SpanDurationCalculator.measure(
        span: maddSpan,
        touchedTokens: {0},
        wordRefEnd: 2,
        tokenDurations: [0.10],
        tokenStarts: [0.0],
        tokenEnds: [0.10],
        trackingTimestamps: [0.10],
      );
      expect(dur, isNull);
    });
  });

  group('Pending Qalqalah revision-2 lifecycle in DictationSequencer', () {
    const qRule = WordTajweedRule(ruleId: 8, goldenLen: 1, qalqalahExpected: 2);
    final qWords = ['قaلaق', 'نaظaرa', 'خaرaجa'];
    // charRuleClasses: mark final 'ق' (index 4) of word 0 as class 1
    final qClasses = [
      0, 0, 0, 0, 1, // word 0 ('قaلaق')
      0, 0, 0, 0, 0, 0, // word 1
      0, 0, 0, 0, 0, 0, // word 2
    ];
    const qConfig = TrackerConfig(
      tajweed: TajweedConfig(
        checkMadd: false,
        checkShaddah: false,
        checkGhunnah: false,
        checkQalqalah: true,
        checkTashkeel: false,
        checkLetterSwap: false,
        qalqalahTau: 0.50,
      ),
    );

    test('emits revision-2 tajweedWarning when incomplete window later fails tau', () {
      final h = SequencerHarness.fromWords(
        qWords,
        isTajweed: true,
        wordRules: const [[qRule], [], []],
        charRuleClasses: qClasses,
        config: qConfig,
      );
      final seg1 = '${qWords[0]}${qWords[1]}';
      // Chunk 1: live speech, Qalqalah window incomplete
      h.feed(
        seg1,
        isNewSegment: true,
        isFinal: false,
        speech: true,
        neuralAcoustics: List.filled(
          seg1.length,
          const TokenNeuralAcoustics(
            qalqalahScore: null,
            isQalqalahComplete: false,
            hasQalqalahGap: false,
          ),
        ),
      );
      final w0PlacementsBefore =
          h.placements.where((p) => p.wordIndex == 0).length;
      expect(w0PlacementsBefore, 1);
      expect(h.latestVerdicts[0], WordEvaluationVerdict.correct);
      final cursorAfterChunk1 = h.seq.targetWordCursor;

      // Chunk 2: window completes with score 0.20 < tau 0.50
      h.feed(
        seg1,
        isNewSegment: false,
        isFinal: false,
        speech: true,
        neuralAcoustics: List.filled(
          seg1.length,
          const TokenNeuralAcoustics(
            qalqalahScore: 0.20,
            isQalqalahComplete: true,
            hasQalqalahGap: false,
          ),
        ),
      );
      final w0Verdicts = h.verdicts.where((v) => v.wordIndex == 0).toList();
      expect(w0Verdicts, hasLength(2));
      expect(w0Verdicts[0].revision, 1);
      expect(w0Verdicts[0].verdict, WordEvaluationVerdict.correct);
      expect(w0Verdicts[1].revision, 2);
      expect(w0Verdicts[1].verdict, WordEvaluationVerdict.tajweedWarning);
      expect(w0Verdicts[1].generation, w0Verdicts[0].generation);
      // Must NOT emit a second placement or move cursor!
      expect(h.placements.where((p) => p.wordIndex == 0).length, 1);
      expect(h.seq.targetWordCursor, cursorAfterChunk1);
    });

    test('does not emit revision-2 warning when score >= tau or gap occurs', () {
      final hOk = SequencerHarness.fromWords(
        qWords,
        isTajweed: true,
        wordRules: const [[qRule], [], []],
        charRuleClasses: qClasses,
        config: qConfig,
      );
      final seg1 = '${qWords[0]}${qWords[1]}';
      hOk.feed(
        seg1,
        isNewSegment: true,
        isFinal: false,
        speech: true,
        neuralAcoustics: List.filled(
          seg1.length,
          const TokenNeuralAcoustics(isQalqalahComplete: false),
        ),
      );
      hOk.feed(
        seg1,
        isNewSegment: false,
        isFinal: true,
        speech: false,
        neuralAcoustics: List.filled(
          seg1.length,
          const TokenNeuralAcoustics(
            qalqalahScore: 0.80,
            isQalqalahComplete: true,
          ),
        ),
      );
      expect(hOk.verdicts.where((v) => v.wordIndex == 0), hasLength(1));
      expect(hOk.latestVerdicts[0], WordEvaluationVerdict.correct);

      final hGap = SequencerHarness.fromWords(
        qWords,
        isTajweed: true,
        wordRules: const [[qRule], [], []],
        charRuleClasses: qClasses,
        config: qConfig,
      );
      hGap.feed(
        seg1,
        isNewSegment: true,
        isFinal: false,
        speech: true,
        neuralAcoustics: List.filled(
          seg1.length,
          const TokenNeuralAcoustics(isQalqalahComplete: false),
        ),
      );
      hGap.feed(
        seg1,
        isNewSegment: false,
        isFinal: true,
        speech: false,
        neuralAcoustics: List.filled(
          seg1.length,
          const TokenNeuralAcoustics(
            qalqalahScore: null,
            isQalqalahComplete: false,
            hasQalqalahGap: true,
          ),
        ),
      );
      expect(hGap.verdicts.where((v) => v.wordIndex == 0), hasLength(1));
    });

    test('isTajweed=false skips Tajweed checks even with short durations', () {
      final h = SequencerHarness.fromWords(
        qWords,
        isTajweed: false,
        wordRules: const [[qRule], [], []],
        charRuleClasses: qClasses,
        config: qConfig,
      );
      h.feed(
        qWords.join(),
        isFinal: true,
        neuralAcoustics: List.filled(
          qWords.join().length,
          const TokenNeuralAcoustics(
            qalqalahScore: 0.01,
            isQalqalahComplete: true,
          ),
        ),
      );
      expect(h.latestVerdicts[0], WordEvaluationVerdict.correct);
      expect(h.verdicts.every((v) => v.tajweedErrors == null), isTrue);
    });

    test('lookback drops invalidated pending Qalqalah so stale revision-2 never fires', () {
      // Include a 5th word so cursor=4 stays < wordCount=5 (active track).
      // Allow lookback to correct (green) words explicitly since default is
      // {skipped, tajweedWarning}.
      final h = SequencerHarness.fromWords(
        const ['سaمiعa', 'كaتaبa', 'قaلaق', 'ذaهaبa', 'نaظaرa'],
        isTajweed: true,
        wordRules: const [[], [], [qRule], [], []],
        charRuleClasses: const [
          0, 0, 0, 0, 0, 0, // 0
          0, 0, 0, 0, 0, 0, // 1
          0, 0, 0, 0, 1, // 2 ('قaلaق')
          0, 0, 0, 0, 0, 0, // 3
          0, 0, 0, 0, 0, 0, // 4
        ],
        config: qConfig.copyWith(
          policy: const MatchingPolicy(
            lookbackTargetVerdicts: {
              WordEvaluationVerdict.skipped,
              WordEvaluationVerdict.tajweedWarning,
              WordEvaluationVerdict.correct,
            },
          ),
        ),
      );
      final firstFour = [for (int i = 0; i < 4; i++) h.word(i)].join();
      h.feed(
        firstFour,
        isNewSegment: true,
        isFinal: false,
        speech: true,
        neuralAcoustics: List.filled(
          firstFour.length,
          const TokenNeuralAcoustics(isQalqalahComplete: false),
        ),
      );
      // Lookback via new segment invalidates word 2's committed verdict & pending Qalqalah.
      h.feed(
        '${h.word(0)}${h.word(1)}',
        isNewSegment: true,
        isFinal: false,
        speech: true,
        neuralAcoustics: List.filled(
          h.word(0).length + h.word(1).length,
          const TokenNeuralAcoustics(
            qalqalahScore: 0.10,
            isQalqalahComplete: true,
          ),
        ),
      );
      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.newWordIndex, 0);
      expect(h.reanchors.single.newGenerations.keys, contains(2));
      final staleRev2 = h.verdicts
          .where((v) => v.wordIndex == 2 && v.revision == 2)
          .toList();
      expect(staleRev2, isEmpty);
    });
  });

  group('Real Quran Tajweed smoke tests', () {
    late QuranRepository repo;

    setUpAll(() {
      final jsonStr = File('assets/words_phonemes.json').readAsStringSync();
      repo = QuranRepository()..loadJsonString(jsonStr);
    });

    test('Surah 1 and Surah 112 run cleanly with isTajweed=true and calibrated tau', () {
      const cfg = TrackerConfig(
        tajweed: TajweedConfig(qalqalahTau: 0.40),
      );
      for (final surah in [1, 112]) {
        final track = repo.buildSurahTrack(surah);
        final h = SequencerHarness.fromTrack(
          track,
          isTajweed: true,
          config: cfg,
        );
        final n = track.fullPhonemes.length;
        // Provide comfortable durations & high qalqalah score so no spurious crash/throw
        h.feed(
          track.fullPhonemes,
          isFinal: true,
          tokenDurations: List.filled(n, 0.30),
          tokenStarts: List.generate(n, (i) => i * 0.30),
          tokenEnds: List.generate(n, (i) => (i + 1) * 0.30),
          timestamps: List.generate(n, (i) => (i + 1) * 0.30),
          neuralAcoustics: List.filled(
            n,
            const TokenNeuralAcoustics(
              qalqalahScore: 0.90,
              isQalqalahComplete: true,
            ),
          ),
        );
        expect(h.seq.targetWordCursor, track.wordCount);
        expect(h.skippedCount, 0);
      }
    });
  });
}
