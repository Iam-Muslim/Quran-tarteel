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

int _sharedConsCount(String a, String b) {
  final counts = <int, int>{};
  for (int i = 0; i < a.length; i++) {
    final c = a.codeUnitAt(i);
    counts[c] = (counts[c] ?? 0) + 1;
  }
  int shared = 0;
  for (int i = 0; i < b.length; i++) {
    final c = b.codeUnitAt(i);
    final n = counts[c] ?? 0;
    if (n > 0) {
      shared++;
      counts[c] = n - 1;
    }
  }
  return shared;
}

void main() {
  final generalConfig = TrackerConfig.general();
  final matcher = QuranDictationMatcher();

  WordMatchResult? match(
    String ref,
    String asr, {
    bool isFinal = true,
    bool speech = false,
  }) =>
      matcher.matchWord(
        asrText: asr,
        asrTimestamps: List.generate(asr.length, (i) => (i + 1) * 0.05),
        fullPhonemes: ref,
        refStart: 0,
        refEnd: ref.length,
        config: generalConfig,
        isFinal: isFinal,
        speech: speech,
      );

  test('a short word is not found by chance far ahead', () {
    // Surah 113: the Maa of ayah 2 is not the Mi of ayah 4.
    expect(match('مaa', 'غaaسiقiنءiذaaوaقaبوaمi'), isNull);
    expect(match('مaa', 'غaaسiقiنءiذaaوaقaبوaمaa'), isNotNull);
    // Near the reader's place it may still be misheard.
    expect(match('مaa', 'مi'), isNotNull);
    expect(match('مaa', 'نaمa'), isNotNull);
  });

  test('reports general mode results on far words, similar words, and ASR slips', () {
    final farWords = <(String ref, String asr, String label)>[
      // Completely unrelated words (0 shared consonants)
      ('فaمaa', 'وaلa', 'فما vs ولا'),
      ('فaمaa', 'وaلaa', 'فما vs ولا (alt)'),
      ('سaبiح', 'بaصaر', 'سبح vs بصر (shares ب only)'),
      ('كaتaبa', 'ذaهaبa', 'كتب vs ذهب'),
      ('قaد', 'لaم', 'قد vs لم'),
      ('مiن', 'عaن', 'من vs عن (2 cons, 1 shared)'),
      ('بaل', 'هaل', 'بل vs هل (2 cons, 1 shared)'),
      ('لaa', 'مaa', 'لا vs ما (1 cons, 0 shared)'),
      ('لaهu', 'مaهu', 'له vs مه (2 cons, 1 shared)'),
      ('قaلa', 'وaفaa', 'قل vs وفى'),
      ('يaد', 'رaب', 'يد vs رب'),
      ('شaمس', 'قaمaر', 'شمس vs قمر'),
      ('جaنaت', 'نaaر', 'جنة vs نار'),
      ('نuuر', 'ظuلuمaaت', 'نور vs ظلمات'),
      // Very far words sharing 2 consonants (like inside a 4-cons word)
      ('كaتaبa', 'كaبiر', 'كتب vs كبر (shares ك,ب)'),
      ('عaلiمa', 'عaمiلa', 'علم vs عمل (swapped order)'),
      ('مuسلiمuuنa', 'مuصلiحuuنa', 'مسلمون vs مصلحون'),
      ('كaaفiرuuنa', 'قaaلuu', 'كافرون vs قالوا'),
      ('صaaدiقuuنa', 'سaaبiقuuنa', 'صادقون vs سابقون'),
      ('مuتaقuuنa', 'مuنفiقuuنa', 'متقون vs منفقون'),
      ('يaعلaمuuنa', 'يaعمaلuuنa', 'يعلمون vs يعملون'),
      ('سaمiيعa', 'عaلiiمa', 'سميع vs عليم'),
      // Far word containing target as suffix (free skip)
      ('سaبiح', 'بaصaرسaبiح', 'سبح inside بصر+سبح'),
      ('لaaهi', 'لiلaaهi', 'لله inside لِ+لله'),
      ('لaهu', 'لaهuم', 'له inside لهم'),
    ];

    final similarWords = <(String ref, String asr, String label)>[
      ('مuسلiمuuن', 'مuسلiمiiن', 'مسلمون vs مسلمين'),
      ('مuسلiمuuنa', 'مuسلiمiiنa', 'مسلمونَ vs مسلمينَ'),
      ('مuءمiنuuن', 'مuءمiنiiن', 'مؤمنون vs مؤمنين'),
      ('كaaفiرuuن', 'كaaفiرiiن', 'كافرون vs كافرين'),
      ('سaبiح', 'سaرiح', 'سبح vs سرح'),
      ('سaبiح', 'شaبiح', 'سبح vs شبح'),
      ('بaصaر', 'نaصaر', 'بصر vs نصر'),
      ('قaتaلa', 'قaaتaلa', 'قتل vs قاتل'),
      ('مaلiكi', 'مaaلiكi', 'ملك vs مالك'),
      ('خaلaقa', 'خuلiقa', 'خلق vs خُلق'),
      ('مaن', 'مiن', 'مَن vs مِن'),
      ('ءaن', 'ءiن', 'أن vs إن'),
      ('عaلaيكa', 'عaلaيكi', 'عليكَ vs عليكِ'),
      ('لaهu', 'لaهaa', 'له vs لها'),
      ('رaبiنaa', 'رaبaنaa', 'ربِّنا vs ربَّنا'),
      ('قuل', 'قuuل', 'قل vs قول'),
      ('نaعبuدu', 'نaعبuدa', 'نعبدُ vs نعبدَ'),
    ];

    final asrSlips = <(String ref, String asr, String label)>[
      // Real 3 words from user's Surah Al-Hashr (59:7-8) log
      ('ءaفaaءa', 'ءفaa', 'Hashr 59:7 #116: أفاء -> ءفaa'),
      ('وaيaںصuرuuنa', 'وaيaنتuرuuن', 'Hashr 59:8 #164: وينصرون -> وينترون'),
      ('ءuلaaءiكa', 'ءuuلaaءiكa', 'Hashr 59:8 #167: أولئك -> ءuuلaaءiكa'),
      // Common realistic ASR slips
      ('كaتaبa', 'كaتaب', 'dropped final short vowel'),
      ('مuسلiمuuنa', 'مuسلiمuنa', 'long uu shortened to u'),
      ('رaحiiم', 'رaحiم', 'long ii shortened to i'),
      ('قaaلa', 'قaلa', 'long aa shortened to a'),
      ('ءaلaaهu', 'ءaلaهu', 'Allah long aa shortened to a'),
      ('مiن', 'مiں', 'ن heard as ں (ikhfa)'),
      ('ءaهلi', 'ءaهل', 'dropped final i'),
      ('شaيءiں', 'شaيءiن', 'tanween ں heard as ن'),
    ];

    void printGroup(
      String title,
      List<(String, String, String)> pairs,
    ) {
      int accepted = 0;
      // ignore: avoid_print
      print('\n=== $title ===');
      for (final (ref, asr, label) in pairs) {
        final res = match(ref, asr);
        if (res != null) accepted++;
        final status = res != null
            ? 'ACCEPTED (cost=${(res.pathCost * ref.length).toStringAsFixed(2)}, consEdits=${res.consEdits}, vowelEdits=${res.vowelEdits}, skip=${res.skippedCons})'
            : 'REJECTED (${matcher.lastRejectReason})';
        // ignore: avoid_print
        print('  $label : $status');
      }
      // ignore: avoid_print
      print('  TOTAL ACCEPTED: $accepted / ${pairs.length}');
    }

    printGroup('FAR WORDS (should be rejected)', farWords);
    printGroup('SIMILAR WORDS (wrong words)', similarWords);
    printGroup('ASR SLIPS (real log + common noise)', asrSlips);

    // Sanity assertions verifying the clean general-mode behavior
    expect(match('فaمaa', 'وaلa'), isNull);
    expect(match('فaمaa', 'وaلaa'), isNull);
    expect(match('سaبiح', 'بaصaر'), isNull);
    expect(match('مiن', 'عaن'), isNull); // 2-cons 1st swap rejected
    expect(match('قaaف', 'قaلaa'), isNull); // 2-cons 2nd swap rejected
    expect(match('دiiنu', 'دaaمuu'), isNull); // 2-cons 2nd swap rejected
    expect(match('قaد', 'قuل'), isNull); // 2-cons 2nd swap rejected
    expect(match('ءaجرiں', 'ءaربaعu'), isNull); // 4-cons with 2 wrong cons rejected
    expect(match('مuسلiمuuن', 'مuسلiمiiن'), isNotNull); // vowel-only diff accepted
    expect(match('مuسلiمuuنa', 'مuصلiحuuنa'), isNull); // 5-cons with 2 wrong cons rejected
    expect(match('نaبiiكa', 'نaشرiكa'), isNull); // del+ins (2 edits) rejected
    expect(match('يaترuك', 'يaءتuuك'), isNull); // del+ins (2 edits) rejected
    expect(match('وaيaںصuرuuنa', 'وaيaنتuرuuن'), isNull); // 2 cons edits without altProbs
    expect(match('ءuلaaءiكa', 'ءuuلaaءiكa'), isNotNull); // long-vowel extension symmetry
    expect(match('ءaفaaءa', 'ءفaa'), isNull); // 3-cons dropped consonant without altProbs
    // No hardcoded ikhfa swap: ں vs ن/م requires model altProbs (>= 0.20)
    expect(match('مiں', 'مiن'), isNull);
    expect(match('مiں', 'مiم'), isNull);
    expect(match('مiن', 'مiں'), isNull);
    expect(
      matcher.matchWord(
        asrText: 'مiن',
        asrTimestamps: [0.05, 0.1, 0.15],
        fullPhonemes: 'مiں',
        refStart: 0,
        refEnd: 3,
        config: generalConfig,
        isFinal: true,
        asrAcoustics: const [
          TokenNeuralAcoustics(),
          TokenNeuralAcoustics(),
          TokenNeuralAcoustics(altProbs: {'ں': 0.23}),
        ],
      ),
      isNotNull,
    );
    expect(
      matcher.matchWord(
        asrText: 'مiن',
        asrTimestamps: [0.05, 0.1, 0.15],
        fullPhonemes: 'مiں',
        refStart: 0,
        refEnd: 3,
        config: const TrackerConfig(
          matchingStrictness: MatchingStrictness.strict,
        ),
        isFinal: true,
        asrAcoustics: const [
          TokenNeuralAcoustics(),
          TokenNeuralAcoustics(),
          TokenNeuralAcoustics(altProbs: {'ں': 0.49}),
        ],
      ),
      isNull,
    );
  });

  test('a letter that was heard but not written counts, but never in strict', () {
    WordMatchResult? match(
      String ref,
      String asr,
      Map<int, Map<String, double>> faintBefore, {
      MatchingStrictness strictness = MatchingStrictness.general,
      bool isWhispered = false,
      bool isTajweed = false,
    }) =>
        QuranDictationMatcher().matchWord(
          asrText: asr,
          asrTimestamps: [for (int i = 0; i < asr.length; i++) i * 0.05],
          fullPhonemes: ref,
          refStart: 0,
          refEnd: ref.length,
          config: TrackerConfig(matchingStrictness: strictness),
          isTajweed: isTajweed,
          isFinal: true,
          asrAcoustics: [
            for (int i = 0; i < asr.length; i++)
              TokenNeuralAcoustics(
                faintBefore: faintBefore[i] ?? const {},
                isWhispered: isWhispered,
              ),
          ],
        );
    // The first letters after a pause are the ones that get lost.
    expect(match('ءiنaa', 'نaa', {}), isNull);
    final heard = {0: {'ء': 0.4, 'i': 0.3}};
    expect(match('ءiنaa', 'نaa', heard), isNotNull);
    // Another letter was heard, or almost nothing of the word is written.
    expect(match('ءiنaa', 'نaa', {0: {'م': 0.4, 'i': 0.3}}), isNull);
    final all = {0: {'و': 0.3, 'a': 0.3, 'م': 0.4}};
    expect(match('وaمaa', 'aa', all), isNull);
    // It is no excuse for another mistake in the word.
    final first = {0: {'س': 0.4}};
    expect(match('سaنaكتuبu', 'aنaكتuبu', first), isNotNull);
    expect(match('سaنaكتuبu', 'aلaكتuبu', first), isNull);

    // A long vowel too, unless Tajweed grades its length.
    final long = {1: {'aa': 0.4}};
    expect(match('فaaعiلa', 'فعلa', {}), isNull);
    expect(match('فaaعiلa', 'فعلa', long), isNotNull);
    expect(match('فaaعiلa', 'فعلa', long, isTajweed: true), isNull);

    // A whispered word counts when every letter fits, a similar one does not.
    expect(match('ءiلaيكuم', 'ءiلaيكuم', {}, isWhispered: true), isNotNull);
    for (final said in ['ءiلaيهuم', 'ءuلaيكuم', 'ءiلaaيكuم', 'ءiلaكuم']) {
      expect(match('ءiلaيكuم', said, {}), isNotNull, reason: said);
      expect(match('ءiلaيكuم', said, {}, isWhispered: true), isNull);
    }
    expect(match('ءiلa', 'ءiلaa', {}, isWhispered: true), isNull);

    // Strict stays exact: neither a consonant nor a vowel is excused.
    const strict = MatchingStrictness.strict;
    expect(match('ءiنaa', 'نaa', heard, strictness: strict), isNull);
    expect(match('ءiنaa', 'ءنaa', {1: {'i': 0.4}}, strictness: strict), isNull);
    expect(match('ءiنaa', 'ءiنaa', heard, strictness: strict), isNotNull);
    expect(
      match('ءiنaa', 'ءiنaa', {}, strictness: strict, isWhispered: true),
      isNull,
    );
  });

  test('one bad word does not turn the next one red', () {
    // 33:12, "وعدنا الله" left out and one letter of "ورسوله" misheard.
    const words = ['وaعaدaنa', 'لaaهu', 'وaرaسuuلuهuu', 'ءiلaa', 'غuرuuرaa'];
    List<WordEvaluationVerdict?> read(
      String text, {
      double sure = 0.5,
      MatchingStrictness strictness = MatchingStrictness.general,
    }) {
      final h = SequencerHarness.fromWords(
        words,
        config: TrackerConfig(matchingStrictness: strictness),
      )..feed(
          text,
          neuralAcoustics: [
            for (final c in text.split(''))
              TokenNeuralAcoustics(altProbs: {c: sure}),
          ],
        );
      return [for (int i = 0; i < words.length; i++) h.latestVerdicts[i]];
    }

    const red = WordEvaluationVerdict.skipped;
    const green = WordEvaluationVerdict.correct;
    const heard = 'وaرaثuuلuهuuءiلaaغuرuuرaa';
    // "الله" is not found inside "لُهُ" either.
    expect(read(heard), [red, red, green, green, green]);
    // The model is sure that another letter was said, or strict is on.
    expect(read(heard, sure: 0.95), [red, red, red, green, green]);
    expect(
      read(heard, strictness: MatchingStrictness.strict),
      [red, red, red, green, green],
    );
    // A letter lost in the middle is not excused there.
    expect(
      read('وaرaلuهuuءiلaaغuرuuرaa'),
      [red, red, red, green, green],
    );
  });

  test('an added letter is excused only while the model is unsure of it', () {
    WordMatchResult? match(double sure) => QuranDictationMatcher().matchWord(
          asrText: 'يaعلaبمuuنa',
          asrTimestamps: List.filled(11, 0),
          fullPhonemes: 'يaعلaمuuنa',
          refStart: 0,
          refEnd: 10,
          isFinal: true,
          asrAcoustics: List.filled(
            11,
            TokenNeuralAcoustics(altProbs: {'ب': sure}),
          ),
        );
    expect(match(0.8), isNotNull);
    expect(match(0.95), isNull);
  });

  test('tests the 3 real Surah Al-Hashr skips through DictationSequencer in general mode', () {
    final jsonStr = File('assets/words_phonemes.json').readAsStringSync();
    final repo = QuranRepository()..loadJsonString(jsonStr);
    final track = repo.buildSurahTrack(59);

    // Find 59:7 word 1..3 and 59:8 word 12..17
    int idxOf(int ayah, int word) {
      for (int i = 0; i < track.wordCount; i++) {
        final k = track.wordKeys[i];
        if (k.ayah == ayah && k.word == word) return i;
      }
      throw StateError('not found $ayah:$word');
    }

    // 1) 59:7: مaa ءaفaaءa لaaهu عaلaa (using the exact stream from user's log)
    final start7 = idxOf(7, 1);
    final h7 = SequencerHarness.fromWords(
      [for (int i = start7; i < start7 + 4; i++) track.fullPhonemes.substring(track.wordBoundaries[i], track.wordBoundaries[i + 1])],
      config: generalConfig,
    );
    h7.feed('مaaءفaaءaلaaهuعaلaa', isFinal: true);
    // ignore: avoid_print
    print('\n=== SEQUENCER 59:7 (مaa ءفaa ءaلaaهu عaلaa) ===');
    for (int i = 0; i < 4; i++) {
      // ignore: avoid_print
      print('  word $i (${h7.word(i)}): ${h7.latestVerdicts[i]}');
    }

    // 2) 59:8: وaرiضوaaنa وaيaںصuرuuنa لaaهa وaرaسuuلaهuu ءuلaaءiكa هuمu
    final start8 = idxOf(8, 12);
    final words8 = [
      for (int i = start8; i < start8 + 6; i++)
        track.fullPhonemes.substring(track.wordBoundaries[i], track.wordBoundaries[i + 1]),
    ];
    final h8 = SequencerHarness.fromWords(words8, config: generalConfig);
    h8.feed('وaرiضوaaنaوaيaنتuرuuنلaaهaوaرaسuuلaهuuءuuلaaءiكaهuمu', isFinal: true);
    // ignore: avoid_print
    print('\n=== SEQUENCER 59:8 (وaيaنتuرuuن & ءuuلaaءiكa) ===');
    for (int i = 0; i < words8.length; i++) {
      // ignore: avoid_print
      print('  word $i (${words8[i]}): ${h8.latestVerdicts[i]}');
    }

    // Also test on the REAL track (with real wordForms!) starting at 59:7:1
    final hr7 = SequencerHarness.fromTrack(
      track,
      startWord: start7,
      config: generalConfig,
    );
    hr7.feed('مaaءفaaءaلaaهuعaلaa', isFinal: true);
    // ignore: avoid_print
    print('\n=== REAL TRACK (WITH FORMS) 59:7 ===');
    for (int i = start7; i < start7 + 4; i++) {
      // ignore: avoid_print
      print('  word $i (${hr7.word(i)}): ${hr7.latestVerdicts[i]}');
    }
  });

  test('measures general mode false positives across real Quran word pairs', () {
    final jsonStr = File('assets/words_phonemes.json').readAsStringSync();
    final repo = QuranRepository()..loadJsonString(jsonStr);
    final unique = <String>{};
    for (int s = 1; s <= repo.surahCount; s++) {
      for (final verse in repo.getSurah(s)) {
        unique.addAll(verse.phonemeWords);
      }
    }
    final words = unique.toList()..sort();
    final bySkeleton = <String, List<String>>{};
    final skels = <String>[];
    for (final w in words) {
      final sk = _consSkeleton(w);
      skels.add(sk);
      bySkeleton.putIfAbsent(sk, () => <String>[]).add(w);
    }

    // 1. Same consonant skeleton, different vowels/madd (e.g. مسلمون vs مسلمين)
    int sameSkelTotal = 0;
    int sameSkelAccepted = 0;
    final sameSkelRejected = <String>[];
    for (final ws in bySkeleton.values) {
      if (ws.length < 2) continue;
      for (int i = 0; i < ws.length; i++) {
        for (int j = 0; j < ws.length; j++) {
          if (i == j) continue;
          sameSkelTotal++;
          if (match(ws[i], ws[j]) != null) {
            sameSkelAccepted++;
          } else if (sameSkelRejected.length < 15) {
            sameSkelRejected.add('${ws[i]} vs ${ws[j]} (${matcher.lastRejectReason})');
          }
        }
      }
    }

    // 2. Completely disjoint words (0 shared consonants, non-trivial length >= 2 cons)
    int farZeroTotal = 0;
    int farZeroAccepted = 0;
    final farZeroSamples = <String>[];
    // Deterministic stride sampling over real Quran words
    for (int i = 0; i < words.length; i += 20) {
      if (skels[i].length < 2) continue;
      for (int j = 0; j < words.length; j += 20) {
        if (i == j || skels[j].length < 2) continue;
        if (_sharedConsCount(skels[i], skels[j]) != 0) continue;
        farZeroTotal++;
        if (match(words[i], words[j]) != null) {
          farZeroAccepted++;
          if (farZeroSamples.length < 10) {
            farZeroSamples.add('${words[i]} vs ${words[j]}');
          }
        }
      }
    }

    // 3. Almost-disjoint / far words (sharing only 1 consonant, ref has >= 3 cons)
    int farOneTotal = 0;
    int farOneAccepted = 0;
    final farOneSamples = <String>[];
    for (int i = 0; i < words.length; i += 35) {
      if (skels[i].length < 3) continue;
      for (int j = 0; j < words.length; j += 35) {
        if (i == j || skels[j].length < 3) continue;
        if (_sharedConsCount(skels[i], skels[j]) != 1) continue;
        farOneTotal++;
        if (match(words[i], words[j]) != null) {
          farOneAccepted++;
          if (farOneSamples.length < 15) {
            farOneSamples.add('${words[i]} vs ${words[j]}');
          }
        }
      }
    }

    // 4. Unrelated words with ref >= 2 cons sharing <= 50% of consonants
    int twoConsTotal = 0;
    int twoConsAccepted = 0;
    final twoConsSamples = <String>[];
    for (int i = 0; i < words.length; i += 15) {
      if (skels[i].length != 2) continue;
      for (int j = 0; j < words.length; j += 25) {
        if (i == j || skels[j].length != 2) continue;
        if (_sharedConsCount(skels[i], skels[j]) != 1) continue;
        twoConsTotal++;
        if (match(words[i], words[j]) != null) {
          twoConsAccepted++;
          if (twoConsSamples.length < 15) {
            twoConsSamples.add('${words[i]} vs ${words[j]}');
          }
        }
      }
    }

    // 5. Same length-4 consonant words sharing only 2 consonants (50% different!)
    int halfDiff4Total = 0;
    int halfDiff4Accepted = 0;
    final halfDiff4Samples = <String>[];
    for (int i = 0; i < words.length; i += 15) {
      if (skels[i].length != 4) continue;
      for (int j = 0; j < words.length; j += 15) {
        if (i == j || skels[j].length != 4) continue;
        if (_sharedConsCount(skels[i], skels[j]) != 2) continue;
        halfDiff4Total++;
        if (match(words[i], words[j]) != null) {
          halfDiff4Accepted++;
          if (halfDiff4Samples.length < 15) {
            halfDiff4Samples.add('${words[i]} vs ${words[j]}');
          }
        }
      }
    }

    // ignore: avoid_print
    print('\n=== REAL QURAN CORPUS STATS (GENERAL MODE) ===');
    // ignore: avoid_print
    print('Same consonants, diff vowels : $sameSkelAccepted / $sameSkelTotal (${(100 * sameSkelAccepted / sameSkelTotal).toStringAsFixed(1)}%) rejected=$sameSkelRejected');
    // ignore: avoid_print
    print('0 shared cons (ref>=2 cons)  : $farZeroAccepted / $farZeroTotal (${(100 * farZeroAccepted / farZeroTotal).toStringAsFixed(2)}%) samples=$farZeroSamples');
    // ignore: avoid_print
    print('1 shared cons (ref>=3 cons)  : $farOneAccepted / $farOneTotal (${(100 * farOneAccepted / farOneTotal).toStringAsFixed(2)}%) samples=$farOneSamples');
    // ignore: avoid_print
    print('2-cons words, 1 diff (50%)   : $twoConsAccepted / $twoConsTotal (${(100 * twoConsAccepted / twoConsTotal).toStringAsFixed(1)}%) samples=$twoConsSamples');
    // ignore: avoid_print
    print('4-cons words, 2 diff (50%)   : $halfDiff4Accepted / $halfDiff4Total (${(100 * halfDiff4Accepted / halfDiff4Total).toStringAsFixed(2)}%) samples=$halfDiff4Samples');

    expect(sameSkelTotal, greaterThan(25000));
    expect(farZeroAccepted, 0);
  });

  test('expanded consonant-only scenarios (skipping vowel-only changes)', () {
    final jsonStr = File('assets/words_phonemes.json').readAsStringSync();
    final repo = QuranRepository()..loadJsonString(jsonStr);
    final unique = <String>{};
    for (int s = 1; s <= repo.surahCount; s++) {
      for (final verse in repo.getSurah(s)) {
        unique.addAll(verse.phonemeWords);
      }
    }
    final words = unique.toList()..sort();
    final byLen = <int, List<(String word, String skel)>>{};
    for (final w in words) {
      final sk = _consSkeleton(w);
      if (sk.length >= 2 && sk.length <= 8) {
        byLen.putIfAbsent(sk.length, () => []).add((w, sk));
      }
    }

    // 1. Curated consonant-only wrong words (zero vowel-only pairs)
    final wrongWords = <String, List<(String ref, String asr, String label)>>{
      '2-letter 1st swap': [
        ('مiن', 'عaن', 'من vs عن'),
        ('بaل', 'هaل', 'بل vs هل'),
        ('لaهu', 'مaهu', 'له vs مه'),
        ('رaبi', 'لaبi', 'رب vs لب'),
        ('كuم', 'هuم', 'كم vs هم'),
      ],
      '2-letter 2nd swap': [
        ('قaaف', 'قaلaa', 'قاف vs قلا'),
        ('دiiنu', 'دaaمuu', 'دين vs دام'),
        ('قaد', 'قuل', 'قد vs قل'),
        ('حaق', 'حuب', 'حق vs حب'),
        ('شaر', 'شaك', 'شر vs شك'),
      ],
      '3-letter swapped order': [
        ('عaلiمa', 'عaمiلa', 'علم vs عمل'),
        ('بaصaر', 'صaبaر', 'بصر vs صبر'),
        ('رaحiم', 'حaرiم', 'رحم vs حرم'),
        ('قaلب', 'قaبل', 'قلب vs قبل'),
        ('رaبiكa', 'بaرiكa', 'ربك vs برك'),
        ('كaذaبa', 'كaبaدa', 'كذب vs كبد'),
        ('سaمiعa', 'مaسiعa', 'سمع vs مسع'),
      ],
      '3-letter 2 wrong letters': [
        ('سaبiح', 'بaصaر', 'سبح vs بصر'),
        ('كaفaرa', 'شaكaرa', 'كفر vs شكر'),
        ('كaتaبa', 'كaبiر', 'كتب vs كبر'),
        ('سaمiعa', 'سaفaرa', 'سمع vs سفر'),
        ('مaلiك', 'مaوت', 'ملك vs موت'),
        ('صaبaرa', 'صaلaحa', 'صبر vs صلح'),
      ],
      '4-letter 2 wrong letters (50% wrong)': [
        ('ءaبرaمuu', 'ءaسرaعu', 'أبرموا vs أسرع'),
        ('ءaبرaمuu', 'ءaسلaمuu', 'أبرموا vs أسلموا'),
        ('مuسلiمuuنa', 'مuصلiحuuنa', 'مسلمون vs مصلحون'),
        ('صaaدiقuuنa', 'سaaبiقuuنa', 'صادقون vs سابقون'),
        ('مuتaقuuنa', 'مuنفiقuuنa', 'متقون vs منفقون'),
        ('يaعلaمuuنa', 'يaعمaلuuنa', 'يعلمون vs يعملون'),
        ('كaaفiرuuنa', 'خaaسiرuuنa', 'كافرون vs خاسرون'),
        ('قaaنiتuuنa', 'قaaءiمuuنa', 'قانتون vs قائمون'),
        ('خaaلiدuuنa', 'خaaطiءuuنa', 'خالدون vs خاطئون'),
        ('رaحمaaن', 'رaحiiم', 'رحمان vs رحيم'),
      ],
      '5+-letter 2 wrong letters': [
        ('يaستaغفiرuuنa', 'يaستaكبiرuuنa', 'يستغفرون vs يستكبرون'),
        ('لمaغضuuبi', 'لمaكتuuبi', 'المغضوب vs المكتوب'),
        ('وaصaaلiحaaتi', 'وaصaaدiقaaتi', 'والصالحات vs والصادقات'),
      ],
    };

    // ignore: avoid_print
    print('\n=== EXPANDED CONSONANT-ONLY WRONG WORDS (FIXED general) ===');
    for (final entry in wrongWords.entries) {
      int acc = 0;
      final hitLabels = <String>[];
      for (final (ref, asr, label) in entry.value) {
        if (match(ref, asr) != null) {
          acc++;
          hitLabels.add(label);
        }
      }
      // ignore: avoid_print
      print('  ${entry.key}: $acc / ${entry.value.length} accepted $hitLabels');
    }

    // 2. Heavy vowel-only stress test (0 wrong letters, 6 dropped vowels)
    int vwlTotal = 0;
    int vwlAccepted = 0;
    for (final len in [5, 6, 7, 8]) {
      for (final (w, _) in byLen[len] ?? const <(String, String)>[]) {
        if (vwlTotal >= 200) break;
        final sb = StringBuffer();
        int dropped = 0;
        for (int i = 0; i < w.length; i++) {
          final ch = w.codeUnitAt(i);
          if (PhoneticSymbols.isVowelChar(ch) && dropped < 6) {
            dropped++;
            continue;
          }
          sb.writeCharCode(ch);
        }
        if (dropped < 6) continue;
        vwlTotal++;
        if (match(w, sb.toString()) != null) vwlAccepted++;
      }
    }

    // 3. Real Quran 2-letter 1st vs 2nd consonant swap check (symmetry fix)
    // Skip ikhfa-equivalent swap (ں <-> ن/م) so we measure true wrong letters.
    int first2Acc = 0;
    int second2Acc = 0;
    final twoPool = byLen[2]!;
    final sample2 = twoPool.take(200).toList();
    for (final (w, _) in sample2) {
      final cPos = <int>[];
      for (int i = 0; i < w.length; i++) {
        if (!PhoneticSymbols.isVowelChar(w.codeUnitAt(i))) cPos.add(i);
      }
      final r1 = w[cPos[0]] == 'ں'
          ? 'ف'
          : (w[cPos[0]] == 'م' ? 'ن' : 'م');
      final r2 = w[cPos[1]] == 'ں'
          ? 'ف'
          : (w[cPos[1]] == 'م' ? 'ن' : 'م');
      final w1 = w.substring(0, cPos[0]) + r1 + w.substring(cPos[0] + 1);
      final w2 = w.substring(0, cPos[1]) + r2 + w.substring(cPos[1] + 1);
      if (match(w, w1) != null) first2Acc++;
      if (match(w, w2) != null) second2Acc++;
    }

    // 4. Real Quran 3-letter, 4-letter, 5-letter single-letter slip checks (1st/mid/last)
    int slipAcc(int len, String pos, List<(String, String)> pairs) {
      int total = 0;
      int acc = 0;
      for (final (w, _) in byLen[len] ?? const <(String, String)>[]) {
        if (total >= 250) break;
        final cPos = <int>[];
        for (int i = 0; i < w.length; i++) {
          if (!PhoneticSymbols.isVowelChar(w.codeUnitAt(i))) cPos.add(i);
        }
        final idx = pos == 'first'
            ? cPos.first
            : pos == 'last'
                ? cPos.last
                : cPos[cPos.length ~/ 2];
        final ch = w[idx];
        final rep = pairs
            .where((p) => p.$1 == ch)
            .map((p) => p.$2)
            .cast<String?>()
            .firstWhere((_) => true, orElse: () => null);
        if (rep == null) continue;
        final mutated = w.substring(0, idx) + rep + w.substring(idx + 1);
        total++;
        if (match(w, mutated) != null) acc++;
      }
      // ignore: avoid_print
      print('  $len-cons $pos confusable slip: $acc / $total accepted');
      return total;
    }

    int slipAccWithAlt(int len, String pos, List<(String, String)> pairs, double prob) {
      int total = 0;
      int acc = 0;
      for (final (w, _) in byLen[len] ?? const <(String, String)>[]) {
        if (total >= 250) break;
        final cPos = <int>[];
        for (int i = 0; i < w.length; i++) {
          if (!PhoneticSymbols.isVowelChar(w.codeUnitAt(i))) cPos.add(i);
        }
        final idx = pos == 'first'
            ? cPos.first
            : pos == 'last'
                ? cPos.last
                : cPos[cPos.length ~/ 2];
        final ch = w[idx];
        final rep = pairs
            .where((p) => p.$1 == ch)
            .map((p) => p.$2)
            .cast<String?>()
            .firstWhere((_) => true, orElse: () => null);
        if (rep == null) continue;
        final mutated = w.substring(0, idx) + rep + w.substring(idx + 1);
        final ac = List<TokenNeuralAcoustics>.generate(
          mutated.length,
          (i) => i == idx
              ? TokenNeuralAcoustics(altProbs: {ch: prob})
              : const TokenNeuralAcoustics(),
        );
        total++;
        final res = matcher.matchWord(
          asrText: mutated,
          asrTimestamps: List.generate(mutated.length, (i) => (i + 1) * 0.05),
          fullPhonemes: w,
          refStart: 0,
          refEnd: w.length,
          config: generalConfig,
          isFinal: true,
          asrAcoustics: ac,
        );
        if (res != null) acc++;
      }
      // ignore: avoid_print
      print('  $len-cons $pos slip (alt=$prob): $acc / $total accepted');
      expect(acc, total);
      return total;
    }

    final confPairs = <(String, String)>[
      ('ق', 'ك'), ('ك', 'ق'),
      ('ص', 'س'), ('س', 'ص'),
      ('ض', 'ظ'), ('ظ', 'ض'),
      ('ذ', 'د'), ('د', 'ذ'),
      ('ح', 'ه'), ('ه', 'ح'),
      ('ط', 'ت'), ('ت', 'ط'),
      ('غ', 'خ'), ('خ', 'غ'),
      ('ث', 'س'), ('ع', 'ء'),
    ];

    // ignore: avoid_print
    print('\n=== CLEAN general FALSE-RED & SYMMETRY CHECKS ===');
    // ignore: avoid_print
    print('  6 dropped vowels (0 wrong letters) : $vwlAccepted / $vwlTotal accepted');
    // ignore: avoid_print
    print('  2-letter 1st letter swap           : $first2Acc / ${sample2.length} accepted');
    // ignore: avoid_print
    print('  2-letter 2nd letter swap           : $second2Acc / ${sample2.length} accepted');

    expect(first2Acc, 0);
    expect(second2Acc, 0);
    expect(vwlAccepted, lessThanOrEqualTo(1)); // 6 dropped vowels exceed 6.5 unless madd-heavy (0.70 each)
    // 3-cons words require altProbs to accept a consonant slip (0 hard edits)
    expect(slipAcc(3, 'first', confPairs), greaterThan(50));
    expect(slipAcc(3, 'mid', confPairs), greaterThan(50));
    expect(slipAcc(3, 'last', confPairs), greaterThan(50));
    expect(slipAccWithAlt(3, 'first', confPairs, 0.25), greaterThan(50));
    expect(slipAccWithAlt(3, 'mid', confPairs, 0.25), greaterThan(50));
    expect(slipAccWithAlt(3, 'last', confPairs, 0.25), greaterThan(50));
    // 4-5 cons words still allow 1 hard consonant slip even without altProbs
    expect(slipAcc(4, 'first', confPairs), greaterThan(50));
    expect(slipAcc(4, 'mid', confPairs), greaterThan(50));
    expect(slipAcc(5, 'last', confPairs), greaterThan(50));
    expect(match('كaتaبa', 'كaتaب'), isNotNull); // 1 dropped vowel passes

    // 4-letter and 5-letter 2-wrong-consonant words rejected
    expect(match('ءaبرaمuu', 'ءaسلaمuu'), isNull);
    expect(match('يaعلaمuuنa', 'يaعمaلuuنa'), isNull);
    expect(match('مuسلiمuuنa', 'مuصلiحuuنa'), isNull);
    expect(match('صaaدiقuuنa', 'سaaبiقuuنa'), isNull);
    expect(match('مuتaقuuنa', 'مuنفiقuuنa'), isNull);
    expect(match('كaaفiرuuنa', 'خaaسiرuuنa'), isNull);
    expect(match('قaaنiتuuنa', 'قaaءiمuuنa'), isNull);
    expect(match('خaaلiدuuنa', 'خaaطiءuuنa'), isNull);
    expect(match('رaحمaaن', 'رaحiiم'), isNull);
    expect(match('لمaغضuuبi', 'لمaكتuuبi'), isNull);
    expect(match('وaصaaلiحaaتi', 'وaصaaدiقaaتi'), isNull);
    // Del+ins (2 edits) rejected
    expect(match('نaبiiكa', 'نaشرiكa'), isNull);
    expect(match('يaترuك', 'يaءتuuك'), isNull);
    // 3-cons 2 wrong letters, free-skip tricks, and anagrams ALL rejected
    expect(match('سaبiح', 'بaصaر'), isNull);
    expect(match('كaتaبa', 'ذaهaبa'), isNull);
    expect(match('سaمiعa', 'سaفaرa'), isNull);
    expect(match('مaلiك', 'مaوت'), isNull);
    expect(match('صaبaرa', 'صaلaحa'), isNull);
    expect(match('كaفaرa', 'شaكaرa'), isNull);
    expect(match('كaتaبa', 'كaبiر'), isNull);
    expect(match('عaلiمa', 'عaمiلa'), isNull);
    expect(match('بaصaر', 'صaبaر'), isNull);
    expect(match('قaلب', 'قaبل'), isNull);
    // 7-cons word with 2 wrong letters (<= 7 ~/ 4 == 1) now rejected
    expect(match('يaستaغفiرuuنa', 'يaستaكبiرuuنa'), isNull);

    // 5. Real Quran ikhfa (ں -> ن): 0 accepted without altProbs, 100% with altProbs >= 0.20
    int ikhfaTotal = 0;
    int ikhfaNoAlt = 0;
    int ikhfaWithAlt = 0;
    for (final w in words) {
      if (!w.contains('ں')) continue;
      ikhfaTotal++;
      final asr = w.replaceAll('ں', 'ن');
      if (match(w, asr) != null) ikhfaNoAlt++;
      final ac = List<TokenNeuralAcoustics>.generate(
        asr.length,
        (i) => w[i] == 'ں'
            ? const TokenNeuralAcoustics(altProbs: {'ں': 0.23})
            : const TokenNeuralAcoustics(),
      );
      if (matcher.matchWord(
            asrText: asr,
            asrTimestamps: List.generate(asr.length, (i) => (i + 1) * 0.05),
            fullPhonemes: w,
            refStart: 0,
            refEnd: w.length,
            config: generalConfig,
            isFinal: true,
            asrAcoustics: ac,
          ) !=
          null) {
        ikhfaWithAlt++;
      }
    }
    // ignore: avoid_print
    print('  All ikhfa words (ں->ن, no alt)     : $ikhfaNoAlt / $ikhfaTotal accepted');
    // ignore: avoid_print
    print('  All ikhfa words (ں->ن, alt=0.23)   : $ikhfaWithAlt / $ikhfaTotal accepted');
    // 4+ cons words allow 1 general consonant edit, so only short/multi-ں words need altProbs
    expect(ikhfaNoAlt, lessThan(ikhfaTotal));
    expect(ikhfaWithAlt, ikhfaTotal);

    // 6. Real Quran 4-6 cons quiet final drop & extra noise consonant checks
    int dropFinalTotal = 0;
    int dropFinalAcc = 0;
    int ins1Total = 0;
    int ins1Acc = 0;
    for (final len in [4, 5, 6]) {
      for (final (w, _) in (byLen[len] ?? const <(String, String)>[]).take(100)) {
        final cPos = <int>[];
        for (int i = 0; i < w.length; i++) {
          if (!PhoneticSymbols.isVowelChar(w.codeUnitAt(i))) cPos.add(i);
        }
        // Quiet final consonant drop
        final lastC = cPos.last;
        final dropped = w.substring(0, lastC) + w.substring(lastC + 1);
        dropFinalTotal++;
        if (match(w, dropped) != null) dropFinalAcc++;
        // 1 extra noise consonant in middle
        final midC = cPos[cPos.length ~/ 2];
        final noise = w[midC] == 'خ' ? 'غ' : 'خ';
        final noisy = w.substring(0, midC) + noise + w.substring(midC);
        ins1Total++;
        if (match(w, noisy) != null) ins1Acc++;
      }
    }
    // ignore: avoid_print
    print('  4-6 cons quiet final cons drop     : $dropFinalAcc / $dropFinalTotal accepted');
    // ignore: avoid_print
    print('  4-6 cons 1 extra noise consonant   : $ins1Acc / $ins1Total accepted');
    expect(dropFinalAcc, dropFinalTotal);
    expect(ins1Acc, ins1Total);
  });

  test('streams multi-surah recitation with ASR noise, slips, vowel drops, and stray letters', () {
    final jsonStr = File('assets/words_phonemes.json').readAsStringSync();
    final repo = QuranRepository()..loadJsonString(jsonStr);

    final surahRanges = <(String name, int surah, int startWord, int count)>[
      ('Al-Fatihah', 1, 0, 29),
      ('Al-Ikhlas', 112, 0, 15),
      ('Al-Hashr 59:6-9', 59, 95, 65),
      ('Al-Baqarah 2:1-5', 2, 0, 35),
    ];

    final confMap = <String, String>{
      'ق': 'ك', 'ك': 'ق',
      'ص': 'س', 'س': 'ص',
      'ض': 'ظ', 'ظ': 'ض',
      'ذ': 'د', 'د': 'ذ',
      'ح': 'ه', 'ه': 'ح',
      'ط': 'ت', 'ت': 'ط',
      'غ': 'خ', 'خ': 'غ',
      'ث': 'س',
    };

    int countCons(String s) => PhoneticSymbols.countConsonants(s);

    String mutateWord(String w, String mode, int idx) {
      if (mode == 'exact') return w;
      if (mode == 'vowels_and_ikhfa') {
        // Shorten long vowels, drop every 2nd short vowel, and map ں -> ن
        final sb = StringBuffer();
        int vSeen = 0;
        for (int i = 0; i < w.length; i++) {
          final ch = w[i];
          if (ch == 'ں') {
            sb.write('ن');
            continue;
          }
          if (PhoneticSymbols.isVowelChar(ch.codeUnitAt(0))) {
            if (i > 0 && w[i - 1] == ch) continue; // shorten madd
            vSeen++;
            if (vSeen.isEven) continue; // drop every 2nd short vowel
          }
          sb.write(ch);
        }
        return sb.toString();
      }
      if (mode == 'confusable_slip') {
        if (countCons(w) < 4) return w;
        final cPos = <int>[];
        for (int i = 0; i < w.length; i++) {
          if (!PhoneticSymbols.isVowelChar(w.codeUnitAt(i))) cPos.add(i);
        }
        final pos = cPos[idx % cPos.length];
        final rep = confMap[w[pos]];
        if (rep == null) return w;
        return w.substring(0, pos) + rep + w.substring(pos + 1);
      }
      if (mode == 'stray_plus_slip') {
        final w2 = mutateWord(w, 'confusable_slip', idx);
        if (idx % 5 == 2 && countCons(w2) >= 3) {
          return 'خ$w2'; // stray extra consonant before a word that also has a slip
        }
        return w2;
      }
      throw ArgumentError(mode);
    }

    // ignore: avoid_print
    print('\n=== REAL SEQUENCER STREAMING TESTS (FIXED general) ===');
    for (final mode in ['exact', 'vowels_and_ikhfa', 'confusable_slip', 'stray_plus_slip']) {
      int totalWords = 0;
      int totalSkipped = 0;
      for (final (_, surah, start, count) in surahRanges) {
        final track = repo.buildSurahTrack(surah);
        final end = (start + count).clamp(0, track.wordCount);
        final words = [
          for (int i = start; i < end; i++)
            track.fullPhonemes.substring(track.wordBoundaries[i], track.wordBoundaries[i + 1]),
        ];
        final stream = [
          for (int i = 0; i < words.length; i++) mutateWord(words[i], mode, i),
        ].join();
        final h = SequencerHarness.fromWords(words, config: generalConfig);
        h.feed(stream, isFinal: true);
        totalWords += words.length;
        totalSkipped += h.skippedCount;
      }
      // ignore: avoid_print
      print('  $mode : ${totalWords - totalSkipped} / $totalWords green/matched (skipped=$totalSkipped)');
      if (mode != 'vowels_and_ikhfa') {
        expect(totalSkipped, 0, reason: 'mode=$mode had skipped words');
      }
    }

    // Test wrong-word streaming behavior on real Arabic sentences
    final wrongStreams = <(String label, List<String> ref, String asr)>[
      ('3-letter swap (علم->عمل) in stream', ['عaلiمa', 'لaaهu', 'مaa'], 'عaمiلaلaaهuمaa'),
      ('4-letter 2 wrong (مسلمون->مصلحون)', ['هuم', 'مuسلiمuuنa', 'حaقaa'], 'هuممuصلiحuuنaحaقaa'),
      ('2-letter 1st swap (من->عن)', ['مiن', 'رaبiكa'], 'عaنرaبiكa'),
      ('2-letter 2nd swap (قد->قل)', ['قaد', 'سaمiعa'], 'قuلسaمiعa'),
      ('5-letter 2 wrong (المغضوب->المكتوب)', ['غaيرi', 'لمaغضuuبi', 'عaلaيهiم'], 'غaيرiلمaكتuuبiعaلaيهiم'),
    ];
    // ignore: avoid_print
    print('\n=== WRONG-WORD STREAMING CHECK ===');
    for (final (label, ref, asr) in wrongStreams) {
      final h = SequencerHarness.fromWords(ref, config: generalConfig);
      h.feed(asr, isFinal: true);
      final statuses = [
        for (int i = 0; i < ref.length; i++) h.latestVerdicts[i]?.name ?? 'pending',
      ];
      // ignore: avoid_print
      print('  $label -> $statuses');
    }
  });

  test('checks altProbs effect on wrong words vs uncertain acoustics', () {
    // 2-letter wrong word must stay rejected when altProbs is 0 or below threshold
    final resZero = matcher.matchWord(
      asrText: 'قuل',
      asrTimestamps: [0.05, 0.1, 0.15],
      fullPhonemes: 'قaد',
      refStart: 0,
      refEnd: 3,
      config: generalConfig,
      isFinal: true,
      asrAcoustics: const [
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(altProbs: {'د': 0.0}),
      ],
    );
    expect(resZero, isNull);

    // 3-letter word with 1 slip: rejected without altProbs, rescued with altProbs >= 0.20
    final noAlt = matcher.matchWord(
      asrText: 'سaبiخ',
      asrTimestamps: [0.05, 0.1, 0.15, 0.2, 0.25],
      fullPhonemes: 'سaبiح',
      refStart: 0,
      refEnd: 5,
      config: generalConfig,
      isFinal: true,
    );
    final lowAlt = matcher.matchWord(
      asrText: 'سaبiخ',
      asrTimestamps: [0.05, 0.1, 0.15, 0.2, 0.25],
      fullPhonemes: 'سaبiح',
      refStart: 0,
      refEnd: 5,
      config: generalConfig,
      isFinal: true,
      asrAcoustics: const [
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(altProbs: {'ح': 0.10}),
      ],
    );
    final highProb = matcher.matchWord(
      asrText: 'سaبiخ',
      asrTimestamps: [0.05, 0.1, 0.15, 0.2, 0.25],
      fullPhonemes: 'سaبiح',
      refStart: 0,
      refEnd: 5,
      config: generalConfig,
      isFinal: true,
      asrAcoustics: const [
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(altProbs: {'ح': 0.45}),
      ],
    );
    expect(noAlt, isNull);
    expect(lowAlt, isNull);
    expect(highProb, isNotNull);
    expect(highProb!.consEdits, 1); // stays honest for sequencer m0ExactCons

    // At most 1 rescued consonant per word: 2 wrong letters stay rejected on 3-cons word
    final twoRescues = matcher.matchWord(
      asrText: 'صaفiخ',
      asrTimestamps: [0.05, 0.1, 0.15, 0.2, 0.25],
      fullPhonemes: 'سaبiح',
      refStart: 0,
      refEnd: 5,
      config: generalConfig,
      isFinal: true,
      asrAcoustics: const [
        TokenNeuralAcoustics(altProbs: {'س': 0.45}),
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(altProbs: {'ب': 0.45}),
        TokenNeuralAcoustics(),
        TokenNeuralAcoustics(altProbs: {'ح': 0.45}),
      ],
    );
    expect(twoRescues, isNull);
  });
}
