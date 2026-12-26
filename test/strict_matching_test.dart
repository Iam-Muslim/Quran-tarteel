import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';
import 'package:quran_tarteel/src/dictation/word_matcher.dart';

import 'sequencer_harness.dart';

String _consSkeleton(String p) {
  final sb = StringBuffer();
  for (int i = 0; i < p.length; i++) {
    final c = p.codeUnitAt(i);
    if (!PhoneticSymbols.isVowelChar(c)) sb.writeCharCode(c);
  }
  return sb.toString();
}

void main() {
  const strictConfig = TrackerConfig(
    matchingStrictness: MatchingStrictness.strict,
  );
  final generalConfig = TrackerConfig.general();

  WordMatchResult? match(
    QuranDictationMatcher matcher,
    String ref,
    String asr, {
    TrackerConfig config = strictConfig,
    bool isFinal = true,
    bool speech = false,
    bool strictSkip = false,
    List<TokenNeuralAcoustics>? asrAcoustics,
  }) =>
      matcher.matchWord(
        asrText: asr,
        asrTimestamps: List.generate(asr.length, (i) => (i + 1) * 0.05),
        fullPhonemes: ref,
        refStart: 0,
        refEnd: ref.length,
        config: config,
        isFinal: isFinal,
        speech: speech,
        strictSkip: strictSkip,
        asrAcoustics: asrAcoustics,
      );

  test('strict stays strict when a policy turns lookback off', () {
    const lookbackOff = MatchingPolicy(maxLookbackWords: 0);
    const config = TrackerConfig(
      matchingStrictness: MatchingStrictness.strict,
      policy: lookbackOff,
    );
    expect(
      config.policy,
      const MatchingPolicy(
        maxConsonantEdits: 0,
        maxVowelEdits: 0,
        maxTotalCost: 0,
        maxLookbackWords: 0,
      ),
    );
    // A wrong vowel, which `general` forgives.
    final matcher = QuranDictationMatcher();
    const general = TrackerConfig(policy: lookbackOff);
    expect(general.policy, lookbackOff);
    expect(match(matcher, 'مuسلiمuuن', 'مuسلaمuuن', config: general), isNotNull);
    expect(match(matcher, 'مuسلiمuuن', 'مuسلaمuuن', config: config), isNull);
    // Changing the mode later keeps the lookback setting.
    expect(
      general.copyWith(matchingStrictness: MatchingStrictness.strict).policy,
      config.policy,
    );
    expect(
      config.copyWith(matchingStrictness: MatchingStrictness.general).policy,
      lookbackOff,
    );
  });

  group('Strict mode: zero false positives on targeted confusables', () {
    final matcher = QuranDictationMatcher();

    final rejectedPairs = <(String ref, String asr, String label)>[
      // Plural / gender / case endings (ii vs uu, ii vs aa, uu vs aa)
      ('مuسلiمuuن', 'مuسلiمiiن', 'مسلمون vs مسلمين'),
      ('مuسلiمuuنa', 'مuسلiمiiنa', 'مسلمونَ vs مسلمينَ'),
      ('مuسلiمiiن', 'مuسلiمuuن', 'مسلمين vs مسلمون'),
      ('مuسلiمuuن', 'مuسلiمaaن', 'مسلمون vs مسلمان'),
      ('مuءمiنuuن', 'مuءمiنiiن', 'مؤمنون vs مؤمنين'),
      ('كaaفiرuuن', 'كaaفiرiiن', 'كافرون vs كافرين'),
      ('ظaaلiمuuن', 'ظaaلiمiiن', 'ظالمون vs ظالمين'),
      ('صaaلiحuuن', 'صaaلiحiiن', 'صالحون vs صالحين'),
      ('عaaلaمiiن', 'عaaلiمuuن', 'عالمين vs عالمون'),
      ('مuتaقuuن', 'مuتaقiiن', 'متقون vs متقين'),

      // Unrelated / consonant swaps / insertions / deletions / transpositions
      ('سaبiح', 'بaصaر', 'سبح vs بصر'),
      ('بaصaر', 'سaبiح', 'بصر vs سبح'),
      ('سaبiح', 'سaرiح', 'سبح vs سرح (1 cons sub)'),
      ('سaبiح', 'شaبiح', 'سبح vs شبح (1 cons sub)'),
      ('بaصaر', 'نaصaر', 'بصر vs نصر (1 cons sub)'),
      ('بaصaر', 'صaبaر', 'بصر vs صبر (transposition)'),
      ('رaحiم', 'حaرiم', 'رحم vs حرم (transposition)'),
      ('فaمaa', 'وaلa', 'فما vs ولا'),
      ('فaمaa', 'وaلaa', 'فما vs ولا (alt)'),
      ('عaلiم', 'عaمiل', 'علم vs عمل (transposition)'),
      ('رaبi', 'رaحiiم', 'رب vs رحيم'),
      ('مaلiك', 'فaلaك', 'ملك vs فلك'),
      ('قaaلa', 'مaaلa', 'قال vs مال'),
      ('مuسلiمuuن', 'مuصلiحuuن', 'مسلمون vs مصلحون'),
      ('لaaهi', 'لaهu', 'لّٰهِ vs لَهُ'),
      ('لaaهi', 'لaهaa', 'لّٰهِ vs لَهَا'),
      ('لaaهu', 'لaهu', 'لّٰهُ vs لَهُ'),

      // Active vs passive & meaning-changing short vowel swaps
      ('خaلaقa', 'خuلiقa', 'خَلَقَ vs خُلِقَ'),
      ('عaلiمa', 'عuلiمa', 'عَلِمَ vs عُلِمَ'),
      ('جaعaلa', 'جuعiلa', 'جَعَلَ vs جُعِلَ'),
      ('فaتaحa', 'فuتiحa', 'فَتَحَ vs فُتِحَ'),
      ('مaن', 'مiن', 'مَنْ vs مِنْ'),
      ('ءaن', 'ءiن', 'أَنْ vs إِنْ'),
      ('عaلaيكa', 'عaلaيكi', 'عَلَيْكَ vs عَلَيْكِ'),
      ('رaبaنaa', 'رaبiنaa', 'رَبَّنَا vs رَبِّنَا'),
      ('رaبaنaa', 'رaبuنaa', 'رَبَّنَا vs رَبُّنَا'),
      ('يaعلaمu', 'يaعلaمa', 'يَعْلَمُ vs يَعْلَمَ'),
      ('يaعلaمu', 'يaعلaمi', 'يَعْلَمُ vs يَعْلَمِ'),

      // Short vs long madd vowel swaps
      ('مaلiكi', 'مaaلiكi', 'مَلِكِ vs مَالِكِ'),
      ('مaaلiكi', 'مaلiكi', 'مَالِكِ vs مَلِكِ'),
      ('قaتaلa', 'قaaتaلa', 'قَتَلَ vs قَاتَلَ'),
      ('قaaتaلa', 'قaتaلa', 'قَاتَلَ vs قَتَلَ'),
      ('سaلaم', 'سaلaaم', 'سَلَم vs سَلَام'),
      ('قuل', 'قuuل', 'قُلْ vs قُولْ'),
      ('ضaaلiiن', 'ضiلiiن', 'ضَالِّين vs ضِلِّين'),
      ('عaلiمa', 'عaaلiمa', 'عَلِمَ vs عَالِمَ'),

      // Sukoon vs harakah (vowel insertion / deletion)
      ('مiن', 'مiنa', 'مِنْ vs مِنَ'),
      ('لaم', 'لiمa', 'لَمْ vs لِمَ'),

      // Trailing vowel truncation (cost=0 bug) & singular vs dual & pronoun swaps
      ('لaهu', 'لaهuu', 'لَهُ vs لَهُو'),
      ('لaهu', 'لaهaa', 'لَهُ vs لَهَا'),
      ('لaهa', 'لaهaa', 'لَهَ vs لَهَا'),
      ('بiهi', 'بiهaa', 'بِهِ vs بِهَا'),
      ('فaعaلa', 'فaعaلaa', 'فَعَلَ vs فَعَلَا'),
      ('كaaنa', 'كaaنaa', 'كَانَ vs كَانَا'),
      ('رaبi', 'رaبii', 'رَبِّ vs رَبِّي'),
      ('دiiن', 'دiiنi', 'دِين vs دِينِ'),
      ('دiiن', 'دiiنu', 'دِين vs دِينُ'),
      ('دiiن', 'دiiنa', 'دِين vs دِينَ'),
      ('دiiن', 'دiiنii', 'دِين vs دِينِي'),
      ('سaبiح', 'سaبiحuu', 'سَبِّحْ vs سَبِّحُوا'),
      ('بi', 'بaصaر', 'بِ vs بَصَر'),
      ('رaحiiم', 'رaحمaaنi', 'رَحِيم vs رَحْمٰنِ'),
      ('مuءمiن', 'مuءمiنuuن', 'مُؤْمِن vs مُؤْمِنُون'),
      ('مuسلiم', 'مuسلiمuuن', 'مُسْلِم vs مُسْلِمُون'),

      // Leading-noise cases with mismatching vowels/interior still rejected
      ('سaبiح', 'يuسaبiحu', 'سبح vs يسبح'),
      ('قuل', 'تaقuلu', 'قل vs تقل'),
      ('قuل', 'يaقuuلu', 'قل vs يقول'),
      ('بaصaر', 'ءaبصaaر', 'بصر vs أبصار'),
      ('عaلiم', 'يaعلaمuuن', 'علم vs يعلمون'),
      ('ضaaلiiن', 'لمuضiلiiنa', 'ضالين vs المضلين'),
      ('دiiن', 'ءiهدiنa', 'دين vs اهدنا'),
      ('مaaلiكi', 'ءaعمaaلuكuم', 'مالك vs أعمالكم'),
      ('نaعبuدu', 'لiنaعبuدa', 'نعبد vs لنعبد'),
    ];

    for (final (ref, asr, label) in rejectedPairs) {
      test('rejects $label (ref=$ref, asr=$asr)', () {
        expect(
          match(matcher, ref, asr, isFinal: true),
          isNull,
          reason: 'strict must reject "$asr" for "$ref" ($label)',
        );
        expect(
          match(matcher, ref, asr, isFinal: false, speech: true),
          isNull,
          reason: 'strict (streaming) must reject "$asr" for "$ref" ($label)',
        );
      });
    }

    test('high neural altProbs cannot bypass strict rejection', () {
      const ref = 'مuسلiمuuن';
      const asr = 'مuسلiمiiن';
      final acoustics = List<TokenNeuralAcoustics>.generate(
        asr.length,
        (i) => const TokenNeuralAcoustics(
          altProbs: {'uu': 0.99, 'u': 0.99, 'i': 0.99},
        ),
      );
      expect(
        match(matcher, ref, asr, asrAcoustics: acoustics),
        isNull,
      );

      const refCons = 'سaبiح';
      const asrCons = 'سaرiح';
      final consAcoustics = List<TokenNeuralAcoustics>.generate(
        asrCons.length,
        (_) => const TokenNeuralAcoustics(altProbs: {'ب': 0.99}),
      );
      expect(
        match(matcher, refCons, asrCons, asrAcoustics: consAcoustics),
        isNull,
      );
    });

    test('exact words and valid consonant-followed stream prefixes match cleanly', () {
      final exact = match(matcher, 'مuسلiمuuن', 'مuسلiمuuن');
      expect(exact, isNotNull);
      expect(exact!.pathCost, 0.0);
      expect(exact.consEdits, 0);
      expect(exact.vowelEdits, 0);
      expect(exact.skippedCons, 0);

      // Multi-word unspaced stream where the next word starts with a consonant.
      final streamed = match(
        matcher,
        'مuسلiمuuن',
        'مuسلiمuuنلaaهi',
        isFinal: false,
        speech: true,
      );
      expect(streamed, isNotNull);
      expect(streamed!.cleanAsr, 'مuسلiمuuن');
      expect(streamed.tokensConsumed, 'مuسلiمuuن'.length);
    });

    test('strict waqf allows dropping one trailing short vowel only when stopped at end of stream', () {
      for (final (ref, waqf) in [
        ('كaتaبa', 'كaتaب'),
        ('مiنa', 'مiن'),
        ('يaعلaمu', 'يaعلaم'),
        ('نaعبuدu', 'نaعبuد'),
        ('مaaلiكi', 'مaaلiك'),
      ]) {
        expect(match(matcher, ref, waqf, isFinal: false, speech: true), isNull);
        expect(match(matcher, ref, waqf, isFinal: false, speech: false), isNotNull);
        expect(match(matcher, ref, waqf, isFinal: true, speech: false), isNotNull);
      }
      // Reject mid-phrase drop, wrong trailing vowel, madd drop, and 1-cons word.
      expect(match(matcher, 'مaaلiكi', 'مaaلiكيaومi', isFinal: false, speech: false), isNull);
      expect(match(matcher, 'مaaلiكi', 'مaaلiكu', isFinal: false, speech: false), isNull);
      expect(match(matcher, 'فaمaa', 'فaمa', isFinal: false, speech: false), isNull);
      expect(match(matcher, 'بi', 'ب', isFinal: false, speech: false), isNull);
    });

    test('free leading prefix skip remains enabled in strict mode', () {
      for (final (ref, asr, label) in [
        ('سaبiح', 'بaصaرسaبiح', 'garbage + سبح'),
        ('سaبiح', 'وaسaبiح', 'و + سبح'),
        ('بaصaر', 'وaبaصaر', 'و + بصر'),
        ('يaومi', 'وaبiليaومi', 'وبال + يوم'),
        ('لaaهi', 'لiلaaهi', 'لِ + للهِ'),
      ]) {
        final res = match(matcher, ref, asr, isFinal: true);
        expect(res, isNotNull, reason: 'free skip should allow $label');
        expect(res!.consEdits, 0);
        expect(res.vowelEdits, 0);
        expect(res.skippedCons, greaterThan(0));
        expect(res.cleanAsr, ref);
      }
    });

    test('general mode preserves balanced consonant/vowel tolerance', () {
      expect(match(matcher, 'سaبiح', 'سaرiح', config: generalConfig), isNull);
      expect(
        match(
          matcher,
          'سaبiح',
          'سaرiح',
          config: generalConfig,
          asrAcoustics: const [
            TokenNeuralAcoustics(),
            TokenNeuralAcoustics(),
            TokenNeuralAcoustics(altProbs: {'ب': 0.25}),
            TokenNeuralAcoustics(),
            TokenNeuralAcoustics(),
          ],
        ),
        isNotNull,
      );
      expect(match(matcher, 'مuسلiمuuن', 'مuصلiمuuن', config: generalConfig), isNotNull);
      expect(match(matcher, 'سaبiح', 'بaصaر', config: generalConfig), isNull);
      expect(match(matcher, 'فaمaa', 'وaلa', config: generalConfig), isNull);
      expect(match(matcher, 'فaمaa', 'وaلaa', config: generalConfig), isNull);
    });

    test('VariantWordMatcher still matches legitimate alternate wordForms in strict', () {
      const alt = ComposedWord(
        phoneme: 'مuسلiمuuنa',
        charRuleClasses: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        rules: [],
      );
      final res = VariantWordMatcher.matchWithForms(
        matcher: matcher,
        fullPhonemes: 'مuسلiمuuن',
        wordForms: const [
          [alt],
        ],
        config: strictConfig,
        isTajweed: false,
        wordIndex: 0,
        asrText: 'مuسلiمuuنa',
        asrTimestamps: List.generate(10, (i) => (i + 1) * 0.05),
        asrAcoustics: const [],
        refStart: 0,
        refEnd: 'مuسلiمuuن'.length,
        isFinal: true,
      );
      expect(res, isNotNull);
      expect(res!.variantIndex, 0);
      expect(res.result.cleanAsr, 'مuسلiمuuنa');

      // Wrong plural form (مسلمين) is still rejected even when alt exists.
      final wrong = VariantWordMatcher.matchWithForms(
        matcher: matcher,
        fullPhonemes: 'مuسلiمuuن',
        wordForms: const [
          [alt],
        ],
        config: strictConfig,
        isTajweed: false,
        wordIndex: 0,
        asrText: 'مuسلiمiiن',
        asrTimestamps: List.generate(9, (i) => (i + 1) * 0.05),
        asrAcoustics: const [],
        refStart: 0,
        refEnd: 'مuسلiمuuن'.length,
        isFinal: true,
      );
      expect(wrong, isNull);
    });
  });

  group('DictationSequencer strict end-to-end', () {
    test('wrong similar word stays uncommitted instead of turning green', () {
      for (final (ref, wrong) in [
        ('مuسلiمuuن', 'مuسلiمiiن'),
        ('سaبiح', 'بaصaر'),
        ('سaبiح', 'يuسaبiحu'),
        ('مaلiكi', 'مaaلiكi'),
        ('لaهu', 'لaهuu'),
      ]) {
        final h = SequencerHarness.fromWords(
          [ref, 'لaaهi', 'رaبi'],
          config: strictConfig,
        );
        h.feed(wrong, isFinal: true);
        expect(
          h.latestVerdicts[0],
          isNull,
          reason: 'strict sequencer must not commit "$wrong" for "$ref"',
        );
        expect(h.seq.targetWordCursor, 0);
      }
    });

    test('wrong word followed by valid next pair marks wrong word skipped (red), never green', () {
      for (final wrong in ['مuسلiمiiن', 'مuصلiحuuن', 'بaصaر']) {
        final h = SequencerHarness.fromWords(
          const ['مuسلiمuuن', 'لaaهi', 'رaبi'],
          config: strictConfig,
        );
        h.feed('$wrong' 'لaaهiرaبi', isFinal: true);
        expect(h.latestVerdicts[0], WordEvaluationVerdict.skipped);
        expect(h.latestVerdicts[1], WordEvaluationVerdict.correct);
        expect(h.latestVerdicts[2], WordEvaluationVerdict.correct);
        expect(h.seq.targetWordCursor, 3);
      }
    });

    test('strict mode does not falsely commit wrong word inside Tajweed mode either', () {
      final h = SequencerHarness.fromWords(
        const ['مuسلiمuuن', 'لaaهi'],
        isTajweed: true,
        config: strictConfig,
      );
      h.feed('مuسلiمiiن', isFinal: true);
      expect(h.latestVerdicts[0], isNull);
      expect(h.seq.targetWordCursor, 0);
    });
  });

  group('Real Quran corpus exhaustive strict verification', () {
    late QuranRepository repo;
    late List<String> uniqueWords;
    late Map<String, List<String>> bySkeleton;

    setUpAll(() {
      final jsonStr = File('assets/words_phonemes.json').readAsStringSync();
      repo = QuranRepository()..loadJsonString(jsonStr);
      final unique = <String>{};
      for (int s = 1; s <= repo.surahCount; s++) {
        for (final verse in repo.getSurah(s)) {
          unique.addAll(verse.phonemeWords);
        }
      }
      uniqueWords = unique.toList()..sort();
      bySkeleton = {};
      for (final w in uniqueWords) {
        bySkeleton.putIfAbsent(_consSkeleton(w), () => <String>[]).add(w);
      }
    });

    test('ZERO false positives across ALL same-skeleton distinct word pairs in entire Quran', () {
      final matcher = QuranDictationMatcher();
      int checked = 0;
      int falsePositives = 0;
      final samples = <String>[];

      for (final ws in bySkeleton.values) {
        if (ws.length < 2) continue;
        for (int i = 0; i < ws.length; i++) {
          final ref = ws[i];
          for (int j = 0; j < ws.length; j++) {
            if (i == j) continue;
            final asr = ws[j];
            checked++;
            final res = match(matcher, ref, asr, isFinal: false, speech: true);
            if (res != null) {
              falsePositives++;
              if (samples.length < 10) {
                samples.add('ref=$ref asr=$asr clean=${res.cleanAsr}');
              }
            }
            final stopRes = match(matcher, ref, asr, isFinal: true);
            if (stopRes != null) {
              final bool isWaqf = ref.length >= 2 &&
                  _consSkeleton(ref).length >= 2 &&
                  PhoneticSymbols.isVowelChar(ref.codeUnitAt(ref.length - 1)) &&
                  ref.codeUnitAt(ref.length - 2) !=
                      ref.codeUnitAt(ref.length - 1) &&
                  asr == ref.substring(0, ref.length - 1);
              if (!isWaqf) {
                falsePositives++;
                if (samples.length < 10) {
                  samples.add('stop ref=$ref asr=$asr clean=${stopRes.cleanAsr}');
                }
              }
            }
          }
        }
      }

      expect(checked, greaterThan(25000));
      expect(
        falsePositives,
        0,
        reason: 'Unexpected strict FPs among same-skeleton pairs: $samples',
      );
    });

    test('ZERO false positives across ALL vowel-extended prefix pairs in entire Quran', () {
      final matcher = QuranDictationMatcher();
      int checked = 0;
      int falsePositives = 0;
      final samples = <String>[];

      for (int i = 0; i < uniqueWords.length; i++) {
        final ref = uniqueWords[i];
        for (int j = i + 1; j < uniqueWords.length; j++) {
          final asr = uniqueWords[j];
          if (!asr.startsWith(ref)) break;
          if (!PhoneticSymbols.isVowelChar(asr.codeUnitAt(ref.length))) {
            continue;
          }
          checked++;
          final res = match(matcher, ref, asr, isFinal: true);
          if (res != null) {
            falsePositives++;
            if (samples.length < 10) samples.add('ref=$ref asr=$asr');
          }
        }
      }

      expect(checked, greaterThan(4000));
      expect(
        falsePositives,
        0,
        reason: 'Unexpected strict vowel-prefix FPs: $samples',
      );
    });

    test('leading-consonant superstrings only match via free skip with 0 edits', () {
      final matcher = QuranDictationMatcher();
      int checked = 0;
      int skippedMatches = 0;
      int invalidMatches = 0;
      final skels = [for (final w in uniqueWords) _consSkeleton(w)];

      for (int i = 0; i < 200; i++) {
        final ref = uniqueWords[i];
        final refSkel = skels[i];
        if (refSkel.length < 2) continue;
        for (int j = 0; j < uniqueWords.length; j++) {
          if (i == j) continue;
          final asrSkel = skels[j];
          if (asrSkel.length <= refSkel.length) continue;
          final idx = asrSkel.indexOf(refSkel);
          if (idx <= 0) continue; // strictly leading extra consonant(s)
          final asr = uniqueWords[j];
          checked++;
          final res = match(matcher, ref, asr, isFinal: true);
          if (res != null) {
            final bool isWaqf = ref.length >= 2 &&
                refSkel.length >= 2 &&
                PhoneticSymbols.isVowelChar(ref.codeUnitAt(ref.length - 1)) &&
                ref.codeUnitAt(ref.length - 2) !=
                    ref.codeUnitAt(ref.length - 1) &&
                res.cleanAsr == ref.substring(0, ref.length - 1);
            if (res.skippedCons > 0 &&
                res.consEdits == 0 &&
                res.vowelEdits == 0 &&
                (res.cleanAsr == ref || isWaqf)) {
              skippedMatches++;
            } else {
              invalidMatches++;
            }
          }
        }
      }

      expect(checked, greaterThan(1000));
      expect(invalidMatches, 0);
      expect(skippedMatches, greaterThanOrEqualTo(0));
    });

    test('ALL 114 surahs pass word-by-word and char-by-char streaming in strict mode with 0 skips and 0 lookbacks', () {
      for (int s = 1; s <= repo.surahCount; s++) {
        final track = repo.buildSurahTrack(s);

        // Word-by-word
        final hw = SequencerHarness.fromTrack(track, config: strictConfig);
        final buf = StringBuffer();
        for (int i = 0; i < track.wordCount; i++) {
          buf.write(hw.word(i));
          hw.feed(
            buf.toString(),
            isNewSegment: i == 0,
            isFinal: i == track.wordCount - 1,
          );
        }
        expect(hw.skippedCount, 0, reason: 'Word-by-word skip in Surah $s');
        expect(hw.reanchors, isEmpty, reason: 'Word-by-word lookback in Surah $s');
        expect(
          hw.seq.targetWordCursor,
          track.wordCount,
          reason: 'Word-by-word incomplete in Surah $s',
        );

        // Char-by-char on representative short/medium/long surahs
        if (s <= 10 || s == 18 || s == 36 || s == 55 || s == 67 || s >= 109) {
          final hc = SequencerHarness.fromTrack(track, config: strictConfig);
          final full = track.fullPhonemes;
          for (int len = 1; len <= full.length; len++) {
            hc.feed(
              full.substring(0, len),
              isNewSegment: len == 1,
              isFinal: len == full.length,
            );
          }
          expect(hc.skippedCount, 0, reason: 'Char-by-char skip in Surah $s');
          expect(hc.reanchors, isEmpty, reason: 'Char-by-char lookback in Surah $s');
          expect(
            hc.seq.targetWordCursor,
            track.wordCount,
            reason: 'Char-by-char incomplete in Surah $s',
          );
        }
      }
    });

    test('a right word at a stop stays green after a misread word', () {
      const words = ['مaaلiكi', 'يaومi', 'دiiنi', 'ءiيaaكa', 'نaعبuدu'];
      List<bool> greens(
        String atStop, {
        String next = 'ءiيaaكa',
        bool speech = false,
      }) {
        final h = SequencerHarness.fromWords(words, config: strictConfig);
        // "يوم" is misread, then the reader stops after the next word.
        final heard = 'مaaلiكiيaونi$atStop';
        h.feed(heard);
        h.feed(heard, isNewSegment: false, speech: speech);
        h.feed('$heard$nextنaعبuدu', isNewSegment: false);
        return [
          for (int i = 0; i < words.length; i++)
            h.latestVerdicts[i] == WordEvaluationVerdict.correct,
        ];
      }

      const right = [true, false, true, true, true];
      const wrong = [true, false, false, true, true];
      // The last vowel may be dropped at the stop, and only there.
      expect(greens('دiiن'), right);
      expect(greens('دiiن', speech: true), wrong);
      // A letter added to the word after the stop does not change it.
      expect(greens('دiiن', next: 'مaءiيaaكa'), right);
      // Another letter, vowel or length, or a letter more or less, stays red.
      for (final said in ['دiiم', 'ضiiن', 'دaaن', 'دiن', 'دiiنa', 'دiiنم', 'دii']) {
        expect(greens(said), wrong, reason: said);
      }
    });

    test('strict prefix-extension holds while speech=true and commits when speech=false without isFinal', () {
      // Surah 59:7 word 32 (1-based) is وaتaقu with longer variant وaتaقuu.
      final track = repo.buildRangeTrack(
        (surah: 59, ayah: 7, word: 32),
        (surah: 59, ayah: 7, word: 33),
      );
      final h = SequencerHarness.fromTrack(track, config: strictConfig);

      // 1) User says the shorter form while still speaking -> holds.
      h.feed('وaتaقu', isNewSegment: true, isFinal: false, speech: true);
      expect(h.seq.targetWordCursor, 0);

      // 2) User pauses/stops (speech=false, still isFinal=false) -> commits immediately.
      h.feed('وaتaقu', isFinal: false, speech: false);
      expect(h.seq.targetWordCursor, 1);
      expect(h.verdicts.single.verdict, WordEvaluationVerdict.correct);
      expect(h.verdicts.single.cleanAsr, 'وaتaقu');

      // 3) Same shorter form followed by the extra vowel while speech=true -> commits longer form.
      final h2 = SequencerHarness.fromTrack(track, config: strictConfig);
      h2.feed('وaتaقu', isNewSegment: true, isFinal: false, speech: true);
      expect(h2.seq.targetWordCursor, 0);
      h2.feed('وaتaقuu', isFinal: false, speech: true);
      expect(h2.seq.targetWordCursor, 1);
      expect(h2.verdicts.single.verdict, WordEvaluationVerdict.correct);
      expect(h2.verdicts.single.cleanAsr, 'وaتaقuu');
    });
  });
}
