import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';
import 'package:quran_tarteel/src/dictation/auto_reanchor.dart';

import 'sequencer_harness.dart';

void main() {
  const distinctWords = <String>[
    'كaتaبaقa', // 0
    'سaمiعaبa', // 1
    'قaرaءaتa', // 2
    'ذaهaبaنa', // 3
    'نaظaرaحa', // 4
    'خaرaجaمa', // 5
    'دaخaلaوa', // 6
    'جaلaسaفa', // 7
    'فaهiمaلa', // 8
    'رaجaعaضa', // 9
    'حaفiظaطa', // 10
    'شaكaرaصa', // 11
    'عaلiمaسa', // 12
    'بaلaغaدa', // 13
    'وaجaدaهa', // 14
    'نaصaرaيa', // 15
  ];

  final defaultAutoConfig = TrackerConfig.general(
    enableAutoReanchor: true,
    reanchorStallThreshold: 8,
    reanchor: const ReanchorPolicy(allowBackward: true),
  );

  group('AutoReanchorFinder unit contracts', () {
    test('findWordIndexAtPhonemeOffset maps exact and interior offsets', () {
      final h = SequencerHarness.fromWords(distinctWords);
      final b = h.track.wordBoundaries;
      expect(
        AutoReanchorFinder.findWordIndexAtPhonemeOffset(b, distinctWords.length, 0),
        0,
      );
      expect(
        AutoReanchorFinder.findWordIndexAtPhonemeOffset(b, distinctWords.length, b[3]),
        3,
      );
      expect(
        AutoReanchorFinder.findWordIndexAtPhonemeOffset(
          b,
          distinctWords.length,
          b[3] + 2,
        ),
        3,
      );
      expect(
        AutoReanchorFinder.findWordIndexAtPhonemeOffset(
          b,
          distinctWords.length,
          b.last + 50,
        ),
        distinctWords.length,
      );
    });

    test('self-match guard returns null when cursor matches with dist=0', () {
      const repeated = [
        'كaتaبaقa', 'سaمiعaبa', 'ذaهaبaنa', 'خaرaجaمa',
        'وaرaزaقaنa', 'وaرaزaقaنa', 'وaرaزaقaنa', 'وaرaزaقaنa',
        'جaلaسaفa', 'رaجaعaضa', 'ظaهaرaثa', 'بaلaغaطa',
      ];
      final h = SequencerHarness.fromWords(repeated);
      final res = AutoReanchorFinder.findReanchor(
        rawQuery: '${repeated[4]}${repeated[5]}',
        fullPhonemes: h.track.fullPhonemes,
        wordBoundaries: h.track.wordBoundaries,
        wordCount: repeated.length,
        targetWordCursor: 4,
        config: defaultAutoConfig,
      );
      expect(res, isNull);

      final single = AutoReanchorFinder.findReanchor(
        rawQuery: 'وaرaزaقaنa',
        fullPhonemes: h.track.fullPhonemes,
        wordBoundaries: h.track.wordBoundaries,
        wordCount: repeated.length,
        targetWordCursor: 4,
        config: defaultAutoConfig,
      );
      expect(single, isNull);
    });

    test('ambiguity guard returns null for equidistant Mutashabihat passages', () {
      const mutashabihat = [
        'كaتaبaقa', 'سaمiعaبa',
        'وaرaزaقaنa', 'شaكaرaتaمa', 'عaلiمaنa', // 2..4
        'جaلaسaفa', 'رaجaعaضa', 'ظaهaرaثa', 'بaلaغaطa', 'نaصaرaهa', // 5..9
        'قaدiيaرa', 'وaجaدaهa',
        'وaرaزaقaنa', 'شaكaرaتaمa', 'عaلiمaنa', // 12..14
        'حaفiظaلa', 'شaكaرaصa',
      ];
      final h = SequencerHarness.fromWords(mutashabihat);
      final res = AutoReanchorFinder.findReanchor(
        rawQuery: '${mutashabihat[2]}${mutashabihat[3]}${mutashabihat[4]}',
        fullPhonemes: h.track.fullPhonemes,
        wordBoundaries: h.track.wordBoundaries,
        wordCount: mutashabihat.length,
        targetWordCursor: 7,
        config: defaultAutoConfig,
      );
      expect(res, isNull);
    });

    test('allowBackward=false blocks backward jump while allowBackward=true allows it', () {
      final h = SequencerHarness.fromWords(distinctWords);
      final query = '${distinctWords[1]}${distinctWords[2]}';

      final blocked = AutoReanchorFinder.findReanchor(
        rawQuery: query,
        fullPhonemes: h.track.fullPhonemes,
        wordBoundaries: h.track.wordBoundaries,
        wordCount: distinctWords.length,
        targetWordCursor: 12,
        config: TrackerConfig.general(
          enableAutoReanchor: true,
          reanchorStallThreshold: 8,
          reanchor: const ReanchorPolicy(allowBackward: false),
        ),
      );
      expect(blocked, isNull);

      final allowed = AutoReanchorFinder.findReanchor(
        rawQuery: query,
        fullPhonemes: h.track.fullPhonemes,
        wordBoundaries: h.track.wordBoundaries,
        wordCount: distinctWords.length,
        targetWordCursor: 12,
        config: defaultAutoConfig,
      );
      expect(allowed, isNotNull);
      expect(allowed!.wordIndex, 1);
      expect(allowed.dist, 0);
    });

    test('falls back to tail window when query prefix is corrupted noise', () {
      final h = SequencerHarness.fromWords(distinctWords);
      // Heavy corrupted prefix (24 chars) forces full & front probes to fail
      // so the tail window (tailQueryMaxLen=28) recovers inside words 10..13.
      final noisyPrefix =
          'ثظصضغخقكثظصضغخقكثظصضغخقك${distinctWords.sublist(10, 14).join()}';
      final res = AutoReanchorFinder.findReanchor(
        rawQuery: noisyPrefix,
        fullPhonemes: h.track.fullPhonemes,
        wordBoundaries: h.track.wordBoundaries,
        wordCount: distinctWords.length,
        targetWordCursor: 0,
        config: defaultAutoConfig,
      );
      expect(res, isNotNull);
      expect(res!.probeOffset, greaterThan(0));
      expect(res.wordIndex, inInclusiveRange(10, 13));
    });

    test('falls back to front window when query suffix is corrupted noise', () {
      final h = SequencerHarness.fromWords(distinctWords);
      // 5 clean words (40 chars > frontQueryMaxLen=36) so front window is pure
      final noisySuffix =
          '${distinctWords.sublist(9, 14).join()}ثaثaثaثaثaثaثaثaثaثaثaثaثaثa';
      final res = AutoReanchorFinder.findReanchor(
        rawQuery: noisySuffix,
        fullPhonemes: h.track.fullPhonemes,
        wordBoundaries: h.track.wordBoundaries,
        wordCount: distinctWords.length,
        targetWordCursor: 0,
        config: defaultAutoConfig,
      );
      expect(res, isNotNull);
      expect(res!.probeOffset, 0);
      expect(res.wordIndex, 9);
    });
  });

  group('DictationSequencer auto-reanchor flow (no stuck state)', () {
    test('forward jump recovers past lookahead and commits rest in same call', () {
      final h = SequencerHarness.fromWords(
        distinctWords,
        config: defaultAutoConfig,
      );
      h.feed('${distinctWords[0]}${distinctWords[1]}');
      expect(h.seq.targetWordCursor, 2);

      // Jump from cursor=2 all the way to word 10..15 in one stream update
      h.feed(distinctWords.sublist(10).join());
      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.previousWordIndex, 2);
      expect(h.reanchors.single.newWordIndex, 10);
      // Must NOT stop at word 10 — continues committing through word 15!
      expect(h.seq.targetWordCursor, distinctWords.length);
      for (int w = 10; w < distinctWords.length; w++) {
        expect(h.latestVerdicts[w], WordEvaluationVerdict.correct);
      }
    });

    test('backward jump recovers past lookback, bumps generations, and resumes', () {
      final h = SequencerHarness.fromWords(
        distinctWords,
        config: defaultAutoConfig,
      );
      h.feed(distinctWords.sublist(0, 14).join());
      expect(h.seq.targetWordCursor, 14);

      // Jump back 13 words (> maxLookbackWords=8) and keep reciting
      h.feed(distinctWords.sublist(1, 5).join());
      expect(h.reanchors, hasLength(1));
      final re = h.reanchors.single;
      expect(re.previousWordIndex, 14);
      expect(re.newWordIndex, 1);
      expect(re.newGenerations[1], 2);
      expect(re.newGenerations[13], 2);
      expect(h.seq.targetWordCursor, 5);

      // Next forward words flow without snapping back to 14
      h.feed(distinctWords.sublist(5, 8).join());
      expect(h.reanchors, hasLength(1));
      expect(h.seq.targetWordCursor, 8);
    });

    test('repeated unchanged stalled snapshot does not loop or re-trigger', () {
      const mutashabihat = [
        'كaتaبaقa', 'سaمiعaبa',
        'وaرaزaقaنa', 'شaكaرaتaمa', 'عaلiمaنa',
        'جaلaسaفa', 'رaجaعaضa', 'ظaهaرaثa', 'بaلaغaطa', 'نaصaرaهa',
        'قaدiيaرa', 'وaجaدaهa',
        'وaرaزaقaنa', 'شaكaرaتaمa', 'عaلiمaنa',
      ];
      final h = SequencerHarness.fromWords(
        mutashabihat,
        startWord: 7,
        config: defaultAutoConfig,
      );
      final q = '${mutashabihat[2]}${mutashabihat[3]}${mutashabihat[4]}';
      h.feed(q, isNewSegment: true);
      h.feed(q, isNewSegment: false);
      h.feed(q, isNewSegment: false);
      expect(h.reanchors, isEmpty);
      expect(h.seq.targetWordCursor, 7);
    });

    test('mid-word probe offset refines forward to verifiedWord+1 and flows', () {
      final h = SequencerHarness.fromWords(
        distinctWords,
        config: defaultAutoConfig,
      );
      // Start query in the middle of word 9 (drop first 3 chars), then words 10..12
      final midWordQuery =
          '${distinctWords[9].substring(3)}${distinctWords.sublist(10, 13).join()}';
      h.feed(midWordQuery);
      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.newWordIndex, inInclusiveRange(9, 10));
      expect(h.seq.targetWordCursor, 13);
    });
  });

  group('Real Quran auto-reanchor end-to-end flow', () {
    late QuranRepository repo;

    setUpAll(() {
      final jsonStr = File('assets/words_phonemes.json').readAsStringSync();
      repo = QuranRepository()..loadJsonString(jsonStr);
    });

    test('Surah 1 big skip jumps to ayah 6 and completes through ayah 7', () {
      final fatiha = repo.buildSurahTrack(1);
      final h = SequencerHarness.fromTrack(fatiha, config: defaultAutoConfig);
      final a6 = repo.wordOffsetInSurah(1, 6);
      final tail = [for (int i = a6; i < fatiha.wordCount; i++) h.word(i)].join();
      h.feed(tail, isFinal: true);

      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.newWordIndex, a6);
      expect(h.seq.targetWordCursor, fatiha.wordCount);
    });

    test('Surah 18 large forward jump and backward rewind both flow cleanly', () {
      final kahf = repo.buildSurahTrack(18);
      final h = SequencerHarness.fromTrack(kahf, config: defaultAutoConfig);
      final a2 = repo.wordOffsetInSurah(18, 2);
      final a5 = repo.wordOffsetInSurah(18, 5);
      final a6 = repo.wordOffsetInSurah(18, 6);

      // Jump forward to ayah 5 and recite through ayah 5
      h.feed(
        [for (int i = a5; i < a6; i++) h.word(i)].join(),
        isNewSegment: true,
      );
      expect(h.reanchors, hasLength(1));
      expect(h.reanchors.single.newWordIndex, a5);
      expect(h.seq.targetWordCursor, a6);

      // Now jump backward to ayah 2 and recite 4 words cleanly
      h.feed(
        [for (int i = a2; i < a2 + 4; i++) h.word(i)].join(),
        isNewSegment: true,
      );
      expect(h.reanchors, hasLength(2));
      expect(h.reanchors.last.newWordIndex, a2);
      expect(h.seq.targetWordCursor, a2 + 4);
    });

    test('Surah 55 jump to mid-surah ayah continues cleanly without snapping', () {
      final rahman = repo.buildSurahTrack(55);
      final h = SequencerHarness.fromTrack(rahman, config: defaultAutoConfig);
      final a10 = repo.wordOffsetInSurah(55, 10);
      final a12 = repo.wordOffsetInSurah(55, 12);

      // Feed ayahs 10..11 incrementally word by word in one segment
      final buf = StringBuffer();
      for (int i = a10; i < a12; i++) {
        buf.write(h.word(i));
        h.feed(buf.toString(), isNewSegment: i == a10);
      }
      expect(h.reanchors, isNotEmpty);
      expect(h.reanchors.first.newWordIndex, a10);
      expect(h.seq.targetWordCursor, a12);
    });

    test('does not undo a jump when lookback is off and cursor stops at landing', () {
      const words = <String>[
        'كaتaبaقa', // 0
        'سaمiعaبa', // 1
        'قaرaءaتa', // 2
        'ذaهaبaنa', // 3
        'نaظaرaحa', // 4
        'خaرaجaمa', // 5
        'دaخaلaوa', // 6
        'جaلaسaفa', // 7
        'فaهiمaلa', // 8
        'رaجaعaضa', // 9
        'حaفiظaطaa', // 10 (ends with maddMonfasel)
        'شaكaرaصa', // 11
        'عaلiمaسa', // 12
        'بaلaغaدa', // 13
        'وaجaدaهa', // 14
        'نaصaرaيa', // 15
      ];
      final fullLen = words.join().length;
      final word10Start = words.take(10).join().length;
      final charRuleClasses = List<int>.filled(fullLen, 0);
      charRuleClasses[word10Start + words[10].length - 2] = 1;
      charRuleClasses[word10Start + words[10].length - 1] = 1;
      final wordRules = [
        for (int i = 0; i < words.length; i++)
          i == 10
              ? const [WordTajweedRule(ruleId: 2, goldenLen: 4)]
              : const <WordTajweedRule>[],
      ];

      for (final policy in const [
        MatchingPolicy(maxLookbackWords: 0),
        MatchingPolicy(lookbackTargetVerdicts: {}),
      ]) {
        final h = SequencerHarness.fromWords(
          words,
          isTajweed: true,
          wordRules: wordRules,
          charRuleClasses: charRuleClasses,
          config: TrackerConfig.general(
            enableAutoReanchor: true,
            reanchorStallThreshold: 8,
            policy: policy,
            reanchor: const ReanchorPolicy(allowBackward: false),
            tajweed: const TajweedConfig(checkQalqalah: false),
          ),
        );

        // Jump 0 -> 10, leaving cursor at 10 while the maddMonfasel is held.
        h.feed(words[10]);
        expect(h.reanchors, hasLength(1));
        expect(h.reanchors.first.newWordIndex, 10);
        expect(h.seq.targetWordCursor, 10);

        // Stall at 10 reading from word 0: must not jump backward.
        h.feed('${words[0]}${words[1]}', isNewSegment: true);
        expect(h.reanchors, hasLength(1));
        expect(h.seq.targetWordCursor, 10);
      }
    });

    const forwardOnly = TrackerConfig(
      enableAutoReanchor: true,
      reanchorStallThreshold: 30,
      reanchor: ReanchorPolicy(allowBackward: false, maxDistRatio: 0.15),
    );

    List<int> span(int from, int to) => [for (int i = from; i < to; i++) i];

    // Reads [words] letter by letter, as one take that starts at the first.
    // The mic restarts before the word at position [restartAt].
    SequencerHarness read(
      QuranTrack track,
      List<int> words, {
      TrackerConfig config = forwardOnly,
      int restartAt = 0,
    }) {
      final h = SequencerHarness.fromTrack(
        track,
        startWord: words.first,
        config: config,
      );
      final heard = StringBuffer();
      for (final (i, w) in words.indexed) {
        if (i == restartAt) heard.clear();
        for (final ch in h.word(w).split('')) {
          final bool first = heard.isEmpty;
          heard.write(ch);
          h.feed(heard.toString(), isNewSegment: first);
        }
      }
      return h;
    }

    test('a rival just past the allowed distance still blocks the jump', () {
      final track = repo.buildSurahTrack(77);
      // Heard while the end of 77:15 is repeated; ayah 24 says it again.
      final res = AutoReanchorFinder.findReanchor(
        rawQuery: 'ذiلiلمuكaذiبiiنءaلaميaومaءiذ',
        fullPhonemes: track.fullPhonemes,
        wordBoundaries: track.wordBoundaries,
        wordCount: track.wordCount,
        targetWordCursor: 42,
        config: forwardOnly.copyWith(
          reanchor: const ReanchorPolicy(allowBackward: false),
        ),
      );
      expect(res, isNull);
    });

    test('a jump to a similar ayah is undone when the reader corrects it', () {
      final track = repo.buildSurahTrack(24);
      final at = repo.wordOffsetInSurah(24, 21, 3);
      final twin = repo.wordOffsetInSurah(24, 58, 3);
      final slip = [
        ...span(at - 2, at),
        ...span(twin, twin + 7),
        ...span(at, at + 12),
      ];
      final h = read(track, slip);
      expect(h.reanchors.first.newWordIndex, greaterThan(at + 100));
      expect(h.seq.targetWordCursor, at + 12);

      // With lookback off nothing moves back, not even after a jump.
      final off = read(
        track,
        slip,
        config: forwardOnly.copyWith(
          policy: const MatchingPolicy(maxLookbackWords: 0),
        ),
      );
      expect(off.reanchors, hasLength(1));

      // A mic restart before the correction, or a longer slip, changes nothing.
      expect(read(track, slip, restartAt: 9).seq.targetWordCursor, at + 12);
      final long = [
        ...span(at - 2, at),
        ...span(twin, twin + 16),
        ...span(at, at + 12),
      ];
      expect(read(track, long).seq.targetWordCursor, at + 12);
    });

    test('a jump is undone after the last word too', () {
      final track = repo.buildSurahTrack(3);
      final at = repo.wordOffsetInSurah(3, 151, 1);
      final slip = [
        ...span(at - 2, at),
        ...span(repo.wordOffsetInSurah(3, 200, 1), track.wordCount),
        ...span(at, at + 16),
      ];
      expect(read(track, slip).seq.targetWordCursor, at + 16);

      // With lookback off, both ways to turn it off, the end stays the end.
      for (final policy in const [
        MatchingPolicy(maxLookbackWords: 0),
        MatchingPolicy(lookbackTargetVerdicts: {}),
      ]) {
        final off = read(
          track,
          slip,
          config: forwardOnly.copyWith(policy: policy),
        );
        expect(off.seq.targetWordCursor, track.wordCount);
      }
    });

    test('slipping again and again does not jump back and forth', () {
      final track = repo.buildSurahTrack(24);
      final at = repo.wordOffsetInSurah(24, 21, 3);
      final twin = repo.wordOffsetInSurah(24, 58, 3);
      final h = read(track, [
        ...span(at - 2, at),
        for (int n = 0; n < 5; n++) ...[
          ...span(twin, twin + 7),
          ...span(at - 2, at),
        ],
        ...span(at, at + 12),
      ]);
      // One jump and its undo, then the app stays with the reader's own place.
      expect(h.reanchors, hasLength(2));
      expect(h.seq.targetWordCursor, at + 12);
    });

    test('a jump lands where the reader is, not on a later repeat', () {
      final track = repo.buildSurahTrack(113);
      int ayah(int n) => repo.wordOffsetInSurah(113, n, 1);
      // Ayah 2 is left out, and ayahs 3, 4 and 5 all open with the same words.
      final h = read(track, [
        ...span(0, ayah(2)),
        ...span(ayah(3), track.wordCount),
      ]);
      expect(h.seq.targetWordCursor, track.wordCount);
      for (int w = ayah(4) + 1; w < track.wordCount; w++) {
        expect(h.latestVerdicts[w], WordEvaluationVerdict.correct, reason: 'w$w');
      }
    });

    test('a jump lands also when its first words are misheard', () {
      final track = repo.buildSurahTrack(18);
      final int at = repo.wordOffsetInSurah(18, 9, 2);
      final h = SequencerHarness.fromTrack(
        track,
        config: forwardOnly.copyWith(
          matchingStrictness: MatchingStrictness.strict,
        ),
      );
      // Two words are read with a letter changed, the rest is right.
      final heard = h.word(at).replaceAll('ت', 'ط') +
          h.word(at + 1).replaceAll('ن', 'م') +
          [for (final w in span(at + 2, at + 14)) h.word(w)].join();
      for (int n = 1; n <= heard.length; n++) {
        h.feed(
          heard.substring(0, n),
          isNewSegment: n == 1,
          isFinal: n == heard.length,
        );
      }
      expect(h.reanchors, hasLength(1));
      expect(h.seq.targetWordCursor, at + 14);
    });

    test('a jump does not turn the short word it lands on red', () {
      final track = repo.buildSurahTrack(18);
      final int at = repo.wordOffsetInSurah(18, 86, 2);
      final h = SequencerHarness.fromTrack(
        track,
        startWord: repo.wordOffsetInSurah(18, 85, 1),
        config: forwardOnly,
      );
      // Heard beside a fan: ayah 85 is half lost and the word after the short
      // one is misheard.
      const heard = 'عaسaبaبaaءiذaaبaaغمaغرiبaشaمسiوaجaدaهaa';
      for (int n = 1; n <= heard.length; n++) {
        h.feed(heard.substring(0, n), isNewSegment: n == 1);
      }
      expect(h.reanchors.single.newWordIndex, at);
      expect(h.latestVerdicts[at], WordEvaluationVerdict.correct);
      expect(h.seq.targetWordCursor, greaterThanOrEqualTo(at + 4));
    });

    test('stuttering and repeating never lose the reader', () {
      for (final surah in [18, 26, 55, 77, 83]) {
        final track = repo.buildSurahTrack(surah);
        for (int at = 12; at + 12 < track.wordCount; at += 53) {
          int ayah = at - 1;
          while (ayah > 0 &&
              track.wordKeys[ayah - 1].ayah == track.wordKeys[at - 1].ayah) {
            ayah--;
          }
          final repeats = <String, List<int>>{
            'one word 8 times': [for (int n = 0; n < 8; n++) at - 1],
            'three words 4 times': [
              for (int n = 0; n < 4; n++) ...span(at - 3, at),
            ],
            'eight words again': span(at - 8, at),
            'the ayah again': span(ayah, at),
          };
          for (final MapEntry(key: how, value: again) in repeats.entries) {
            final h = read(track, [
              ...span(at - 6, at),
              ...again,
              ...span(at, at + 10),
            ]);
            expect(
              h.seq.targetWordCursor,
              at + 10,
              reason: '$surah word $at, $how: ${h.reanchors.length} jumps',
            );
          }
        }
      }
    });
  });
}
