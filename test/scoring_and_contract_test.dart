import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';
import 'package:quran_tarteel/src/dictation/word_matcher.dart';
import 'package:quran_tarteel/src/dictation/worker.dart';

import 'sequencer_harness.dart';

const String _sampleJson = '''
{
  "1:1": [
    {"p": "بiسm"},
    {"p": "لaه"}
  ],
  "1:2": [
    {"p": "حaمd"},
    {"p": "لiلaه"}
  ],
  "2:1": [
    {"p": "ءaلiف"},
    {"p": "لaaم"}
  ]
}
''';

void main() {
  group('QuranRepository & QuranTrack', () {
    test('loads JSON, rejects reload without forceReload, and rejects malformed JSON', () {
      final repo = QuranRepository();
      expect(repo.isLoaded, isFalse);
      expect(() => repo.surahCount, throwsA(isA<QuranTarteelException>()));

      repo.loadJsonString(_sampleJson);
      expect(repo.isLoaded, isTrue);
      expect(repo.surahCount, 2);

      expect(() => repo.loadJsonString(_sampleJson), throwsStateError);
      expect(
        () => repo.loadJsonString(_sampleJson, forceReload: true),
        returnsNormally,
      );
      expect(
        () => repo.loadJsonString('{invalid', forceReload: true),
        throwsA(
          isA<QuranTarteelException>().having(
            (e) => e.code,
            'code',
            QuranTarteelErrorCode.invalidReferenceData,
          ),
        ),
      );
    });

    test('buildSurahTrack, cross-surah buildRangeTrack, and wordOffsetInSurah', () {
      final repo = QuranRepository()..loadJsonString(_sampleJson);
      final s1 = repo.buildSurahTrack(1);
      expect(s1.wordCount, 4);
      expect(s1.wordKeys.first, (surah: 1, ayah: 1, word: 1));
      expect(s1.wordKeys.last, (surah: 1, ayah: 2, word: 2));
      expect(repo.wordOffsetInSurah(1, 2, 1), 2);
      expect(repo.wordOffsetInSurah(1, 2, 2), 3);

      // Cross-surah contiguous track: 1:2:1 .. 2:1:2
      final range = repo.buildRangeTrack(
        (surah: 1, ayah: 2, word: 1),
        (surah: 2, ayah: 1, word: 2),
      );
      expect(range.wordCount, 4);
      expect(range.wordKeys, [
        (surah: 1, ayah: 2, word: 1),
        (surah: 1, ayah: 2, word: 2),
        (surah: 2, ayah: 1, word: 1),
        (surah: 2, ayah: 1, word: 2),
      ]);

      expect(() => repo.getSurah(99), throwsRangeError);
      expect(
        () => repo.buildRangeTrack(
          (surah: 2, ayah: 1, word: 1),
          (surah: 1, ayah: 1, word: 1),
        ),
        throwsArgumentError,
      );
    });
  });

  group('LoadTrackCommand validation', () {
    test('rejects spaces, invalid boundaries, and short charRuleClasses', () {
      final h = SequencerHarness.fromWords(const ['كaتaبa']);
      expect(
        () => h.seq.loadTrack(
          const LoadTrackCommand(
            trackId: 2,
            fullPhonemes: 'كaت aبa',
            boundaries: [0, 7],
          ),
        ),
        throwsArgumentError,
      );
      expect(
        () => h.seq.loadTrack(
          const LoadTrackCommand(
            trackId: 2,
            fullPhonemes: 'كaتaبa',
            boundaries: [1, 6],
          ),
        ),
        throwsArgumentError,
      );
      expect(
        () => h.seq.loadTrack(
          const LoadTrackCommand(
            trackId: 2,
            fullPhonemes: 'كaتaبa',
            boundaries: [0, 6],
            charRuleClasses: [0, 0],
          ),
        ),
        throwsArgumentError,
      );
    });
  });

  group('RecitationEvent contract & QuranScorer lifecycle', () {
    test('WordPlacementEvent strictly precedes WordVerdictEvent with monotonic seq', () {
      final h = SequencerHarness.fromWords(const ['كaتaبa', 'سaمiعa', 'قaرaءa']);
      h.feed(h.track.fullPhonemes, isFinal: true);

      final recEvents = h.events.whereType<RecitationEvent>().toList();
      expect(recEvents, hasLength(6));
      for (int i = 0; i < recEvents.length; i++) {
        if (i > 0) {
          expect(recEvents[i].eventSeq, greaterThan(recEvents[i - 1].eventSeq));
        }
      }
      for (int w = 0; w < 3; w++) {
        final placement = recEvents[w * 2] as WordPlacementEvent;
        final verdict = recEvents[w * 2 + 1] as WordVerdictEvent;
        expect(placement.wordIndex, w);
        expect(verdict.wordIndex, w);
        expect(verdict.generation, placement.generation);
      }
    });

    test('StreamFinalizedEvent reports last committed word on isFinal', () {
      final h = SequencerHarness.fromWords(const ['كaتaبa', 'سaمiعa', 'قaرaءa']);
      // Nothing committed yet -> no StreamFinalizedEvent
      h.feed('ثaثaثa', isFinal: true);
      expect(h.events.whereType<StreamFinalizedEvent>(), isEmpty);

      // Partial track final reports word 0 (lets QuranScorer close ayah 1 without TrackCompletedEvent)
      h.feed(h.word(0), isFinal: true);
      final firstFinals = h.events.whereType<StreamFinalizedEvent>().toList();
      expect(firstFinals, hasLength(1));
      expect(firstFinals.single.lastWordIndex, 0);

      h.feed('${h.word(1)}${h.word(2)}', isFinal: true);
      final finals = h.events.whereType<StreamFinalizedEvent>().toList();
      expect(finals, hasLength(2));
      expect(finals.last.lastWordIndex, 2);
    });

    test('a whispered word is read in general mode only', () async {
      final repo = QuranRepository()..loadJsonString(_sampleJson);
      // `حaمd` was heard but not written, before the first letter of `لiلaه`.
      const tokens = ['ب', 'i', 'س', 'm', 'ل', 'a', 'ه', 'ل', 'i', 'ل', 'a', 'ه'];
      const whispered = ['ح', 'a', 'م', 'd'];
      Future<Map<int, WordEvaluationVerdict>> read(
        MatchingStrictness mode, {
        MatchingStrictness? then,
      }) async {
        final scorer = QuranScorer(
          repository: repo,
          isTajweed: false,
          config: TrackerConfig(matchingStrictness: mode),
        );
        final verdicts = <int, WordEvaluationVerdict>{};
        final sub = scorer.onEvent.listen((e) {
          if (e is WordVerdictEvent) verdicts[e.wordIndex] = e.verdict;
        });
        await scorer.initialize();
        scorer.setTargetSurah(1);
        for (final n in [8, tokens.length]) {
          scorer.feedTranscript(
            TranscriptionResult(
              text: tokens.take(n).join(),
              isFinal: n == tokens.length,
              tokens: tokens.sublist(0, n),
              timestamps: [for (int i = 0; i < n; i++) i < 7 ? i * 0.1 : i * 0.1 + 1],
              neuralAcoustics: [
                for (int i = 0; i < n; i++)
                  TokenNeuralAcoustics(
                    whisperedBefore: [
                      if (i == 7)
                        for (int k = 0; k < whispered.length; k++)
                          (
                            token: whispered[k],
                            start: -0.9 + k * 0.1,
                            end: -0.8 + k * 0.1,
                          ),
                    ],
                  ),
              ],
              speech: n < tokens.length,
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 100));
          if (then != null) {
            scorer.updateConfig(TrackerConfig(matchingStrictness: then));
          }
        }
        await sub.cancel();
        scorer.dispose();
        return verdicts;
      }

      const general = MatchingStrictness.general;
      const strict = MatchingStrictness.strict;
      const correct = WordEvaluationVerdict.correct;
      expect(await read(general), {0: correct, 1: correct, 2: correct, 3: correct});
      final exact = await read(strict);
      expect(exact, {0: correct, 1: correct});
      // A change of mode during a take keeps the place in the stream, and a take
      // that began in strict stays without whispered words.
      expect((await read(general, then: strict))[3], correct);
      expect(await read(strict, then: general), exact);
    });

    test('QuranScorer emits AyahCompletedEvent, TrackCompletedEvent, and guards stale trackId', () async {
      final repo = QuranRepository()..loadJsonString(_sampleJson);
      final scorer = QuranScorer(repository: repo, isTajweed: false);
      final events = <RecitationEvent>[];
      final sub = scorer.onEvent.listen(events.add);

      await scorer.initialize();
      scorer.setTargetSurah(1);
      final trackId1 = scorer.activeTrackId;
      expect(scorer.keyOf(0, trackId: trackId1), (surah: 1, ayah: 1, word: 1));
      expect(scorer.keyOf(0, trackId: trackId1 + 99), isNull);

      // Feed all 4 words of Surah 1 (1:1 and 1:2) with multi-char tokens
      const tokens = ['ب', 'i', 'س', 'm', 'ل', 'a', 'ه', 'ح', 'a', 'م', 'd', 'ل', 'i', 'ل', 'a', 'ه'];
      scorer.feedTranscript(
        TranscriptionResult(
          text: tokens.join(),
          isFinal: true,
          tokens: tokens,
          timestamps: List.generate(tokens.length, (i) => (i + 1) * 0.05),
          streamEpoch: 1,
          speech: false,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final ayahEvents = events.whereType<AyahCompletedEvent>().toList();
      expect(ayahEvents, hasLength(2));
      expect(ayahEvents[0].ayah, 1);
      expect(ayahEvents[0].reason, AyahCompletionReason.nextAyahStarted);
      expect(ayahEvents[1].ayah, 2);
      expect(ayahEvents[1].reason, AyahCompletionReason.streamFinal);

      final trackEvents = events.whereType<TrackCompletedEvent>().toList();
      expect(trackEvents, hasLength(1));
      expect(trackEvents.single.trackId, trackId1);
      expect(trackEvents.single.lastWordIndex, 3);

      // Switch track: old trackId must resolve to null
      scorer.setTargetSurah(2);
      expect(scorer.keyOf(0, trackId: trackId1), isNull);
      expect(scorer.keyOf(0, trackId: scorer.activeTrackId), (surah: 2, ayah: 1, word: 1));

      // Multi-char token ('aa') expansion keeps alignment exact on 2:1
      scorer.feedTranscript(
        const TranscriptionResult(
          text: 'ءaلiفلaaم',
          isFinal: true,
          tokens: ['ء', 'a', 'ل', 'i', 'ف', 'ل', 'aa', 'م'],
          timestamps: [0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.4, 0.45],
          streamEpoch: 2,
          speech: false,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final s2Verdicts = events
          .whereType<WordVerdictEvent>()
          .where((v) => v.trackId == scorer.activeTrackId)
          .toList();
      expect(s2Verdicts.map((v) => v.verdict), [
        WordEvaluationVerdict.correct,
        WordEvaluationVerdict.correct,
      ]);

      await sub.cancel();
      scorer.dispose();
    });
  });

  group('Buffer trimming & shrink safety', () {
    test('long stream triggers BufferTrimmedEvent and does not replay on shrink', () {
      // 25 distinct words * 6 chars = 150 chars (well over cushion 20 + batch 20)
      final longWords = List.generate(
        25,
        (i) => 'كa${String.fromCharCode(0x0628 + (i % 12))}a${String.fromCharCode(0x0634 + (i % 10))}a',
      );
      final h = SequencerHarness.fromWords(longWords);
      final buf = StringBuffer();
      for (int i = 0; i < 15; i++) {
        buf.write(longWords[i]);
        h.feed(buf.toString(), isNewSegment: i == 0);
      }
      final trims = h.events.whereType<BufferTrimmedEvent>().toList();
      expect(trims, isNotEmpty);
      final trimmedOffset = trims.last.trimmedCharOffset;
      expect(trimmedOffset, greaterThan(0));
      final cursorBeforeShrink = h.seq.targetWordCursor;
      final placementsBeforeShrink = h.placements.length;

      // Feed a shorter snapshot that shrinks below _trimmedOffset
      h.feed(longWords[0], isNewSegment: false);
      expect(h.seq.targetWordCursor, cursorBeforeShrink);
      expect(h.placements.length, placementsBeforeShrink);
    });
  });

  group('QuranDictationMatcher essentials', () {
    test('strictSkip=true rejects consonant edits while default accepts 1 edit', () {
      final matcher = QuranDictationMatcher();
      const ref = 'مuسلiمuuن';
      const asrWithEdit = 'مuصلiمuuن';
      final ts = List.generate(asrWithEdit.length, (i) => (i + 1) * 0.05);

      expect(
        matcher.matchWord(
          asrText: asrWithEdit,
          asrTimestamps: ts,
          fullPhonemes: ref,
          refStart: 0,
          refEnd: ref.length,
          strictSkip: true,
        ),
        isNull,
      );
      final loose = matcher.matchWord(
        asrText: asrWithEdit,
        asrTimestamps: ts,
        fullPhonemes: ref,
        refStart: 0,
        refEnd: ref.length,
        strictSkip: false,
      );
      expect(loose, isNotNull);
      expect(loose!.consEdits, 1);
    });

    test('waitingTrailingPhoneme holds partial prefix during speech and commits on isFinal', () {
      final matcher = QuranDictationMatcher();
      const ref = 'كaتaبa';
      // Missing trailing 'a' (vowel) during live speech — check consonant case: 'كaتaب'
      const asr = 'كaتaب';
      final ts = List.generate(asr.length, (i) => (i + 1) * 0.05);
      final live = matcher.matchWord(
        asrText: asr,
        asrTimestamps: ts,
        fullPhonemes: ref,
        refStart: 0,
        refEnd: ref.length,
        isFinal: false,
        speech: true,
      );
      final liveRejectReason = matcher.lastRejectReason;
      // Either holds with waitingTrailingPhoneme or commits cleanly; on isFinal it must commit.
      final fin = matcher.matchWord(
        asrText: asr,
        asrTimestamps: ts,
        fullPhonemes: ref,
        refStart: 0,
        refEnd: ref.length,
        isFinal: true,
        speech: false,
      );
      expect(fin, isNotNull);
      if (live == null) {
        expect(liveRejectReason, 'waitingTrailingPhoneme');
      }
    });

    test('alternate wordForms match emits non-negative variantIndex', () {
      const alt = ComposedWord(
        phoneme: 'كaتaبi',
        rules: [],
        charRuleClasses: [0, 0, 0, 0, 0, 0],
      );
      final h = SequencerHarness.fromWords(
        const ['كaتaبa', 'سaمiعa'],
        wordForms: const [[alt], []],
      );
      h.feed('كaتaبiسaمiعa', isFinal: true);
      final v0 = h.verdicts.firstWhere((v) => v.wordIndex == 0);
      expect(v0.verdict, WordEvaluationVerdict.correct);
      expect(v0.variantIndex, 0);
    });
  });
}
