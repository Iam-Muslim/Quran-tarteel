import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:quran_tarteel/src/dictation/worker.dart';
import 'package:quran_tarteel/src/tajweed/tajweed_engine.dart';

import 'sequencer_harness.dart';

class _Vocab implements TajweedTokens {
  @override
  final List<String> names;
  const _Vocab(this.names);
  @override
  int get blank => 0;
  @override
  int? get wordBar => 1;
  @override
  int get count => names.length;
  @override
  String name(int id) => names[id];
  @override
  int? id(String name) => names.indexOf(name);
}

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

    test('extractTokenQalqalah finds the 240ms burst window near the spike', () {
      // Spike at frame 0: windows of 12 frames that start in [0, 12].
      final probs = List<double>.filled(24, 0.0);
      for (int f = 7; f < 19; f++) {
        probs[f] = 0.6;
      }
      final covered = List<bool>.filled(24, true);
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
      expect(complete.coveredFrames, 24);
      expect(complete.expectedFrames, 24);
      expect(complete.score, closeTo(0.6, 1e-9));

      // Incomplete trailing window
      final incomplete = TajweedTakeDecoder.extractTokenQalqalah(
        tokenIndex: 0,
        tokens: [tok(1, 'ق', 0, 0)],
        frameProbs: probs.sublist(0, 20),
        frameCovered: covered.sublist(0, 20),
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

      // Spike past the frames heard so far
      final beyond = TajweedTakeDecoder.extractTokenQalqalah(
        tokenIndex: 0,
        tokens: [tok(1, 'ق', 40, 40)],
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

  test('decodeChunk keeps the letters heard just before a token', () {
    const names = ['<blank>', '|', 'a', 'م', 'ء', 'ن'];
    // [heard]: the letter of a 40 ms frame that lost to the blank, or two when
    // the model wavers. The letter `ن` is written from frame 30 on.
    TokenNeuralAcoustics decode(Map<int, List<int>> heard) {
      final frames = [
        for (int f = 0; f < 32; f++)
          TajweedFrame(
            index: f,
            top: f < 30 ? 0 : 5,
            topLogProb: log(0.6),
            runnerUp: 2,
            runnerUpLogProb: log(0.01),
            margin: 0.1,
            topK: [f < 30 ? 0 : 5, ...?heard[f]],
            topKLogProbs: [
              log(0.6),
              for (final _ in heard[f] ?? const <int>[])
                log(0.38 / heard[f]!.length),
            ],
          ),
      ];
      return TajweedTakeDecoder(
        vocab: const _Vocab(names),
        requireQalqalahHead: false,
      ).decodeChunk(
        TajweedChunk(
          index: 0,
          startMs: 0,
          endMs: 1280,
          firstFrame: 0,
          speech: true,
          backend: const TajweedBackend(
            kind: TajweedBackendKind.cpu,
            name: 'cpu',
            stage: TajweedBackendStage.cpu,
          ),
          heads: TajweedHeads(
            [
              TajweedHead(
                name: 'log_probs',
                kind: TajweedHeadKind.ctc,
                frameMs: 40,
                frames: 32,
                classes: 1,
                values: Float32List(32),
              ),
            ],
            null,
            names,
            0,
            0,
          ),
          decoded: TajweedDecoded(
            tokens: const [
              TajweedToken(
                id: 5,
                name: 'ن',
                firstMs: 1200,
                peakMs: 1200,
                lastMs: 1240,
                confidence: 1,
              ),
            ],
            frames: frames,
            settled: 0,
            isFinal: false,
            wordBar: 1,
          ),
        ),
      ).neuralAcoustics.single;
    }

    // Not the sound of a second before, nor the start of the letter itself.
    final loose = decode({2: [3], 24: [4], 29: [5]});
    expect(loose.faintBefore.keys, ['ء']);
    expect(loose.whisperedBefore, isEmpty);

    // Three weak letters close together are a whispered word, however long ago.
    final whispered = decode({5: [4], 8: [2], 11: [3], 29: [5]});
    expect([for (final w in whispered.whisperedBefore) w.token], ['ء', 'a', 'م']);
    // Counted from the end of the written letter, at 1.28 s.
    expect(whispered.whisperedBefore.first.start, closeTo(0.2 - 1.28, 1e-9));
    expect(whispered.faintBefore, isEmpty);
    // Not when they are far apart, or when the model wavers, as in noise.
    expect(decode({1: [4], 13: [2], 25: [3]}).whisperedBefore, isEmpty);
    expect(
      decode({5: [4], 8: [2, 5], 11: [3]}).whisperedBefore,
      isEmpty,
    );
  });

  group('TajweedEngine rules & SpanDurationCalculator', () {
    test('each speed has its own limits, and only fast accepts a two-count Aared', () {
      for (final int id in [1, 2, 3, 4, 5, 6, 7, 9, 10]) {
        final rule =
            TajweedRuleFactory.instantiateFromId(id, RecitationSpeed.normal, 2);
        final [fast, normal, slow] = [
          for (final s in RecitationSpeed.values) rule.getThreshold(s),
        ];
        expect(fast.minSeconds, lessThan(normal.minSeconds));
        expect(normal.minSeconds, lessThan(slow.minSeconds));
        expect(fast.maxSeconds, lessThanOrEqualTo(normal.maxSeconds));
        expect(normal.maxSeconds, lessThan(slow.maxSeconds));
      }
      for (final int id in [5, 7]) {
        for (final (speed, counts, status) in [
          (RecitationSpeed.fast, 2, TajweedDurationStatus.valid),
          (RecitationSpeed.normal, 2, TajweedDurationStatus.underheld),
          (RecitationSpeed.normal, 4, TajweedDurationStatus.valid),
          (RecitationSpeed.slow, 2, TajweedDurationStatus.underheld),
          (RecitationSpeed.slow, 4, TajweedDurationStatus.underheld),
          (RecitationSpeed.slow, 6, TajweedDurationStatus.valid),
        ]) {
          final aared = TajweedRuleFactory.instantiateFromId(id, speed, 2);
          final natural = TajweedRuleFactory.instantiateFromId(1, speed, 2);
          final double count = natural.getThreshold(speed).targetSeconds / 2;
          expect(
            aared.checkDurationStatus(count * counts, speed),
            status,
            reason: '$id ${speed.name} $counts',
          );
        }
      }
    });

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

      // Slow speed expects a longer hold.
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

    // The model writes a letter as a 0.08 s spike; the hold is the gap up to
    // the next letter. Every hold the table allows must measure as valid.
    double? measure(TajweedRule rule, RecitationSpeed speed, double hold,
            {int lastWordToken = 2, Set<int> stopsAfter = const {}}) =>
        SpanDurationCalculator.measure(
          span: PhoneticSpan(
            refStart: 1,
            refEnd: 3,
            refText: rule.ruleType.isMadd ? 'aa' : 'نن',
            baseChar: rule.ruleType.isMadd ? 'a' : 'ن',
            ruleType: rule.ruleType,
            rule: rule,
          ),
          prevSpan: const PhoneticSpan(
            refStart: 0,
            refEnd: 1,
            refText: 'ك',
            baseChar: 'ك',
            ruleType: TajweedRuleType.plainLetter,
            rule: PlainLetterRule(),
          ),
          touchedTokens: {1},
          lastWordToken: lastWordToken,
          stopsAfter: stopsAfter,
          tokenStarts: [0, 0.08, 0.08 + hold],
          tokenEnds: [0.08, 0.16, 0.16 + hold],
          speed: speed,
        );

    for (final speed in RecitationSpeed.values) {
      for (final id in [1, 2, 3, 4, 5, 6, 7, 9, 10]) {
        final rule = TajweedRuleFactory.instantiateFromId(id, speed, 2);
        test('measures every allowed hold: ${rule.ruleType.name}, ${speed.name}', () {
          final limits = rule.getThreshold(speed);
          for (int cs = (limits.minSeconds * 100).ceil() + 1;
              cs < limits.maxSeconds * 100;
              cs += 5) {
            expect(
              rule.checkDurationStatus(measure(rule, speed, cs / 100)!, speed),
              TajweedDurationStatus.valid,
              reason: 'held ${cs / 100} s',
            );
          }
          // Too long is an error, unless the word ended there with a stop.
          final double long = limits.maxSeconds + 0.1;
          for (final last in [1, 2]) {
            expect(
              rule.checkDurationStatus(
                measure(rule, speed, long, lastWordToken: last)!,
                speed,
              ),
              TajweedDurationStatus.overheld,
            );
          }
          expect(
            measure(rule, speed, long, lastWordToken: 1, stopsAfter: {1}),
            isNull,
          );
        });
      }
    }

    test('a hold is unknown until the next letter is heard', () {
      expect(
        SpanDurationCalculator.measure(
          span: const PhoneticSpan(
            refStart: 0,
            refEnd: 2,
            refText: 'aa',
            baseChar: 'a',
            ruleType: TajweedRuleType.maddNormal,
            rule: MaddRule(goldenLen: 2),
          ),
          touchedTokens: {0},
          lastWordToken: 0,
          tokenStarts: [0.0],
          tokenEnds: [0.10],
        ),
        isNull,
      );
    });

    // "fii" with a monfasel madd that ends the word, then the next word.
    for (final (live, stop) in [(false, false), (true, false), (true, true)]) {
      final when = stop
          ? 'after a stop'
          : live
              ? 'next word comes later'
              : 'both words at once';
      for (final (hold, verdict) in [
        (0.12, WordEvaluationVerdict.tajweedWarning),
        (0.80, WordEvaluationVerdict.correct),
        (
          3.00,
          stop
              ? WordEvaluationVerdict.correct
              : WordEvaluationVerdict.tajweedWarning
        ),
      ]) {
        test('grades a madd that ends a word: ${hold}s, $when', () {
          const words = ['فii', 'ءaنفuسi'];
          final h = SequencerHarness.fromWords(
            words,
            isTajweed: true,
            wordRules: const [
              [WordTajweedRule(ruleId: 2, goldenLen: 4)],
              [],
            ],
            charRuleClasses: const [0, 1, 1, 0, 0, 0, 0, 0, 0, 0],
            config: const TrackerConfig(
              tajweed: TajweedConfig(checkQalqalah: false),
            ),
          );
          final starts = [
            0.0,
            0.12,
            for (int i = 0; i < words[1].length; i++) 0.20 + hold + i * 0.12,
          ];
          void feed(int n, {required bool isNewSegment, bool speech = true}) =>
              h.feed(
                words.join().substring(0, n),
                isNewSegment: isNewSegment,
                speech: speech,
                charTokenIndices: [0, 1, 1, for (int i = 3; i < n; i++) i - 1],
                tokenStarts: starts.sublist(0, n - 1),
                tokenEnds: [for (final s in starts.sublist(0, n - 1)) s + 0.08],
              );
          if (live) {
            // Still held: the word is not over. A stop ends it at once.
            feed(3, isNewSegment: true);
            expect(h.latestVerdicts[0], isNull);
          }
          if (stop) {
            feed(3, isNewSegment: false, speech: false);
            expect(h.latestVerdicts[0], WordEvaluationVerdict.correct);
          }
          feed(10, isNewSegment: !live);
          expect(h.latestVerdicts[0], verdict);
          expect(h.placements.where((p) => p.wordIndex == 0), hasLength(1));
        });
      }
    }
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

    test('each later error of a word gets a higher revision', () {
      final h = SequencerHarness.fromWords(
        ['يaقلaق', ...qWords.skip(1)],
        isTajweed: true,
        wordRules: const [[qRule, qRule], [], []],
        charRuleClasses: [0, 0, 1, 0, 0, 2, ...qClasses.skip(5)],
        config: qConfig,
      );
      final heard = 'يaقلaق${qWords[1]}';
      const waiting = TokenNeuralAcoustics();
      const silent =
          TokenNeuralAcoustics(qalqalahScore: 0.20, isQalqalahComplete: true);
      void feed(TokenNeuralAcoustics first, TokenNeuralAcoustics second) =>
          h.feed(
            heard,
            isNewSegment: h.verdicts.isEmpty,
            neuralAcoustics: [
              for (int i = 0; i < heard.length; i++) i < 3 ? first : second,
            ],
          );
      feed(waiting, waiting);
      feed(silent, waiting);
      feed(silent, silent);
      feed(silent, silent);
      final verdicts = h.verdicts.where((v) => v.wordIndex == 0);
      expect(verdicts.map((v) => v.revision), [1, 2, 3]);
      expect(verdicts.map((v) => v.tajweedErrors?.length), [null, 1, 2]);
    });

    test('without its threshold only the Qalqalah check is left out', () {
      final h = SequencerHarness.fromWords(
        [qWords[0], ...qWords],
        isTajweed: true,
        wordRules: const [[qRule], [qRule], [], []],
        charRuleClasses: [...qClasses.take(5), ...qClasses],
      );
      // Both words with a Qalqalah are said with a wrong vowel.
      h.feed('قuلaققuلaق${qWords[1]}${qWords[2]}', isFinal: true);
      expect(h.latestVerdicts[0], WordEvaluationVerdict.tajweedWarning);
      expect(h.latestVerdicts[1], WordEvaluationVerdict.tajweedWarning);
      expect(h.latestVerdicts[2], WordEvaluationVerdict.correct);
      expect(h.events.whereType<IsolateErrorEvent>(), hasLength(1));
    });

    test('a letter that was heard but not written is no mistake', () {
      WordEvaluationVerdict? read(Map<String, double> faintBefore) {
        const heard = 'وaفaحaقaرaءa'; // of وaفaتaحa, then the next word
        final h = SequencerHarness.fromWords(
          ['وaفaتaحa', 'قaرaءa'],
          isTajweed: true,
        );
        h.feed(
          heard,
          isFinal: true,
          neuralAcoustics: [
            for (int i = 0; i < heard.length; i++)
              TokenNeuralAcoustics(faintBefore: i == 4 ? faintBefore : const {}),
          ],
        );
        return h.latestVerdicts[0];
      }

      expect(read(const {}), WordEvaluationVerdict.tajweedWarning);
      expect(
        read(const {'ت': 0.4, 'a': 0.3}),
        WordEvaluationVerdict.correct,
      );
    });

    test('a word whose rules are missing is reported once and passed', () {
      final h = SequencerHarness.fromWords(
        qWords,
        isTajweed: true,
        charRuleClasses: qClasses,
      );
      h.feed(qWords[0]);
      h.feed(qWords.join(), isNewSegment: false, isFinal: true);
      expect(h.seq.targetWordCursor, qWords.length);
      expect(h.events.whereType<IsolateErrorEvent>(), hasLength(1));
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

    test('a word waits for its own ending, and waqf ends it at once', () {
      final track = repo.buildSurahTrack(2);
      SequencerHarness at(int ayah, int word, {bool isTajweed = false}) =>
          SequencerHarness.fromTrack(
            track,
            isTajweed: isTajweed,
            startWord:
                track.wordKeys.indexOf((surah: 2, ayah: ayah, word: word)),
          );

      // The last word of 2:6. Its first Noon is not its last one.
      final h = at(6, 11);
      final String word = h.word(h.seq.targetWordCursor);
      h.feed(word.substring(0, word.length - 3));
      expect(h.verdicts, isEmpty);
      // One silent chunk is part of holding its Madd.
      h.feed(
        word.substring(0, word.length - 1),
        isNewSegment: false,
        speech: false,
      );
      expect(h.verdicts, isEmpty);
      h.feed(word, isNewSegment: false);
      expect(h.verdicts.single.cleanAsr, word);

      // The same when the letter before the Madd was not heard either.
      final held = SequencerHarness.fromTrack(
        repo.buildSurahTrack(12),
        startWord: repo.wordOffsetInSurah(12, 67, 27),
        isTajweed: true,
        config: h.seq.config,
      );
      const String heard = 'ءaلمuتaوaكiuu'; // of ءaلمuتaوaكiلuuن
      held.feed(heard);
      held.feed(heard, isNewSegment: false, speech: false);
      expect(held.verdicts, isEmpty);
      held.feed(heard, isNewSegment: false, speech: false);
      expect(held.verdicts, hasLength(1));

      // The same word inside 2:3, stopped on without its last vowel.
      final waqf = at(3, 2, isTajweed: true);
      final String full = waqf.word(waqf.seq.targetWordCursor);
      final String stopped = full.substring(0, full.length - 1);
      waqf.feed(stopped);
      expect(waqf.verdicts, isEmpty);
      waqf.feed(stopped, isNewSegment: false, speech: false);
      expect(waqf.verdicts.single.verdict, WordEvaluationVerdict.correct);

      // Without Tajweed the last vowel is not waited for.
      final fast = at(3, 2)..feed(stopped);
      expect(fast.verdicts.single.verdict, WordEvaluationVerdict.correct);
    });

    test('a missing Qalqalah threshold is reported and tracking goes on', () {
      final track = repo.buildSurahTrack(112);
      final h = SequencerHarness.fromTrack(track, isTajweed: true);
      h.feed(track.fullPhonemes, isFinal: true);
      expect(h.seq.targetWordCursor, track.wordCount);
      expect(h.events.whereType<IsolateErrorEvent>(), isNotEmpty);
    });
  });
}
