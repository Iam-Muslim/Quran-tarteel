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

    // Sanity assertions matching actual general-mode behavior
    expect(match('فaمaa', 'وaلa'), isNull);
    expect(match('فaمaa', 'وaلaa'), isNull);
    expect(match('سaبiح', 'بaصaر'), isNull);
    expect(match('مiن', 'عaن'), isNull); // tie favors free-skip + delete, rejected
    expect(match('قaaف', 'قaلaa'), isNotNull); // 2nd-cons swap on 2-cons word passes!
    expect(match('ءaجرiں', 'ءaربaعu'), isNotNull); // 4-cons word with 2 wrong cons passes!
    expect(match('مuسلiمuuن', 'مuسلiمiiن'), isNotNull);
    expect(match('وaيaںصuرuuنa', 'وaيaنتuرuuن'), isNotNull);
    expect(match('ءuلaaءiكa', 'ءuuلaaءiكa'), isNotNull);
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
    for (final ws in bySkeleton.values) {
      if (ws.length < 2) continue;
      for (int i = 0; i < ws.length; i++) {
        for (int j = 0; j < ws.length; j++) {
          if (i == j) continue;
          sameSkelTotal++;
          if (match(ws[i], ws[j]) != null) sameSkelAccepted++;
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
    print('Same consonants, diff vowels : $sameSkelAccepted / $sameSkelTotal (${(100 * sameSkelAccepted / sameSkelTotal).toStringAsFixed(1)}%)');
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
}
