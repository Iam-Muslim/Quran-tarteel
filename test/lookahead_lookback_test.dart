import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';

import 'sequencer_harness.dart';

void main() {
  const words = <String>[
    'كaتaبa', // 0
    'سaمiعa', // 1
    'قaرaءa', // 2
    'ذaهaبa', // 3
    'نaظaرa', // 4
    'خaرaجa', // 5
    'دaخaلa', // 6
    'جaلaسa', // 7
    'فaهiمa', // 8
    'رaجaعa', // 9
    'حaفiظa', // 10
    'شaكaرa', // 11
  ];

  group('Found by chance', () {
    test('two short words do not take a reader back who reads on', () {
      SequencerHarness read() {
        final h = SequencerHarness.fromWords([
          'مaa', 'لaa', 'كaتaبa', 'سaمiعa', 'قaرaءa', 'ذaهaبa', 'نaظaرa', //
        ]);
        h.feed('كaتaبaسaمiعaقaرaءa');
        expect(h.latestVerdicts[0], WordEvaluationVerdict.skipped);
        // Both are heard inside a misread word, then the reader goes on.
        h.feed('مaaلaaذaهaبaنaظaرa');
        expect(h.latestVerdicts[0], WordEvaluationVerdict.skipped);
        expect(h.latestVerdicts[5], WordEvaluationVerdict.correct);
        return h;
      }

      // The reader really comes back: reads on from there, or only repeats the
      // two words and stops.
      final on = read()..feed('مaaلaaكaتaبaسaمiعa');
      expect(on.latestVerdicts[0], WordEvaluationVerdict.correct);
      final stop = read()..feed('مaaلaa');
      expect(stop.latestVerdicts[0], WordEvaluationVerdict.skipped);
      stop.feed('مaaلaa', isNewSegment: false, speech: false);
      expect(stop.latestVerdicts[0], WordEvaluationVerdict.correct);
      expect(stop.latestVerdicts[1], WordEvaluationVerdict.correct);
    });

    test('a short word inside another word waits for the next word', () {
      final h = SequencerHarness.fromWords(
        ['يuسaبiحu', 'مaa', 'فii', 'لءaرضi', 'لمaلiكi'],
      );
      // `مaa` is also inside `سaمaaوaaتi`, which was read by mistake.
      h.feed('يuسaبiحuسaمaaوaa');
      expect(h.latestVerdicts[1], isNull);
      h.feed('يuسaبiحuسaمaaفiiلءaرضi', isNewSegment: false);
      expect(h.latestVerdicts[1], WordEvaluationVerdict.correct);
    });
  });

  group('Strict pair requirement (no single-word jumps)', () {
    test('single stray mid-ayah word + unrelated word does not skip', () {
      final h = SequencerHarness.fromWords(words);
      h.feed('${words[2]}${words[11]}');
      expect(h.seq.targetWordCursor, lessThan(3));
      expect(h.skippedCount, 0);
    });

    test('single ayah-end word + unrelated word does not skip or look back', () {
      final ayahs = [1, 1, 1, 2, 2, 2, 2, 2, 2, 2];
      // Skip check
      final hSkip =
          SequencerHarness.fromWords(words.sublist(0, 10), ayahs: ayahs);
      hSkip.feed('${words[2]}${words[11]}');
      expect(hSkip.seq.targetWordCursor, lessThan(3));
      expect(hSkip.skippedCount, 0);

      // Lookback check across ayah boundary
      final hLookback = SequencerHarness.fromWords(
        words.sublist(0, 10),
        ayahs: ayahs,
        config: const TrackerConfig(
          policy: MatchingPolicy(
            lookbackTargetVerdicts: {
              WordEvaluationVerdict.skipped,
              WordEvaluationVerdict.tajweedWarning,
              WordEvaluationVerdict.correct,
            },
          ),
        ),
      );
      hLookback.feed(words.sublist(0, 5).join());
      expect(hLookback.seq.targetWordCursor, 5);
      hLookback.feed('${words[2]}${words[11]}');
      expect(hLookback.reanchors, isEmpty);
      expect(hLookback.seq.targetWordCursor, 5);
    });

    test('single track-end word does not skip intervening words', () {
      final h = SequencerHarness.fromWords(words.sublist(0, 4));
      // Cursor is at 0; saying only the last word (index 3) has no w+1 pair.
      h.feed(words[3], isFinal: true);
      expect(h.skippedCount, 0);
      expect(h.seq.targetWordCursor, 0);
    });

    test('lookback to skipped ayah-end word requires pair (w, w+1)', () {
      final ayahs = [1, 1, 1, 2, 2, 2, 2, 2, 2, 2];
      final h =
          SequencerHarness.fromWords(words.sublist(0, 10), ayahs: ayahs);
      // Skip word 2 (ayah 1 end)
      h.feed('${words[0]}${words[1]}${words[3]}${words[4]}');
      expect(h.latestVerdicts[2], WordEvaluationVerdict.skipped);
      expect(h.seq.targetWordCursor, 5);

      // Lone word 2 does NOT look back
      h.feed(words[2]);
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, 5);

      // Pair (w2, w3) DOES look back and re-commits both cleanly
      h.feed('${words[2]}${words[3]}');
      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.newWordIndex, 2);
      expect(h.seq.targetWordCursor, 4);
      expect(h.latestVerdicts[2], WordEvaluationVerdict.correct);
      expect(h.latestVerdicts[3], WordEvaluationVerdict.correct);
    });
  });

  group('Lookahead (maxLookaheadWords)', () {
    test('skips 1 word ahead when confirmed by a valid pair', () {
      final h = SequencerHarness.fromWords(words);
      h.feed('${words[0]}${words[2]}${words[3]}');
      expect(h.latestVerdicts[0], WordEvaluationVerdict.correct);
      expect(h.latestVerdicts[1], WordEvaluationVerdict.skipped);
      expect(h.latestVerdicts[2], WordEvaluationVerdict.correct);
      expect(h.latestVerdicts[3], WordEvaluationVerdict.correct);
      expect(h.seq.targetWordCursor, 4);
    });

    test('skips up to maxLookaheadWords (3) on confirmed pair', () {
      final h = SequencerHarness.fromWords(words);
      // From cursor=0, jump to word 3 confirmed by word 4
      h.feed('${words[3]}${words[4]}');
      expect(h.latestVerdicts[0], WordEvaluationVerdict.skipped);
      expect(h.latestVerdicts[1], WordEvaluationVerdict.skipped);
      expect(h.latestVerdicts[2], WordEvaluationVerdict.skipped);
      expect(h.latestVerdicts[3], WordEvaluationVerdict.correct);
      expect(h.latestVerdicts[4], WordEvaluationVerdict.correct);
      expect(h.seq.targetWordCursor, 5);
    });

    test('a reader who repeats, then misreads the next word, is not lost', () {
      for (final (strictness, reanchor) in [
        for (final s in MatchingStrictness.values) ...[(s, false), (s, true)],
      ]) {
        final h = SequencerHarness.fromWords(
          words,
          config: TrackerConfig(
            matchingStrictness: strictness,
            enableAutoReanchor: reanchor,
            reanchorStallThreshold: 30,
          ),
        );
        final read = words.sublist(0, 6).join();
        h.feed(read);
        h.feed(read, isNewSegment: false, speech: false);
        final again = '$read${words.sublist(2, 6).join()}سaفaرa';
        h.feed('$again${words.sublist(7, 10).join()}', isNewSegment: false);
        expect(
          h.latestVerdicts[6],
          WordEvaluationVerdict.skipped,
          reason: '$strictness, autoreanchor $reanchor',
        );
        expect(h.latestVerdicts[7], WordEvaluationVerdict.correct);
        expect(h.latestVerdicts[9], WordEvaluationVerdict.correct);
      }
    });

    test('does not locally skip beyond maxLookaheadWords (3)', () {
      final h = SequencerHarness.fromWords(
        words,
        config: const TrackerConfig(enableAutoReanchor: false),
      );
      // From cursor=0, word 4 is +4 ahead (> maxLookaheadWords=3)
      h.feed('${words[4]}${words[5]}');
      expect(h.seq.targetWordCursor, 0);
      expect(h.skippedCount, 0);
    });
  });

  group('Local lookback and lookbackTargetVerdicts', () {
    const allVerdictsConfig = TrackerConfig(
      policy: MatchingPolicy(
        lookbackTargetVerdicts: {
          WordEvaluationVerdict.skipped,
          WordEvaluationVerdict.tajweedWarning,
          WordEvaluationVerdict.correct,
        },
      ),
    );

    test('default config blocks green (correct) lookback and allows skipped', () {
      final h = SequencerHarness.fromWords(words);
      h.feed(words.sublist(0, 4).join());
      expect(h.seq.targetWordCursor, 4);

      h.feed('${words[0]}${words[1]}');
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, 4);

      final hSkip = SequencerHarness.fromWords(words);
      hSkip.feed('${words[0]}${words[2]}${words[3]}');
      expect(hSkip.latestVerdicts[1], WordEvaluationVerdict.skipped);

      hSkip.feed('${words[1]}${words[2]}');
      expect(hSkip.reanchors, hasLength(1));
      expect(hSkip.reanchors.single.newWordIndex, 1);
    });

    test('explicit all-verdict config allows lookback to green pair and increments generations', () {
      final h = SequencerHarness.fromWords(words, config: allVerdictsConfig);
      h.feed(words.sublist(0, 4).join());
      expect(h.seq.targetWordCursor, 4);

      h.feed('${words[0]}${words[1]}');
      expect(h.reanchors, hasLength(1));
      final re = h.reanchors.single;
      expect(re.previousWordIndex, 4);
      expect(re.newWordIndex, 0);
      expect(re.newGenerations.keys, containsAll([0, 1, 2, 3]));
      for (final gen in re.newGenerations.values) {
        expect(gen, 2);
      }
      expect(h.seq.targetWordCursor, 2);
    });

    test('lookbackTargetVerdicts={skipped} blocks lookback to green', () {
      final h = SequencerHarness.fromWords(
        words,
        config: const TrackerConfig(
          policy: MatchingPolicy(
            lookbackTargetVerdicts: {WordEvaluationVerdict.skipped},
          ),
        ),
      );
      h.feed(words.sublist(0, 4).join());
      h.feed('${words[0]}${words[1]}');
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, 4);
    });

    test('lookbackTargetVerdicts={} disables lookback even for skipped words', () {
      final h = SequencerHarness.fromWords(
        words,
        config: const TrackerConfig(
          policy: MatchingPolicy(lookbackTargetVerdicts: {}),
        ),
      );
      h.feed('${words[0]}${words[2]}${words[3]}');
      expect(h.latestVerdicts[1], WordEvaluationVerdict.skipped);

      h.feed('${words[1]}${words[2]}');
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, 4);
    });

    test('pair-only lookback triggers even when 3rd word differs', () {
      final h = SequencerHarness.fromWords(words, config: allVerdictsConfig);
      h.feed(words.sublist(0, 5).join());
      h.feed('${words[0]}${words[1]}${words[11]}');
      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.newWordIndex, 0);
    });

    test('does not look back to green pair when first word has a consonant edit', () {
      final h = SequencerHarness.fromWords(words, config: allVerdictsConfig);
      h.feed(words.sublist(0, 4).join());
      // Replace consonant in words[0] ('كaتaبa' -> 'كaنaبa')
      h.feed('كaنaبa${words[1]}');
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, 4);
    });

    test('does not look back further than maxLookbackWords (8)', () {
      final h = SequencerHarness.fromWords(words, config: allVerdictsConfig);
      // Advance cursor to 10; word 0 is 10 back (> maxLookbackWords=8)
      h.feed(words.sublist(0, 10).join());
      expect(h.seq.targetWordCursor, 10);

      h.feed('${words[0]}${words[1]}');
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, 10);
    });

    test('continues smoothly forward after lookback', () {
      final h = SequencerHarness.fromWords(words, config: allVerdictsConfig);
      h.feed(words.sublist(0, 5).join());
      h.feed('${words[1]}${words[2]}${words[3]}${words[4]}${words[5]}');
      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.newWordIndex, 1);
      expect(h.seq.targetWordCursor, 6);
      expect(h.skippedCount, 0);
    });
  });

  group('Forward preference over lookback', () {
    const allVerdictsConfig = TrackerConfig(
      policy: MatchingPolicy(
        lookbackTargetVerdicts: {
          WordEvaluationVerdict.skipped,
          WordEvaluationVerdict.tajweedWarning,
          WordEvaluationVerdict.correct,
        },
      ),
    );

    test('pair at -4 and +2 takes forward lookahead (+2)', () {
      const fwdWords = [
        'قaرaءa', 'ذaهaبa', // 0, 1 (-4 behind cursor=4)
        'كaتaبa', 'سaمiعa', // 2, 3
        'نaظaرa', 'خaرaجa', // 4, 5
        'قaرaءa', 'ذaهaبa', // 6, 7 (+2 ahead)
        'دaخaلa', 'جaلaسa', // 8, 9
      ];
      final h = SequencerHarness.fromWords(fwdWords, config: allVerdictsConfig);
      h.feed(fwdWords.sublist(0, 4).join());
      h.feed('${fwdWords[6]}${fwdWords[7]}');
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, 8);
    });

    test('pair at -4 and +4 vetoes backward lookback (forwardInScope)', () {
      const vetoWords = [
        'قaرaءa', 'ذaهaبa', // 0, 1 (-4 behind cursor=4)
        'كaتaبa', 'سaمiعa', // 2, 3
        'نaظaرa', 'خaرaجa', // 4, 5
        'دaخaلa', 'جaلaسa', // 6, 7
        'قaرaءa', 'ذaهaبa', // 8, 9 (+4 ahead, inside lookback=8)
        'فaهiمa', 'رaجaعa', // 10, 11
      ];
      final h =
          SequencerHarness.fromWords(vetoWords, config: allVerdictsConfig);
      h.feed(vetoWords.sublist(0, 4).join());
      h.feed('${vetoWords[8]}${vetoWords[9]}');
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, 4);
    });

    test('lone ayah-end word ahead does not veto exact pair behind', () {
      const vetoWords = [
        'قaرaءa', 'ذaهaبa', // 0, 1
        'كaتaبa', 'سaمiعa', // 2, 3
        'نaظaرa', 'خaرaجa', // 4, 5
        'دaخaلa', 'جaلaسa', // 6, 7 (cursor=6)
        'فaهiمa', 'رaجaعa', // 8, 9
        'قaرaءa', 'شaكaرa', // 10 (ayah 2 end == w0, NOT followed by w1), 11
      ];
      const vetoAyahs = [1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 3];
      final h = SequencerHarness.fromWords(
        vetoWords,
        ayahs: vetoAyahs,
        config: allVerdictsConfig,
      );
      h.feed(vetoWords.sublist(0, 6).join());
      h.feed('${vetoWords[0]}${vetoWords[1]}');
      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.newWordIndex, 0);
    });
  });

  group('Real Quran lookahead / lookback regressions', () {
    late QuranRepository repo;

    setUpAll(() {
      final jsonStr = File('assets/words_phonemes.json').readAsStringSync();
      repo = QuranRepository()..loadJsonString(jsonStr);
    });

    test('clean word-by-word stream has 0 lookbacks and 0 skips', () {
      for (final surah in [1, 18, 36, 55, 67, 109, 112, 113, 114]) {
        final track = repo.buildSurahTrack(surah);
        final h = SequencerHarness.fromTrack(track);
        final buf = StringBuffer();
        for (int i = 0; i < track.wordCount; i++) {
          buf.write(h.word(i));
          h.feed(
            buf.toString(),
            isNewSegment: i == 0,
            isFinal: i == track.wordCount - 1,
          );
        }
        expect(h.reanchors, isEmpty, reason: 'Unexpected lookback in Surah $surah');
        expect(h.skippedCount, 0, reason: 'Unexpected skip in Surah $surah');
        expect(
          h.seq.targetWordCursor,
          track.wordCount,
          reason: 'Did not finish Surah $surah',
        );
      }
    });

    test('char-by-char incremental stream has 0 lookbacks and 0 skips', () {
      for (final surah in [1, 55, 109, 112, 113, 114]) {
        final track = repo.buildSurahTrack(surah);
        final h = SequencerHarness.fromTrack(track);
        final full = track.fullPhonemes;
        for (int len = 1; len <= full.length; len++) {
          h.feed(
            full.substring(0, len),
            isNewSegment: len == 1,
            isFinal: len == full.length,
          );
        }
        expect(h.reanchors, isEmpty, reason: 'Unexpected lookback in Surah $surah');
        expect(h.skippedCount, 0, reason: 'Unexpected skip in Surah $surah');
        expect(
          h.seq.targetWordCursor,
          track.wordCount,
          reason: 'Did not finish Surah $surah',
        );
      }
    });

    test('Al-Kafirun lone ayah-2 end word does not false-lookback', () {
      final kafirun = repo.buildSurahTrack(109);
      final kWords = [
        for (int i = 0; i < kafirun.wordCount; i++)
          kafirun.fullPhonemes
              .substring(kafirun.wordBoundaries[i], kafirun.wordBoundaries[i + 1]),
      ];
      int a2End = -1;
      int a4Start = -1;
      for (int i = 0; i < kafirun.wordCount; i++) {
        if (kafirun.wordKeys[i].ayah == 2 &&
            kafirun.wordKeys[i + 1].ayah == 3) {
          a2End = i;
        }
        if (kafirun.wordKeys[i].ayah == 4 && a4Start == -1) {
          a4Start = i;
        }
      }
      final h = SequencerHarness.fromTrack(kafirun);
      h.feed(kWords.sublist(0, a4Start + 1).join());
      final before = h.seq.targetWordCursor;
      h.feed(kWords[a2End]);
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, before);
    });

    test('Al-Fatihah cross-ayah pair repeat looks back accurately and resumes', () {
      final fatiha = repo.buildSurahTrack(1);
      final h = SequencerHarness.fromTrack(
        fatiha,
        config: const TrackerConfig(
          policy: MatchingPolicy(
            lookbackTargetVerdicts: {
              WordEvaluationVerdict.skipped,
              WordEvaluationVerdict.tajweedWarning,
              WordEvaluationVerdict.correct,
            },
          ),
        ),
      );
      final fWords = [for (int i = 0; i < fatiha.wordCount; i++) h.word(i)];
      final a1End = repo.wordOffsetInSurah(1, 2) - 1;
      // Stop at 1:2:4 (لعaaلaمiiن, cursor=7) so 'رaحiiم' cannot fuzzy-match 2-cons 'رaبi'
      h.feed(fWords.sublist(0, a1End + 4).join());
      final cursorBefore = h.seq.targetWordCursor;

      // Lone ayah-1 end + unrelated word does NOT look back
      h.feed('${fWords[a1End]}قaتaلa');
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, cursorBefore);

      // Exact cross-ayah pair (1:end, 2:1) DOES look back and continues to completion
      h.feed(fWords.sublist(a1End).join());
      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.newWordIndex, a1End);
      expect(h.seq.targetWordCursor, fatiha.wordCount);
    });
  });

  group('Post-final-word cursor edge case', () {
    test('cleanly completed track ignores trailing pair under default lookback', () {
      final trackWords = words.sublist(0, 4);
      final h = SequencerHarness.fromWords(trackWords);
      h.feed(trackWords.join());
      expect(h.seq.targetWordCursor, trackWords.length);

      h.feed('${trackWords[1]}${trackWords[2]}');
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, trackWords.length);
    });

    test('completed track with skipped word still looks back on (w, w+1)', () {
      final trackWords = words.sublist(0, 4);
      final h = SequencerHarness.fromWords(trackWords);
      // Skip word 1 and finish track (cursor reaches wordCount == 4)
      h.feed('${trackWords[0]}${trackWords[2]}${trackWords[3]}');
      expect(h.latestVerdicts[1], WordEvaluationVerdict.skipped);
      expect(h.seq.targetWordCursor, trackWords.length);

      // Re-reading (w1, w2) after reaching end of track recovers cleanly
      h.feed('${trackWords[1]}${trackWords[2]}${trackWords[3]}');
      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.previousWordIndex, trackWords.length);
      expect(h.reanchors.single.newWordIndex, 1);
      expect(h.seq.targetWordCursor, trackWords.length);
      expect(h.latestVerdicts[1], WordEvaluationVerdict.correct);
    });
  });
}
