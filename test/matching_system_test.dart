// Real-scenario regression suite for the matching system.
//
// Every scenario is built from the shipped Quran reference
// (`assets/words_phonemes.json`), not from hand-written phoneme strings:
//   • exact recitation of real words,
//   • benign fast-recitation variants (dropped final vowel, shortened Madd,
//     dropped medial vowel),
//   • cross-word false-positive checks,
//   • acoustic vs non-acoustic consonant slips,
//   • end-to-end sequencer runs over a full real Surah.
//
// The suite pins both directions of the contract: no false GREEN (a clearly
// different word must never commit) and no false RED (a correctly recited word
// must commit).

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';
import 'package:quran_tarteel/src/dictation/sequencer.dart';
import 'package:quran_tarteel/src/dictation/word_matcher.dart';
import 'package:quran_tarteel/src/dictation/worker.dart';

int _lev(String a, String b) {
  final prev = List<int>.generate(b.length + 1, (j) => j);
  final cur = List<int>.filled(b.length + 1, 0);
  for (int i = 1; i <= a.length; i++) {
    cur[0] = i;
    for (int j = 1; j <= b.length; j++) {
      final int cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      cur[j] = min(min(cur[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost);
    }
    prev.setAll(0, cur);
  }
  return prev[b.length];
}

bool _isShortVowel(String s, int i) =>
    PhoneticSymbols.isVowelChar(s.codeUnitAt(i)) &&
    !PhoneticSymbols.isMaddLongVowel(s, i);

String _dropFinalShortVowel(String p) => p.isNotEmpty && _isShortVowel(p, p.length - 1)
    ? p.substring(0, p.length - 1)
    : p;

String _shortenMadd(String p) {
  for (int i = 1; i < p.length; i++) {
    if (p.codeUnitAt(i) == p.codeUnitAt(i - 1) &&
        PhoneticSymbols.isVowelChar(p.codeUnitAt(i))) {
      return p.substring(0, i) + p.substring(i + 1);
    }
  }
  return p;
}

String _dropMedialShortVowel(String p) {
  for (int i = 1; i < p.length - 1; i++) {
    if (_isShortVowel(p, i)) return p.substring(0, i) + p.substring(i + 1);
  }
  return p;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late QuranRepository repo;
  final matcher = QuranDictationMatcher();
  final easy = TrackerConfig.easy();
  final normal = TrackerConfig.normal();
  final hard = TrackerConfig.strict();

  setUpAll(() async {
    repo = await QuranRepository.loadBundled();
  });

  WordMatchResult? match(
    String ref,
    String asr,
    TrackerConfig config, {
    List<TokenNeuralAcoustics>? acoustics,
  }) =>
      matcher.matchWord(
        asrText: asr,
        asrTimestamps: List<double>.filled(asr.length, 0.1),
        fullPhonemes: ref,
        refStart: 0,
        refEnd: ref.length,
        config: config,
        asrAcoustics: acoustics,
      );

  /// A deterministic sample of real words spread over short and long Surahs.
  List<ContinuousQuranWord> sampleWords() {
    final words = <ContinuousQuranWord>[];
    for (final surah in [1, 2, 3, 36, 55, 112, 114]) {
      final list = repo.getSurahWords(surah);
      final step = max(1, list.length ~/ 60);
      for (int i = 0; i < list.length; i += step) {
        words.add(list[i]);
      }
    }
    return words;
  }

  group('Real reference data', () {
    test('every sampled real word matches its own recitation in all modes', () {
      final words = sampleWords();
      expect(words.length, greaterThan(250));
      for (final w in words) {
        final p = w.phoneme;
        expect(match(p, p, easy), isNotNull,
            reason: 'easy identity failed for "$p"');
        expect(match(p, p, normal), isNotNull,
            reason: 'normal identity failed for "$p"');
        expect(match(p, p, hard), isNotNull,
            reason: 'hard identity failed for "$p"');
      }
    });

    test('benign fast-recitation variants stay green in easy mode', () {
      final words = sampleWords();
      var checked = 0;
      for (final w in words) {
        final p = w.phoneme;
        for (final variant in [
          _dropFinalShortVowel(p),
          _shortenMadd(p),
          _dropMedialShortVowel(p),
        ]) {
          if (variant == p) continue;
          checked++;
          expect(match(p, variant, easy), isNotNull,
              reason: 'fast variant "$variant" rejected for "$p"');
        }
      }
      expect(checked, greaterThan(400));
    });
  });

  group('No false green', () {
    test('clearly different real words are not accepted as one another', () {
      final words = sampleWords();
      var pairs = 0;
      var falseGreens = 0;
      for (int i = 0; i < words.length; i++) {
        for (int k = i + 1; k < words.length; k++) {
          final a = words[i].phoneme;
          final b = words[k].phoneme;
          if (a == b) continue;
          final int d = _lev(a, b);
          if (d < 3 || d / max(a.length, b.length) < 0.5) continue;
          pairs++;
          if (match(a, b, easy) != null) falseGreens++;
          if (pairs >= 400) break;
        }
        if (pairs >= 400) break;
      }
      expect(pairs, greaterThan(300));
      // Measured 1/400 on the shipped reference; keep a small budget so a
      // regression that starts accepting unrelated words fails loudly.
      expect(falseGreens / pairs, lessThanOrEqualTo(0.02),
          reason: '$falseGreens/$pairs cross-word false greens');
    });

    test('consonant slip without acoustic evidence is rejected', () {
      final words = sampleWords().take(200);
      var checked = 0;
      for (final w in words) {
        final p = w.phoneme;
        int idx = -1;
        for (int i = 0; i < p.length; i++) {
          if (!PhoneticSymbols.isVowelChar(p.codeUnitAt(i))) {
            idx = i;
            break;
          }
        }
        if (idx < 0) continue;
        final wrong = p.substring(0, idx) +
            (p.codeUnitAt(idx) == 0x0628 ? 'ت' : 'ب') +
            p.substring(idx + 1);
        checked++;
        expect(match(p, wrong, easy), isNull,
            reason: 'silent consonant slip "$wrong" accepted for "$p"');
      }
      expect(checked, greaterThan(150));
    });

    test('high-confidence slip without alt probability is still rejected', () {
      const ref = 'بiس';
      final asr = 'تiس';
      final acoustics = List<TokenNeuralAcoustics>.filled(
        asr.length,
        const TokenNeuralAcoustics(confScore: 0.9),
      );
      expect(match(ref, asr, easy, acoustics: acoustics), isNull);
    });
  });

  group('No false red', () {
    test('low-confidence consonant slip is excused as acoustic noise', () {
      final words = sampleWords().take(200);
      var checked = 0;
      for (final w in words) {
        final p = w.phoneme;
        int idx = -1;
        for (int i = 0; i < p.length; i++) {
          if (!PhoneticSymbols.isVowelChar(p.codeUnitAt(i))) {
            idx = i;
            break;
          }
        }
        if (idx < 0) continue;
        // A single-consonant word has no redundant evidence: a substituted
        // consonant consumes the whole word, so it deliberately stays
        // uncommitted rather than risking a false green.
        final int consonants = p.codeUnits
            .where((c) => !PhoneticSymbols.isVowelChar(c))
            .length;
        if (consonants < 2) continue;
        final wrong = p.substring(0, idx) +
            (p.codeUnitAt(idx) == 0x0628 ? 'ت' : 'ب') +
            p.substring(idx + 1);
        final acoustics = List<TokenNeuralAcoustics>.generate(
          wrong.length,
          (i) => i == idx
              ? const TokenNeuralAcoustics(confScore: 0.3)
              : const TokenNeuralAcoustics(confScore: 0.9),
        );
        checked++;
        expect(match(p, wrong, easy, acoustics: acoustics), isNotNull,
            reason: 'low-confidence slip "$wrong" rejected for "$p"');
      }
      expect(checked, greaterThan(150));
    });

    test('model alt probability for the reference phoneme is honored', () {
      // General acoustic path: for unrelated consonants, the model's top-K
      // altProbs rescue the slip whereas without acoustics it is rejected.
      const ref = 'مaلiكi';
      const asr = 'مaبiكi';
      final acoustics = List<TokenNeuralAcoustics>.filled(
        asr.length,
        const TokenNeuralAcoustics(altProbs: {0x0644: 0.6}),
      );
      expect(match(ref, asr, easy), isNull);
      expect(match(ref, asr, easy, acoustics: acoustics), isNotNull);
    });

    test('confident near-sound swaps require neural acoustic support or f forms', () {
      // Without neural altProbs or low confidence, confident near-sound swaps
      // must be rejected rather than silently excused by a hardcoded table.
      expect(match('صiرaaطa', 'سiرaaطa', normal), isNull);
      expect(match('مuستaقiiم', 'مuستaكiiم', normal), isNull);
      expect(match('ءuںزiلa', 'ءuنزiلa', normal), isNull);

      // When the neural model shows acoustic probability for the reference
      // consonant or low confidence on that token, it commits cleanly.
      final softMakhraj = List<TokenNeuralAcoustics>.generate(
        'سiرaaطa'.length,
        (i) => i == 0
            ? const TokenNeuralAcoustics(altProbs: {0x0635: 0.25}, confScore: 0.6)
            : const TokenNeuralAcoustics(confScore: 0.9),
      );
      expect(
        match('صiرaaطa', 'سiرaaطa', normal, acoustics: softMakhraj),
        isNotNull,
      );

      final softNasal = List<TokenNeuralAcoustics>.generate(
        'ءuنزiلa'.length,
        (i) => i == 2
            ? const TokenNeuralAcoustics(altProbs: {0x06BA: 0.30}, confScore: 0.6)
            : const TokenNeuralAcoustics(confScore: 0.9),
      );
      expect(
        match('ءuںزiلa', 'ءuنزiلa', normal, acoustics: softNasal),
        isNotNull,
      );
    });

    test('fast multi-Madd drops and 3-consonant fast drops commit in normal mode', () {
      // 2 full Madd drops on a 4-consonant word previously exceeded maxVowelEdits=3.
      expect(match('لعaaلaمiiن', 'لعلaمن', normal), isNotNull);
      // 3-consonant word tolerates a single fast consonant or short-vowel slip in normal.
      expect(match('رaحiiم', 'رaحii', normal), isNull); // held at chunk end when !isFinal
      final nonFinalWithNext = matcher.matchWord(
        asrText: 'رaحiiنaص',
        asrTimestamps: List<double>.filled('رaحiiنaص'.length, 0.1),
        fullPhonemes: 'رaحiiم',
        refStart: 0,
        refEnd: 'رaحiiم'.length,
        config: normal,
        isFinal: false,
      );
      expect(nonFinalWithNext, isNotNull);
      expect(match('مaلiكi', 'مiلiكi', normal), isNotNull);
    });

    test('VariantWordMatcher matches hamzat-wasl prefix form from matchStart 0', () {
      final res = VariantWordMatcher.matchWithForms(
        matcher: matcher,
        fullPhonemes: 'لaaهi',
        surahCharRuleClasses: null,
        surahWordForms: const [
          ['ءaلaaهi', 'ءaلaaه'],
        ],
        config: normal,
        isTajweed: false,
        wordIndex: 0,
        asrText: 'ءaلaaهi',
        asrTimestamps: List<double>.filled('ءaلaaهi'.length, 0.1),
        asrAcoustics: const [],
        refStart: 0,
        refEnd: 'لaaهi'.length,
      );
      expect(res, isNotNull);
      expect(res!.result.matchStart, 0);
      expect(res.result.tokensConsumed, 'ءaلaaهi'.length);
      expect(res.variantForm, 'ءaلaaهi');
    });

    test('consonant token swap on 3+ consonant word commits in easy mode', () {
      expect(match('مaلiكi', 'مaكiلi', easy), isNotNull);
      expect(match('بiسمi', 'بiمسi', easy), isNotNull);
    });

    test('single short-vowel confusion commits on 3+ consonant words in easy mode', () {
      expect(match('مaلiكi', 'مiلiكi', easy), isNotNull);
      // 2-consonant words still guard short-vowel identity.
      expect(match('مiن', 'مaن', easy), isNull);
    });

    test('low-confidence slip on last consonant of 2-consonant word commits', () {
      const ref = 'لaaهi';
      const asr = 'لaaفi';
      final acoustics = const [
        TokenNeuralAcoustics(confScore: 0.9),
        TokenNeuralAcoustics(confScore: 0.9),
        TokenNeuralAcoustics(confScore: 0.9),
        TokenNeuralAcoustics(confScore: 0.3),
        TokenNeuralAcoustics(confScore: 0.9),
      ];
      final res = match(ref, asr, easy, acoustics: acoustics);
      expect(res, isNotNull);
      expect(res!.tokensConsumed, asr.length);
    });

    test('terminal consonant drop commits on final segment in easy mode', () {
      final res = matcher.matchWord(
        asrText: 'رaحii',
        asrTimestamps: const [0.1, 0.2, 0.3, 0.4, 0.5],
        fullPhonemes: 'رaحiiم',
        refStart: 0,
        refEnd: 'رaحiiم'.length,
        config: easy,
        isFinal: true,
      );
      expect(res, isNotNull);
    });
  });

  group('Sequencer over real Surah 1', () {
    Future<List<WordMatchedEvent>> runSurah1(
      String asr, {
      required int expectedWords,
    }) async {
      final scorer = QuranScorer(
        repository: repo,
        config: TrackerConfig.easy(),
        isTajweed: false,
      );
      final events = <WordMatchedEvent>[];
      final sub = scorer.onWordEvaluated.listen(events.add);
      await scorer.initialize();
      scorer.setTargetSurah(1);
      scorer.feedTranscript(
        TranscriptionResult(
          text: asr,
          isFinal: true,
          tokens: asr.split(''),
          timestamps:
              List<double>.generate(asr.length, (i) => (i + 1) * 0.1),
        ),
      );
      final DateTime deadline =
          DateTime.now().add(const Duration(seconds: 15));
      while (events.length < expectedWords &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await sub.cancel();
      scorer.dispose();
      return events;
    }

    test('exact recitation: every word green, no red', () async {
      final words = repo.getSurahWords(1).map((w) => w.phoneme).toList();
      final events = await runSurah1(words.join(), expectedWords: words.length);
      final skipped = events
          .where((e) => e.verdict == WordEvaluationVerdict.skipped)
          .toList();
      expect(skipped, isEmpty);
      expect(events.length, words.length);
      expect(events.map((e) => e.wordId).toSet().length, words.length);
      for (final e in events) {
        expect(e.verdict, WordEvaluationVerdict.correct);
      }
    });

    test('fast recitation: every word green, no red', () async {
      final words = repo.getSurahWords(1).map((w) => w.phoneme).toList();
      final events = await runSurah1(
        words.map(_dropFinalShortVowel).join(),
        expectedWords: words.length,
      );
      expect(
        events.where((e) => e.verdict == WordEvaluationVerdict.skipped),
        isEmpty,
      );
      expect(events.length, words.length);
    });

    test('one omitted word turns exactly that word red', () async {
      final words = repo.getSurahWords(1).map((w) => w.phoneme).toList();
      const omitted = 4;
      final recited = [...words]..removeAt(omitted);
      final events = await runSurah1(
        recited.join(),
        expectedWords: recited.length,
      );
      final skipped = events
          .where((e) => e.verdict == WordEvaluationVerdict.skipped)
          .map((e) => e.wordId)
          .toList();
      expect(skipped, [omitted]);
      expect(
        events
            .where((e) =>
                e.verdict != WordEvaluationVerdict.skipped &&
                e.wordId != omitted)
            .length,
        words.length - 1,
      );
    });

    test('omitting a repeated word (1:7 عليهم) does not steal downstream match',
        () async {
      final surah1 = repo.getSurahWords(1);
      final targetOmitted = surah1.indexWhere(
        (w) => w.ayah == 7 && w.wordInAyah == 3,
      );
      expect(targetOmitted, greaterThan(0));

      final words = surah1.map((w) => w.phoneme).toList();
      final recited = [...words]..removeAt(targetOmitted);
      final events = await runSurah1(
        recited.join(),
        expectedWords: recited.length,
      );
      final skipped = events
          .where((e) => e.verdict == WordEvaluationVerdict.skipped)
          .map((e) => e.wordId)
          .toList();
      expect(skipped, [targetOmitted]);
    });
  });

  group('Direct matcher & streaming safeguards', () {
    final matcher = QuranDictationMatcher();
    final normal = TrackerConfig.normal();
    final easy = TrackerConfig.easy();

    test('consonant swaps at start, middle, and end work without edge-delete',
        () {
      // First 2 consonants swapped (previously tripped deletedFirstCons)
      expect(
        matcher.matchWord(
          asrText: 'لaمiكi',
          asrTimestamps: const [0.1, 0.2, 0.3, 0.4, 0.5, 0.6],
          fullPhonemes: 'مaلiكi',
          refStart: 0,
          refEnd: 'مaلiكi'.length,
          config: normal,
        ),
        isNotNull,
      );
      expect(
        matcher.matchWord(
          asrText: 'سiبمi',
          asrTimestamps: const [0.1, 0.2, 0.3, 0.4, 0.5],
          fullPhonemes: 'بiسمi',
          refStart: 0,
          refEnd: 'بiسمi'.length,
          config: normal,
        ),
        isNotNull,
      );
      // Last 2 consonants swapped at live chunk end without trailing vowel
      expect(
        matcher.matchWord(
          asrText: 'مaكiل',
          asrTimestamps: const [0.1, 0.2, 0.3, 0.4, 0.5],
          fullPhonemes: 'مaلiكi',
          refStart: 0,
          refEnd: 'مaلiكi'.length,
          config: normal,
          isFinal: false,
        ),
        isNotNull,
      );
      // Swap with dropped intervening vowel
      expect(
        matcher.matchWord(
          asrText: 'مaكلi',
          asrTimestamps: const [0.1, 0.2, 0.3, 0.4, 0.5],
          fullPhonemes: 'مaلiكi',
          refStart: 0,
          refEnd: 'مaلiكi'.length,
          config: easy,
        ),
        isNotNull,
      );
    });

    test('4-consonant silent substitution cannot sneak through delete+insert',
        () {
      expect(
        matcher.matchWord(
          asrText: 'رaحفaaنi',
          asrTimestamps: const [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8],
          fullPhonemes: 'رaحمaaنi',
          refStart: 0,
          refEnd: 'رaحمaaنi'.length,
          config: easy,
        ),
        isNull,
      );
    });

    test('conflicting trailing short vowel is consumed cleanly, Madd noise tolerated',
        () {
      final subRes = matcher.matchWord(
        asrText: 'عaبaدu',
        asrTimestamps: const [0.1, 0.2, 0.3, 0.4, 0.5, 0.6],
        fullPhonemes: 'عaبaدa',
        refStart: 0,
        refEnd: 'عaبaدa'.length,
        config: easy,
      );
      expect(subRes, isNotNull);
      expect(subRes!.tokensConsumed, 'عaبaدu'.length);
      expect(subRes.cleanAsr, 'عaبaدu');

      final maddWithTrailingNoise = matcher.matchWord(
        asrText: 'قaaلaai',
        asrTimestamps: const [0.1, 0.2, 0.3, 0.4, 0.5, 0.6],
        fullPhonemes: 'قaaلaa',
        refStart: 0,
        refEnd: 'قaaلaa'.length,
        config: normal,
      );
      expect(maddWithTrailingNoise, isNotNull);
      expect(maddWithTrailingNoise!.tokensConsumed, 'قaaلaa'.length);
    });

    test('same-segment transcript shrink below trim offset does not rewind', () {
      final events = <IsolateEvent>[];
      final seq = DictationSequencer(events.add);
      final surah1 = repo.getSurahWords(1);
      final fullPh = surah1.map((w) => w.phoneme).join();
      final boundaries = <int>[0];
      for (final w in surah1) {
        boundaries.add(boundaries.last + w.phoneme.length);
      }
      seq.setSurahReference(
        SetSurahReferenceCommand(
          fullPhonemes: fullPh,
          boundaries: boundaries,
          surahNumber: 1,
          ayahs: surah1.map((w) => w.ayah).toList(),
          wordsInAyah: surah1.map((w) => w.wordInAyah).toList(),
        ),
      );

      // Feed enough words (>40 chars) to trigger sliding window trim at offset ~25+
      final prefix = surah1.take(9).map((w) => w.phoneme).join();
      seq.syncStream(
        SyncStreamCommand(
          asrText: prefix,
          timestamps: List<double>.generate(prefix.length, (i) => 0.05 * (i + 1)),
          isNewSegment: true,
          segmentId: 1,
          baseCharOffset: 0,
        ),
      );
      final cursorAfterTrim = seq.targetWordCursor;
      final trimmed = events.whereType<BufferTrimmedEvent>().toList();
      expect(trimmed, isNotEmpty);

      // Simulate CTC revision shrinking below trimmed offset on the SAME segment.
      final shrunk = prefix.substring(0, trimmed.last.trimmedCharOffset - 2);
      seq.syncStream(
        SyncStreamCommand(
          asrText: shrunk,
          timestamps: List<double>.generate(shrunk.length, (i) => 0.05 * (i + 1)),
          isNewSegment: false,
          segmentId: 1,
          baseCharOffset: 0,
        ),
      );
      expect(seq.targetWordCursor, cursorAfterTrim);
    });

    test('zero-copy asrOffset matching matches sliced input identically', () {
      const prefix = 'بiسمiلaaهi';
      const tail = 'اaلرaحممaaنi';
      const combined = '$prefix$tail';
      final tsAll = List<double>.generate(combined.length, (i) => 0.1 * (i + 1));

      final sliced = matcher.matchWord(
        asrText: tail,
        asrTimestamps: tsAll.sublist(prefix.length),
        fullPhonemes: 'رaحمaaنi',
        refStart: 0,
        refEnd: 'رaحمaaنi'.length,
        config: normal,
        isTajweed: false,
      );
      final zeroCopy = matcher.matchWord(
        asrText: combined,
        asrTimestamps: tsAll,
        asrOffset: prefix.length,
        fullPhonemes: 'رaحمaaنi',
        refStart: 0,
        refEnd: 'رaحمaaنi'.length,
        config: normal,
        isTajweed: false,
      );

      expect(zeroCopy, isNotNull);
      expect(sliced, isNotNull);
      expect(zeroCopy!.tokensConsumed, sliced!.tokensConsumed);
      expect(zeroCopy.matchStart, sliced.matchStart);
      expect(zeroCopy.cleanAsr, sliced.cleanAsr);
      expect(zeroCopy.timestamps, sliced.timestamps);
      expect(zeroCopy.pathCost, closeTo(sliced.pathCost, 1e-9));
      expect(zeroCopy.trace, isEmpty);
    });
  });
}
