import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';
import 'package:quran_tarteel/src/dictation/sequencer.dart';
import 'package:quran_tarteel/src/dictation/worker.dart';

/// Loads the real bundled `assets/words_phonemes.json` used in production.
QuranRepository _loadRealRepository() {
  final file = File('assets/words_phonemes.json');
  expect(
    file.existsSync(),
    isTrue,
    reason: 'Expected bundled assets/words_phonemes.json in repo root',
  );
  return QuranRepository.fromJsonString(file.readAsStringSync());
}

/// Converts a phoneme string into per-character CTC-style token lists,
/// optionally injecting `'|'` / `'<blank>'` control tokens and acoustic metadata.
TranscriptionResult _makeResult(
  String phonemes, {
  int streamEpoch = 0,
  bool isFinal = false,
  List<TokenNeuralAcoustics>? acoustics,
  bool injectControlTokens = false,
  double stepSec = 0.06,
}) {
  final tokens = <String>[];
  final timestamps = <double>[];
  final neural = <TokenNeuralAcoustics>[];
  double t = 0.1;

  for (int i = 0; i < phonemes.length; i++) {
    if (injectControlTokens && i > 0 && i % 5 == 0) {
      tokens.add('<blank>');
      timestamps.add(t);
      neural.add(const TokenNeuralAcoustics());
      t += 0.02;
    }
    if (injectControlTokens && i > 0 && i % 9 == 0) {
      tokens.add('|');
      timestamps.add(t);
      neural.add(const TokenNeuralAcoustics());
      t += 0.02;
    }
    tokens.add(phonemes[i]);
    timestamps.add(t);
    neural.add(
      acoustics != null && i < acoustics.length
          ? acoustics[i]
          : const TokenNeuralAcoustics(),
    );
    t += stepSec;
  }

  return TranscriptionResult(
    text: phonemes,
    tokens: tokens,
    timestamps: timestamps,
    isFinal: isFinal,
    streamEpoch: streamEpoch,
    neuralAcoustics: neural,
    audioElapsedSeconds: t,
  );
}

/// Streams a real phoneme sequence incrementally through [QuranScorer] (real isolate)
/// in realistic partial chunks before an optional final chunk, mimicking live mic ASR.
Future<List<WordMatchedEvent>> _streamRealScorer({
  required QuranScorer scorer,
  required String fullUtterance,
  int chunkSize = 3,
  List<TokenNeuralAcoustics>? acoustics,
  bool injectControlTokens = true,
  bool sendFinal = true,
}) async {
  final events = <WordMatchedEvent>[];
  final sub = scorer.onWordEvaluated.listen(events.add);
  try {
    for (int len = chunkSize; len < fullUtterance.length; len += chunkSize) {
      final prefix = fullUtterance.substring(0, len);
      final prefixAcoustics =
          acoustics?.sublist(0, len.clamp(0, acoustics.length));
      scorer.feedTranscript(
        _makeResult(
          prefix,
          acoustics: prefixAcoustics,
          injectControlTokens: injectControlTokens,
          isFinal: false,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    scorer.feedTranscript(
      _makeResult(
        fullUtterance,
        acoustics: acoustics,
        injectControlTokens: injectControlTokens,
        isFinal: sendFinal,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    return List<WordMatchedEvent>.of(events);
  } finally {
    await sub.cancel();
  }
}

/// Feeds a single-pass utterance into [DictationSequencer] directly (with real Surah data).
List<WordMatchedEvent> _runSequencerWithSurah({
  required QuranRepository repo,
  required int surahNumber,
  required String utterance,
  int startGlobalWord = 0,
  List<TokenNeuralAcoustics>? acoustics,
  TrackerConfig config = const TrackerConfig(),
  bool isTajweed = false,
  bool isFinal = true,
  int step = 3,
}) {
  final words = repo.getSurahWords(surahNumber);
  final phonemeWords = words.map((w) => w.phoneme).toList();
  final boundaries = <int>[0];
  for (final p in phonemeWords) {
    boundaries.add(boundaries.last + p.length);
  }

  final events = <IsolateEvent>[];
  final seq = DictationSequencer(events.add);
  seq.updateConfig(config);
  seq.setSurahReference(
    SetSurahReferenceCommand(
      fullPhonemes: phonemeWords.join(''),
      boundaries: boundaries,
      surahNumber: surahNumber,
      ayahs: words.map((w) => w.ayah).toList(),
      wordsInAyah: words.map((w) => w.wordInAyah).toList(),
      isTajweed: isTajweed,
      startGlobalWord: startGlobalWord,
      wordRules: words.map((w) => w.rules).toList(),
      charRuleClasses: words.expand((w) => w.charRuleClasses).toList(),
      wordForms: words.map((w) => w.alternateForms).toList(),
    ),
  );

  for (int len = step; len < utterance.length; len += step) {
    final prefix = utterance.substring(0, len);
    seq.syncStream(
      SyncStreamCommand(
        asrText: prefix,
        timestamps: List<double>.generate(prefix.length, (i) => (i + 1) * 0.06),
        neuralAcoustics: acoustics != null
            ? acoustics.sublist(0, prefix.length.clamp(0, acoustics.length))
            : const [],
        isFinal: false,
      ),
    );
  }
  seq.syncStream(
    SyncStreamCommand(
      asrText: utterance,
      timestamps: List<double>.generate(utterance.length, (i) => (i + 1) * 0.06),
      neuralAcoustics: acoustics ?? const [],
      isFinal: isFinal,
    ),
  );

  return events.whereType<WordMatchedEvent>().toList();
}

void main() {
  late QuranRepository realRepo;

  setUpAll(() {
    realRepo = _loadRealRepository();
  });

  group('Real Surah streaming & false-red prevention (assets/words_phonemes.json)', () {
    test('Al-Fatihah (Surah 1): full recitation commits every word green through real QuranScorer isolate', () async {
      final scorer = QuranScorer(
        repository: realRepo,
        isTajweed: false,
      );
      await scorer.initialize();
      addTearDown(scorer.dispose);

      scorer.setTargetSurah(1);
      final surahWords = realRepo.getSurahWords(1);
      final fullUtterance = surahWords.map((w) => w.phoneme).join('');

      final events = await _streamRealScorer(
        scorer: scorer,
        fullUtterance: fullUtterance,
        chunkSize: 4,
        injectControlTokens: true,
        sendFinal: true,
      );

      expect(events.length, surahWords.length);
      expect(
        events.every((e) => e.verdict == WordEvaluationVerdict.correct),
        isTrue,
        reason: 'Unexpected red/warning on canonical Al-Fatihah: '
            '${events.where((e) => e.verdict != WordEvaluationVerdict.correct).map((e) => '${e.ayah}:${e.wordInAyah}=${e.verdict}')}',
      );
    });

    test('Al-Fatihah (Surah 1): fast recitation with dropped short vowels & shortened Madds produces zero false reds', () {
      // Simulate a fast reciter across Al-Fatihah 1:1..1:7:
      // - short vowels dropped in connected words
      // - long Madds ('aa','ii','uu') shortened to single ('a','i','u')
      // - real alternate pause/connection forms from words_phonemes.json
      const fastAlFatihahWords = <String>[
        'بسم', // 1:1 بiسمi (dropped short vowels)
        'لaهi', // 1:1 لaaهi (shortened Madd aa->a)
        'رaحمaن', // 1:1 رaحمaaنi (shortened Madd + pause drop i)
        'رaحiم', // 1:1 رaحiiم (shortened Madd ii->i)
        'ءaلحمد', // 1:2 ءaلحaمدu (dropped short vowels)
        'لiلaهi', // 1:2 لiلaaهi (shortened Madd)
        'رaب', // 1:2 رaبi (dropped final i)
        'لعaلaمiن', // 1:2 لعaaلaمiiن (shortened two Madds)
        'ءaرaحمaنi', // 1:3 ءaرaحمaaنi (shortened Madd)
        'رaحiم', // 1:3 رaحiiم (shortened Madd)
        'مaلiك', // 1:4 مaaلiكi (shortened Madd + final i dropped)
        'يaوم', // 1:4 يaومi (final i dropped)
        'دiن', // 1:4 دiiن (shortened Madd)
        'ءiيaك', // 1:5 ءiيaaكa (shortened Madd + final a dropped)
        'نaعبد', // 1:5 نaعبuدu (dropped u,u)
        'وaءiيaكa', // 1:5 وaءiيaaكa (shortened Madd)
        'نaستعiن', // 1:5 نaستaعiiن (dropped a, shortened Madd ii->i)
        'ءiهدنa', // 1:6 ءiهدiنa (dropped i)
        'صiرaطa', // 1:6 صiرaaطa (shortened Madd)
        'ءaلمستقiم', // 1:6 لمuستaقiiم (alt prefix + dropped vowels + shortened Madd)
        'صiرaط', // 1:7 صiرaaطa (shortened Madd + final a dropped)
        'لaذiنa', // 1:7 لaذiiنa (shortened Madd)
        'ءaنعaمت', // 1:7 ءaنعaمتa (final a dropped)
        'عaلaيهiم', // 1:7 عaلaيهiم
        'غaير', // 1:7 غaيرi (final i dropped)
        'لمaغضuب', // 1:7 لمaغضuuبi (shortened Madd + final i dropped)
        'عaلaيهiم', // 1:7 عaلaيهiم
        'وaلa', // 1:7 وaلa
        'ضaلiن', // 1:7 ضaaلiiن (both Madds shortened)
      ];

      final events = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: fastAlFatihahWords.join(''),
      );

      final expectedCount = realRepo.getSurahWords(1).length;
      expect(events.length, expectedCount);
      final reds = events.where((e) => e.verdict == WordEvaluationVerdict.skipped).toList();
      expect(
        reds,
        isEmpty,
        reason: 'Fast Al-Fatihah had false reds at: '
            '${reds.map((e) => '${e.ayah}:${e.wordInAyah} (${realRepo.getSurahWords(1)[e.wordId].phoneme})').toList()}',
      );
    });

    test('Al-Ikhlas (Surah 112): fast drops, Madd shortening, alternate forms, and lookahead integrity', () {
      const fastIkhlas = <String>[
        'قuل', // 112:1 قuل
        'هuu', // 112:1 هuوa (alt form هuu)
        'لaهu', // 112:1 لaaهu (shortened Madd)
        'ءaحaد', // 112:1 ءaحaد
        'ءaلaه', // 112:2 ءaلaaهu (shortened Madd + dropped final u)
        'صaمaد', // 112:2 صaمaد
        'لaم', // 112:3 لaم
        'يaلiد', // 112:3 يaلiد
        'وaلaم', // 112:3 وaلaم
        'يuلaد', // 112:3 يuuلaد (shortened Madd)
        'وaلaم', // 112:4 وaلaم
        'يaكuن', // 112:4 يaكu (alt form يaكuن)
        'لaه', // 112:4 لaهuu (alt form لaه)
        'كفuوaa', // 112:4 كuفuوaن (dropped u + alt ending aa)
        'ءaحaد', // 112:4 ءaحaد
      ];

      final events = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 112,
        utterance: fastIkhlas.join(''),
      );

      final expectedCount = realRepo.getSurahWords(112).length;
      expect(events.length, expectedCount);
      expect(
        events.where((e) => e.verdict == WordEvaluationVerdict.skipped),
        isEmpty,
      );
    });

    test('Acoustic letter slips (similar Arabic letters via neural altProbs / low conf) do not cause false reds on real words', () {
      // Surah 112 Ayah 2: 'ءaلaaهu' + 'صaمaد' -> 'ص' misrecognized as 'س' with high neural prob on 'ص'
      // Surah 1:7 end: 'وaلa' + 'ضaaلiiن' -> 'ض' misrecognized as 'د' with low confScore, followed by 1:7 completion
      // Test Al-Asr (Surah 103) where real nasal/emphatic tokens appear:
      // 103:1 'وaلعaصر' ('ص'->'س'), 103:2 'ءiنa' 'لءiںسaaنa' ('ں'->'ن') 'لaفii' 'خuسر'
      final surah103Words = realRepo.getSurahWords(103);
      // 103:1 + 103:2 + first word of 103:3 ('ءiلa')
      const noisyAsr = 'وaلعaسرءiنaلءiنسaaنaلaفiiخuسرءiلa';
      final sadSlipIdx = noisyAsr.indexOf('س'); // replacing 'ص' in وaلعaصر
      final nunSlipIdx = noisyAsr.indexOf('نسaaن'); // 'ن' replacing 'ں' in لءiںسaaنa
      expect(sadSlipIdx, greaterThan(0));
      expect(nunSlipIdx, greaterThan(0));

      final acoustics = List<TokenNeuralAcoustics>.generate(
        noisyAsr.length,
        (i) {
          if (i == sadSlipIdx) {
            return TokenNeuralAcoustics(
              confScore: 0.25,
              altProbs: {'ص'.codeUnitAt(0): 0.35},
            );
          }
          if (i == nunSlipIdx) {
            return TokenNeuralAcoustics(
              confScore: 0.28,
              altProbs: {'ں'.codeUnitAt(0): 0.32},
            );
          }
          return const TokenNeuralAcoustics(confScore: 0.95);
        },
      );

      final events = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 103,
        utterance: noisyAsr,
        acoustics: acoustics,
      );

      // Should commit all 6 words up to 'ءiلa' cleanly with zero false skips.
      expect(events.length, greaterThanOrEqualTo(6));
      expect(
        events.take(6).every((e) => e.verdict == WordEvaluationVerdict.correct),
        isTrue,
        reason: 'Unexpected skip in Surah 103 acoustic slips: '
            '${events.map((e) => '${surah103Words[e.wordId].phoneme}:${e.verdict}').toList()}',
      );
    });

    test('Fast recitation 3-rule edits (insert, delete, substitute) and leading noise stammer on real words avoid false reds', () {
      // Surah 2:2-3 real words:
      // 2:2: ذaaلiكa, لكiتaaبu, لaa, رaيبa, فiiهi, هuدa, لiلمuتaقiiن
      // 1) Normal tier (1 cons edit per word):
      //    - leading stammer before 'ذaaلiكa' (free prefix skip)
      //    - 1 consonant insert in 'لكiتaaبu' -> 'لكiبتaaبu'
      //    - 1 consonant substitute in 'رaيبa' -> 'رaيزa'
      //    - 1 consonant delete in 'لiلمuتaقiiن' -> 'لiمuتaقiiن'
      final verse2Word0 = realRepo.getWordGlobalIndex(2, 2, 0);
      const normalNoisyBaqarah =
          'هaبذaaلiكaلكiبتaaبuلaaرaيزaفiiهiهuدaلiمuتaقiiنءaلaذiiنaيuءمiنuuنa';

      final normalEvents = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 2,
        startGlobalWord: verse2Word0,
        utterance: normalNoisyBaqarah,
      );

      expect(normalEvents.length, 9);
      expect(
        normalEvents.every((e) => e.verdict == WordEvaluationVerdict.correct),
        isTrue,
        reason: 'False red on normal Baqarah 2:2..2:3: '
            '${normalEvents.map((e) => '${e.ayah}:${e.wordInAyah}=${e.verdict}').toList()}',
      );

      // 2) Easy tier (up to 2 cons edits per word, e.g. adjacent swap = 1 delete + 1 insert):
      const easySwapBaqarah =
          'هaبذaaلiكaكلiتaaبuلaaرaيبaفiiهiهuدaلiمuتaقiiنءaلaذiiنaيuءمiنuuنa';

      final easyEvents = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 2,
        startGlobalWord: verse2Word0,
        utterance: easySwapBaqarah,
        config: TrackerConfig.easy(),
      );

      expect(easyEvents.length, 9);
      expect(
        easyEvents.every((e) => e.verdict == WordEvaluationVerdict.correct),
        isTrue,
        reason: 'False red on easy Baqarah 2:2..2:3: '
            '${easyEvents.map((e) => '${e.ayah}:${e.wordInAyah}=${e.verdict}').toList()}',
      );
    });

    test('True skipped word vs false red: actually omitting a word marks ONLY the omitted word skipped', () {
      // Recite Baqarah 2:2 omitting 'لaa' (wordInAyah=2):
      // 'ذaaلiكa' 'لكiتaaبu' [OMIT 'لaa'] 'رaيبa' 'فiiهi' 'هuدa'
      final verse2Word0 = realRepo.getWordGlobalIndex(2, 2, 0);
      const skippedLaaUtterance = 'ذaaلiكaلكiتaaبuرaيبaفiiهiهuدa';

      final events = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 2,
        startGlobalWord: verse2Word0,
        utterance: skippedLaaUtterance,
      );

      expect(
        events.map((e) => (e.ayah, e.wordInAyah, e.verdict)).toList(),
        [
          (2, 0, WordEvaluationVerdict.correct), // ذaaلiكa
          (2, 1, WordEvaluationVerdict.correct), // لكiتaaبu
          (2, 2, WordEvaluationVerdict.skipped), // لaa (actually omitted)
          (2, 3, WordEvaluationVerdict.correct), // رaيبa
          (2, 4, WordEvaluationVerdict.correct), // فiiهi
          (2, 5, WordEvaluationVerdict.correct), // هuدa
        ],
      );
    });

    test('Surah 109 (Al-Kafirun): repeated phrases + fast vowel drops + Madd shortening do not mis-jump lookahead or cause false reds', () {
      // Real traps in Surah 109:
      // - 'لaa' / 'وaلaa' / 'مaa' / 'ءaعبuد' / 'عaaبiدuuنa' / 'ءaںتuم' repeat closely!
      // - Recite 109:1..6 fast with dropped vowels, shortened Madds, and
      //   low-confidence ASR 'ن' for 'ں' in 'ءaںتuم' (which has no altForm in JSON).
      const fastKafirun = <String>[
        'قuل', // 109:1 قuل
        'يaءaيuهa', // 109:1 يaaءaيuهa (shortened first Madd)
        'لكaفiرuن', // 109:1 لكaaفiرuuن (both Madds shortened)
        'لa', // 109:2 لaa (Madd shortened -> 'لa'!)
        'ءaعبد', // 109:2 ءaعبuدu (dropped u,u)
        'مa', // 109:2 مaa (shortened Madd)
        'تaعبدuن', // 109:2 تaعبuدuuن (dropped u, shortened Madd)
        'وaلa', // 109:3 وaلaa (shortened Madd)
        'ءaنتuم', // 109:3 ءaںتuم ('ن' low-conf slip for 'ں')
        'عaبدuنa', // 109:3 عaaبiدuuنa (shortened Madds + dropped i)
        'مa', // 109:3 مaa
        'ءaعبد', // 109:3 ءaعبuد
        'وaلa', // 109:4 وaلaa
        'ءaنa', // 109:4 ءaنa
        'عaبiد', // 109:4 عaaبiدu (shortened Madd + final drop)
        'مa', // 109:4 مaa
        'عaبaتuم', // 109:4 عaبaتuم
        'وaلa', // 109:5 وaلaa
        'ءaنتuم', // 109:5 ءaںتuم ('ن' low-conf slip for 'ں')
        'عaبiدuنa', // 109:5 عaaبiدuuنa
        'مa', // 109:5 مaa
        'ءaعبد', // 109:5 ءaعبuد
        'لaكuم', // 109:6 لaكuم
        'دiنuكuم', // 109:6 دiiنuكuم (shortened Madd)
        'وaلii', // 109:6 وaلiيa (alt form وaلii)
        'دiن', // 109:6 دiiن (shortened Madd)
      ];
      final utterance = fastKafirun.join('');
      final acoustics = List<TokenNeuralAcoustics>.generate(utterance.length, (i) {
        if (utterance.codeUnitAt(i) == 'ن'.codeUnitAt(0)) {
          return TokenNeuralAcoustics(
            confScore: 0.30,
            altProbs: {'ں'.codeUnitAt(0): 0.35},
          );
        }
        return const TokenNeuralAcoustics(confScore: 0.95);
      });

      final events = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 109,
        utterance: utterance,
        acoustics: acoustics,
      );

      final expectedCount = realRepo.getSurahWords(109).length;
      expect(events.length, expectedCount);
      final reds = events.where((e) => e.verdict == WordEvaluationVerdict.skipped).toList();
      expect(
        reds,
        isEmpty,
        reason: 'Surah 109 false reds at: '
            '${reds.map((e) => '${e.ayah}:${e.wordInAyah} (${realRepo.getSurahWords(109)[e.wordId].phoneme})').toList()}',
      );
    });

    test('Surah 113 & 114: repeated endings ("نaaس" / "مiں شaرi") + low-conf consonant slips + breath resets via QuranScorer', () async {
      final scorer = QuranScorer(
        repository: realRepo,
        isTajweed: false,
      );
      await scorer.initialize();
      addTearDown(scorer.dispose);

      // Recite An-Nas (Surah 114) across two breathing takes (resetBuffer + streamEpoch++),
      // with fast vowel drops, shortened Madds, and low-confidence (no altProbs) slips:
      // 114:1..3 in take 1 (epoch 1), 114:4..6 in take 2 (epoch 2).
      scorer.setTargetSurah(114);
      final collected = <WordMatchedEvent>[];
      final sub = scorer.onWordEvaluated.listen(collected.add);
      addTearDown(sub.cancel);

      // Take 1 (114:1..3): 'ص'/'ط'/'ذ' aren't here, slip 'ع'->'ح' low-conf in ءaعuuذu & dropped vowels in مaلiكi
      const take1 = 'قuلءaحuذuبiرaبiنaسملكiنaسءiلaهiنaس';
      final slipHa = take1.indexOf('ح');
      final acoustics1 = List<TokenNeuralAcoustics>.generate(
        take1.length,
        (i) => i == slipHa
            ? const TokenNeuralAcoustics(confScore: 0.25) // low conf alone (no altProbs)
            : const TokenNeuralAcoustics(confScore: 0.95),
      );
      for (int len = 3; len < take1.length; len += 3) {
        scorer.feedTranscript(
          _makeResult(
            take1.substring(0, len),
            streamEpoch: 1,
            acoustics: acoustics1.sublist(0, len),
            isFinal: false,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      scorer.feedTranscript(
        _makeResult(take1, streamEpoch: 1, acoustics: acoustics1, isFinal: true),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Pause/breath -> new stream segment on same surah without losing progress!
      scorer.resetBuffer();

      // Take 2 (114:4..6): 'مiن' (alt), 'لخaنaس' (shortened Madd), 'يuوaسوسu' (dropped i),
      // 'سuدuuرi' (low-conf 'ص'->'س' slip), 'لجiنaه' (alt)
      const take2 = 'مiنشaرiلوaسوaسiلخaنaسءaلaذiيuوaسوسuفiiسuدuرiنaسمنلجiنaهوaنaس';
      final slipSadIdx = take2.indexOf('سuدuر');
      final acoustics2 = List<TokenNeuralAcoustics>.generate(
        take2.length,
        (i) => i == slipSadIdx
            ? const TokenNeuralAcoustics(confScore: 0.25)
            : const TokenNeuralAcoustics(confScore: 0.95),
      );
      for (int len = 3; len < take2.length; len += 3) {
        scorer.feedTranscript(
          _makeResult(
            take2.substring(0, len),
            streamEpoch: 2,
            acoustics: acoustics2.sublist(0, len),
            isFinal: false,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      scorer.feedTranscript(
        _makeResult(take2, streamEpoch: 2, acoustics: acoustics2, isFinal: true),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final expectedCount = realRepo.getSurahWords(114).length;
      expect(collected.length, expectedCount);
      final reds = collected
          .where((e) => e.verdict == WordEvaluationVerdict.skipped)
          .toList();
      expect(
        reds,
        isEmpty,
        reason: 'Surah 114 false reds at: '
            '${reds.map((e) => '${e.ayah}:${e.wordInAyah} (${realRepo.getSurahWords(114)[e.wordId].phoneme})').toList()}',
      );
    });

    test('Baqarah 2:1-5: Muqattaat ("ءaلiفلaaمiiم"), multi-Madd shortening, fast vowel drops & sliding window continuous recitation', () async {
      final scorer = QuranScorer(
        repository: realRepo,
        isTajweed: false,
      );
      await scorer.initialize();
      addTearDown(scorer.dispose);

      scorer.setTargetAyah(2, 1);

      // 2:1..2:5 real continuous fast recitation:
      // 2:1 'ءaلiفلaمiم' (both Madds shortened),
      // 2:2 'ذaلiكa' 'لكiتaب' 'لa' 'رaيبa' 'فiiهi' 'هuدa' 'لiلمuتaقiن',
      // 2:3 'ءaلaذiنa' 'يuءمنuنa' 'بiلغaيبi' 'وaيuقiمuنa' 'صaلaتa' 'وaمiمa' 'رaزaقنaهuم' 'يuنفiقuن',
      // 2:4 'وaلaذiنa' 'يuءمنuنa' 'بiمa' 'ءuنزiلa' 'ءiلaيكa' 'وaمa' 'ءuنزiلa' 'مiن' 'قaبلiكa' 'وaبiلءaخiرaتi' 'هuم' 'يuوقiنuن',
      // 2:5 'ءuلaءiكa' 'عaلa' 'هuدaن' 'مiن' 'رaبiهiم' 'وaءuلaءiكa' 'هuمu' 'لمuفلiحuن'
      // Check exact JSON phonemes first for 2:4..2:5!
      final verse4to5 = [
        ...realRepo.getVerse(2, 4).phonemeWords,
        ...realRepo.getVerse(2, 5).phonemeWords,
      ];
      expect(verse4to5.length, 20);

      // Build continuous utterance over 2:1..2:5 using shortened Madds & realistic fast drops
      const fast21to23 =
          'ءaلiفلaمiم' // 2:1 ءaلiفلaaمiiم
          'ذaلiكaلكiتaبلaرaيبaفiiهiهuدaلiلمuتaقiن' // 2:2
          'ءaلaذiنaيuءمنuنaبiلغaيبiوaيuقiمuنaصaلaتaوaمiمaرaزaقنaهuميuںفiقuن'; // 2:3

      final fast24to25 = verse4to5
          .map((w) => w.replaceAll('aa', 'a').replaceAll('ii', 'i').replaceAll('uu', 'u'))
          .join('');
      final utterance = '$fast21to23$fast24to25';

      final events = await _streamRealScorer(
        scorer: scorer,
        fullUtterance: utterance,
        chunkSize: 6,
      );

      final expectedCount = realRepo.getVerse(2, 1).wordCount +
          realRepo.getVerse(2, 2).wordCount +
          realRepo.getVerse(2, 3).wordCount +
          realRepo.getVerse(2, 4).wordCount +
          realRepo.getVerse(2, 5).wordCount;

      expect(events.length, expectedCount);
      final reds = events.where((e) => e.verdict == WordEvaluationVerdict.skipped).toList();
      expect(
        reds,
        isEmpty,
        reason: 'Baqarah 2:1-5 had false reds at: '
            '${reds.map((e) => '${e.ayah}:${e.wordInAyah} (${realRepo.getSurahWords(2)[e.wordId].phoneme})').toList()}',
      );
    });

    test('Surah 79:37 boundary guard: dropped Madd before shared consonant ("فaءaمaa" -> "مaں") does not steal next word consonant', () {
      final verse37Word0 = realRepo.getWordGlobalIndex(79, 37, 0);
      // Fast recitation: فaءaمaa shortened/dropped to فaءaم, immediately followed by مaں + طaغa + وaءaثaرa
      const utterance = 'فaءaممaںطaغaوaءaثaرa';

      final events = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 79,
        startGlobalWord: verse37Word0,
        utterance: utterance,
        step: 2,
      );

      expect(
        events.map((e) => (e.ayah, e.wordInAyah, e.verdict)).toList(),
        [
          (37, 0, WordEvaluationVerdict.correct), // فaءaمaa
          (37, 1, WordEvaluationVerdict.correct), // مaں
          (37, 2, WordEvaluationVerdict.correct), // طaغaa
          (38, 0, WordEvaluationVerdict.correct), // وaءaaثaرa
        ],
      );
    });

    test('Baqarah 2:40 repeated-stem guard: dropped Madd on "بiعaهدii" before "ءuuفi بiعaهدiكuم" does not steal downstream prefix', () {
      final verse40Word7 = realRepo.getWordGlobalIndex(2, 40, 7);
      // Fast recitation: وaءaوفuu->وaءaوف, بiعaهدii->بiعaهد, ءuuفi->ءuفi, بiعaهدiكuم, وaءiيaaيa->وaءiيaي
      const fast240 = 'وaءaوفبiعaهدءuفiبiعaهدiكuموaءiيaي';

      final events = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 2,
        startGlobalWord: verse40Word7,
        utterance: fast240,
        step: 16,
      );

      expect(
        events.map((e) => (e.ayah, e.wordInAyah, e.verdict)).toList(),
        [
          (40, 7, WordEvaluationVerdict.correct), // وaءaوفuu
          (40, 8, WordEvaluationVerdict.correct), // بiعaهدii
          (40, 9, WordEvaluationVerdict.correct), // ءuuفi
          (40, 10, WordEvaluationVerdict.correct), // بiعaهدiكuم
          (40, 11, WordEvaluationVerdict.correct), // وaءiيaaيa
        ],
      );
    });

    test('Full Quran sweep (all 114 Surahs): canonical + fast Madd-shortened incremental streaming has zero false reds', () {
      int totalWordsTested = 0;

      for (int surah = 1; surah <= realRepo.surahCount; surah++) {
        final surahWords = realRepo.getSurahWords(surah);
        totalWordsTested += surahWords.length;
        final int stepSize = surah >= 78 ? 3 : 16;

        // Fast-recitation Madd shortening across every Surah + trailing vowel drop on long words
        final fastUtterance = surahWords.map((w) {
          String p = w.phoneme
              .replaceAll('aa', 'a')
              .replaceAll('ii', 'i')
              .replaceAll('uu', 'u');
          if (p.length >= 6 && PhoneticSymbols.isVowelChar(p.codeUnitAt(p.length - 1))) {
            p = p.substring(0, p.length - 1);
          }
          return p;
        }).join('');

        final fastEvents = _runSequencerWithSurah(
          repo: realRepo,
          surahNumber: surah,
          utterance: fastUtterance,
          step: stepSize,
        );
        expect(
          fastEvents.length,
          surahWords.length,
          reason: 'Surah $surah fast count mismatch',
        );
        final fastReds = fastEvents
            .where((e) => e.verdict == WordEvaluationVerdict.skipped)
            .toList();
        expect(
          fastReds,
          isEmpty,
          reason: 'Surah $surah fast false reds: '
              '${fastReds.map((e) => '${e.ayah}:${e.wordInAyah} (${surahWords[e.wordId].phoneme})').toList()}',
        );
      }

      expect(totalWordsTested, greaterThan(70000));
    });

    test('Sliding-window trim rewind guard on real Surah 1', () {
      final events = <IsolateEvent>[];
      final seq = DictationSequencer(events.add);
      final surah1 = realRepo.getSurahWords(1);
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

    test('Fast recitation with 2-consonant drops and full vowel clips matches directly on Easy strictness', () {
      // Uses real Surah 1 words with severe fast-speech drops on multi-consonant words:
      // - 1:5:3 'نaستaعiiن' (all vowels clipped) -> 'نستعن'
      // - 1:6:2 'لمuستaقiiم' (6 cons) -> 'لمسقiم' (2 consonants dropped)
      final s1 = realRepo.getSurahWords(1).map((w) => w.phoneme).toList();
      s1[realRepo.getWordGlobalIndex(1, 5, 3)] = 'نستعن';
      s1[realRepo.getWordGlobalIndex(1, 6, 2)] = 'لمسقiم';

      final events = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: s1.join(''),
        config: TrackerConfig.easy(),
      );

      expect(events.length, realRepo.getSurahWords(1).length);
      final reds = events.where((e) => e.verdict == WordEvaluationVerdict.skipped).toList();
      expect(
        reds,
        isEmpty,
        reason: 'Unexpected fast-drop false reds: '
            '${reds.map((e) => '${e.ayah}:${e.wordInAyah}').toList()}',
      );
    });

    test('Confident CTC consonant mishearings (high confScore, zero altProbs) rescue cleanly between anchored neighbors', () {
      final s1 = realRepo.getSurahWords(1).map((w) => w.phoneme).toList();
      s1[realRepo.getWordGlobalIndex(1, 5, 1)] = 'نaءبuدu'; // 1:5 نaعبuدu (ع->ء)
      s1[realRepo.getWordGlobalIndex(1, 6, 1)] = 'سiرaaطa'; // 1:6 صiرaaطa (ص->س)
      s1[realRepo.getWordGlobalIndex(1, 7, 0)] = 'سiرaaطa'; // 1:7 صiرaaطa (ص->س)

      final utterance = s1.join('');
      final highConfAcoustics = List<TokenNeuralAcoustics>.filled(
        utterance.length,
        const TokenNeuralAcoustics(confScore: 0.85, altProbs: {}),
      );

      final events = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: utterance,
        acoustics: highConfAcoustics,
        config: TrackerConfig.easy(),
      );

      expect(events.length, realRepo.getSurahWords(1).length);
      expect(
        events.where((e) => e.verdict == WordEvaluationVerdict.skipped),
        isEmpty,
      );
    });

    test('Two skipped or corrupted words (skip == 2 lookahead) commit RED and re-sync cleanly on real Surah 112', () {
      final s112 = realRepo.getSurahWords(112).map((w) => w.phoneme).toList();
      // 112:3 'لaم' (word 6, 2 cons) missing half its consonants -> 'لa' (rejected)
      // 112:3 'يaلiد' (word 7, 3 cons) corrupted -> 'س' (rejected)
      // Lookahead confirms 'وaلaم' (8) + 'يuuلaد' (9), marking [6, 7] skipped.
      s112[6] = 'لa';
      s112[7] = 'س';

      final events = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 112,
        utterance: s112.join(''),
        config: TrackerConfig.easy(),
      );

      expect(events.length, realRepo.getSurahWords(112).length);
      expect(
        events.where((e) => e.verdict == WordEvaluationVerdict.skipped).map((e) => e.wordId).toList(),
        [6, 7],
      );
      expect(
        events.where((e) => e.wordId >= 8).every((e) => e.verdict == WordEvaluationVerdict.correct),
        isTrue,
      );
    });

    test('Bounded-gap rescue negative controls: genuine skip and unrelated wrong word still commit RED', () {
      // Case A: genuinely omit word 6 (1:2 رaبi) with 0 gap consonants.
      final omitted = realRepo.getSurahWords(1).map((w) => w.phoneme).toList();
      omitted.removeAt(6);
      final omitEvents = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: omitted.join(''),
      );
      expect(omitEvents.length, realRepo.getSurahWords(1).length);
      expect(
        omitEvents.where((e) => e.verdict == WordEvaluationVerdict.skipped).map((e) => e.wordId).toList(),
        [6],
      );

      // Case B: replace word 4 (1:2 ءaلحaمدu) with completely wrong word 'شuكرaن'.
      final wrongWord = realRepo.getSurahWords(1).map((w) => w.phoneme).toList();
      wrongWord[4] = 'شuكرaن';
      final wrongEvents = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: wrongWord.join(''),
      );
      expect(wrongEvents.length, realRepo.getSurahWords(1).length);
      expect(
        wrongEvents.where((e) => e.verdict == WordEvaluationVerdict.skipped).map((e) => e.wordId).toList(),
        [4],
      );

      // Case C: MatchingStrictness.hard still marks 2-consonant drop RED.
      final hardDrop = realRepo.getSurahWords(1).map((w) => w.phoneme).toList();
      hardDrop[6] = 'رa';
      final hardEvents = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: hardDrop.join(''),
        config: TrackerConfig.strict(),
      );
      expect(
        hardEvents.where((e) => e.verdict == WordEvaluationVerdict.skipped).map((e) => e.wordId).toList(),
        [6],
      );
    });

    test('Immediate commit: words commit immediately as spoken without needing next word (Surah 1, Surah 112, & trailing pause drop)', () async {
      // 1) Surah 112 (Qalqalah at word-end: ءaحaد, يaلiد, يuuلaد) + Madd-ending words
      //    with default QuranScorer (isTajweed: true): each word must commit immediately
      //    on its own partial feed without waiting for w + 1.
      for (final surahNum in [1, 112]) {
        final scorer = QuranScorer(repository: realRepo);
        await scorer.initialize();
        scorer.setTargetSurah(surahNum);
        final events = <WordMatchedEvent>[];
        final sub = scorer.onWordEvaluated.listen(events.add);
        try {
          final words = realRepo.getSurahWords(surahNum).map((w) => w.phoneme).toList();
          final buf = StringBuffer();
          for (int i = 0; i < words.length; i++) {
            buf.write(words[i]);
            scorer.feedTranscript(_makeResult(buf.toString(), isFinal: false));
            await Future<void>.delayed(const Duration(milliseconds: 80));
            expect(
              events.length,
              i + 1,
              reason: 'Surah $surahNum word $i (${words[i]}) must commit immediately without waiting for word ${i + 1}',
            );
            expect(events.last.wordId, i);
            expect(events.last.isRight, isTrue);
          }
        } finally {
          await sub.cancel();
          scorer.dispose();
        }
      }

      // 2) Dropped final consonant during a brief pause (tailSilence >= 0.65s)
      //    must commit immediately without needing w + 1.
      final scorer = QuranScorer(
        repository: realRepo,
        config: const TrackerConfig(enableDebugLogs: true),
      );
      await scorer.initialize();
      scorer.setTargetSurah(1);
      final events = <WordMatchedEvent>[];
      final logs = <String>[];
      final sub = scorer.onWordEvaluated.listen(events.add);
      final logSub = scorer.onLog.listen((l) => logs.add(l.message));
      try {
        final fatihahWords = realRepo.getSurahWords(1).map((w) => w.phoneme).toList();
        scorer.jumpToWord(7); // 1:2:4 = لعaaلaمiiن (4 cons: ل, ع, ل, م, ن)
        final target = fatihahWords[7];
        final truncated = target.substring(0, target.length - 1); // omit final 'ن'
        final baseRes = _makeResult(truncated, isFinal: false);
        scorer.feedTranscript(
          TranscriptionResult(
            text: baseRes.text,
            tokens: baseRes.tokens,
            timestamps: baseRes.timestamps,
            isFinal: false,
            neuralAcoustics: baseRes.neuralAcoustics,
            audioElapsedSeconds: baseRes.timestamps.last + 0.70,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(events.length, 1, reason: 'target=$target truncated=$truncated logs=$logs');
        expect(events.single.wordId, 7);
        expect(events.single.isRight, isTrue);
      } finally {
        await logSub.cancel();
        await sub.cancel();
        scorer.dispose();
      }
    });

    test('Production regressions: 2-char Madd tokens trim without RangeError and 29:31/29:42 streaming avoids false/premature commits', () async {
      // 1) Multi-char tokens ('aa', 'ii', 'uu') cause fullText.length > tokens.length.
      //    Streaming past buffer trim (>300 chars) must never throw RangeError.
      final scorer = QuranScorer(repository: realRepo, isTajweed: false);
      await scorer.initialize();
      addTearDown(scorer.dispose);
      scorer.setTargetSurah(1);

      final s1Tokens = <String>[];
      final fatihahJoined = realRepo.getSurahWords(1).map((w) => w.phoneme).join('');
      for (int i = 0; i < 4; i++) {
        int idx = 0;
        while (idx < fatihahJoined.length) {
          if (idx + 1 < fatihahJoined.length) {
            final pair = fatihahJoined.substring(idx, idx + 2);
            if (pair == 'aa' || pair == 'ii' || pair == 'uu') {
              s1Tokens.add(pair);
              idx += 2;
              continue;
            }
          }
          s1Tokens.add(fatihahJoined[idx]);
          idx += 1;
        }
      }
      final s1Acoustics = List<TokenNeuralAcoustics>.filled(
        s1Tokens.length,
        const TokenNeuralAcoustics(confScore: 0.95),
      );
      for (int len = 20; len <= s1Tokens.length; len += 7) {
        final subToks = s1Tokens.sublist(0, len);
        final subTs = List<double>.generate(len, (i) => 0.06 * (i + 1));
        expect(
          () => scorer.feedTranscript(
            TranscriptionResult(
              text: subToks.join(''),
              tokens: subToks,
              timestamps: subTs,
              isFinal: len == s1Tokens.length,
              neuralAcoustics: s1Acoustics.sublist(0, len),
              audioElapsedSeconds: subTs.last,
            ),
          ),
          returnsNormally,
        );
      }

      // 2) Surah 29:31 trailing noise must NOT falsely match 29:32 words (refCons==2),
      //    and 29:42 streaming chunks (~0.32s pause) must NOT commit half-words like 'وaه'.
      final scorer29 = QuranScorer(repository: realRepo, isTajweed: false);
      await scorer29.initialize();
      addTearDown(scorer29.dispose);
      scorer29.setTargetSurah(29);
      final events29 = <WordMatchedEvent>[];
      final sub29 = scorer29.onWordEvaluated.listen(events29.add);
      addTearDown(sub29.cancel);

      final w440 = realRepo.getWordGlobalIndex(29, 32, 0);
      scorer29.jumpToWord(w440);
      final trailingRes = _makeResult('مuهلiكuuءaهلiهaaذiهiلقaريaتi', isFinal: false);
      scorer29.feedTranscript(
        TranscriptionResult(
          text: trailingRes.text,
          tokens: trailingRes.tokens,
          timestamps: trailingRes.timestamps,
          isFinal: false,
          neuralAcoustics: trailingRes.neuralAcoustics,
          audioElapsedSeconds: trailingRes.timestamps.last + 0.15,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(events29, isEmpty);

      final scorer2942 = QuranScorer(repository: realRepo, isTajweed: false);
      await scorer2942.initialize();
      addTearDown(scorer2942.dispose);
      scorer2942.setTargetSurah(29);
      final events2942 = <WordMatchedEvent>[];
      final sub2942 = scorer2942.onWordEvaluated.listen(events2942.add);
      addTearDown(sub2942.cancel);

      final w606 = realRepo.getWordGlobalIndex(29, 42, 9); // وaهuوa (form وaهuu)
      scorer2942.jumpToWord(w606);
      final partialRes = _makeResult('وaه', isFinal: false);
      scorer2942.feedTranscript(
        TranscriptionResult(
          text: partialRes.text,
          tokens: partialRes.tokens,
          timestamps: partialRes.timestamps,
          isFinal: false,
          neuralAcoustics: partialRes.neuralAcoustics,
          audioElapsedSeconds: partialRes.timestamps.last + 0.32,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(events2942, isEmpty);
    });

    test('Strictness tiers behave distinctly: hard (exact consonants + vowel/Madd allowance), normal (middle), easy (forgiving)', () {
      // 1) Hard allows Madd shortening & minor vowel drops, rejects consonant drop/swap.
      final fatihah = realRepo.getSurahWords(1).map((w) => w.phoneme).toList();
      final hardMadd = List<String>.of(fatihah);
      hardMadd[3] = 'رaحiم'; // Madd shortening (ii -> i)
      hardMadd[0] = 'بiسم'; // Trailing short vowel drop
      final hardMaddEvents = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: hardMadd.join(''),
        config: TrackerConfig.strict(),
      );
      expect(
        hardMaddEvents.where((e) => e.verdict == WordEvaluationVerdict.skipped),
        isEmpty,
      );

      // Single interior consonant drop: hard rejects RED, normal & easy accept GREEN.
      final s2Words = realRepo.getSurahWords(2);
      final baq2Word0 = realRepo.getWordGlobalIndex(2, 2, 0);
      // 2:2 ذaaلiكa لكiتaaبu لaa رaيبa فiiهi هuدa لiلمuتaقiiن + 2:3 first two words
      const interiorDrop =
          'ذaaلiكaلكiتaaبuلaaرaيبaفiiهiهuدaلiمuتaقiiنءaلaذiiنaيuءمiنuuنa';
      final hardDropEvents = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 2,
        startGlobalWord: baq2Word0,
        utterance: interiorDrop,
        config: TrackerConfig.strict(),
      );
      expect(
        hardDropEvents
            .where((e) => e.verdict == WordEvaluationVerdict.skipped)
            .map((e) => s2Words[e.wordId].phoneme)
            .toList(),
        ['لiلمuتaقiiن'],
      );
      final normalDropEvents = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 2,
        startGlobalWord: baq2Word0,
        utterance: interiorDrop,
        config: TrackerConfig.normal(),
      );
      expect(
        normalDropEvents.where((e) => e.verdict == WordEvaluationVerdict.skipped),
        isEmpty,
      );

      // 2) Normal vs Easy separation:
      //    - 2-consonant drop on >=4-cons word ('لمuستaقiiم' -> 'لمقiم'): normal rejects RED, easy accepts GREEN.
      final twoDrop = List<String>.of(fatihah);
      final mustaqeemIdx = realRepo.getWordGlobalIndex(1, 6, 2); // لمuستaقiiم (6 cons)
      twoDrop[mustaqeemIdx] = 'لمقiم';
      final normalTwoDrop = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: twoDrop.join(''),
        config: TrackerConfig.normal(),
      );
      expect(
        normalTwoDrop
            .where((e) => e.verdict == WordEvaluationVerdict.skipped)
            .map((e) => e.wordId)
            .toList(),
        [mustaqeemIdx],
      );
      final easyTwoDrop = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: twoDrop.join(''),
        config: TrackerConfig.easy(),
      );
      expect(
        easyTwoDrop.where((e) => e.verdict == WordEvaluationVerdict.skipped),
        isEmpty,
      );

      //    - Single inserted consonant ('رaحiiم' -> 'رaدحiiم'): hard rejects RED, normal & easy accept GREEN.
      final inserted = List<String>.of(fatihah);
      inserted[3] = 'رaدحiiم';
      final hardInserted = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: inserted.join(''),
        config: TrackerConfig.strict(),
      );
      expect(
        hardInserted
            .where((e) => e.verdict == WordEvaluationVerdict.skipped)
            .map((e) => e.wordId)
            .toList(),
        [3],
      );
      final normalInserted = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: inserted.join(''),
        config: TrackerConfig.normal(),
      );
      expect(
        normalInserted.where((e) => e.verdict == WordEvaluationVerdict.skipped),
        isEmpty,
      );

      //    - Single consonant substitution even with low altProb & high conf ('صiرaaطa' -> 'سiرaaطa'):
      //      hard rejects RED, normal & easy accept GREEN under 1-edit substitute rule.
      final singleSub = List<String>.of(fatihah);
      final siratIdx = realRepo.getWordGlobalIndex(1, 6, 1); // صiرaaطa
      singleSub[siratIdx] = 'سiرaaطa';
      final subUtterance = singleSub.join('');
      final slipPos = subUtterance.indexOf('سiرaaطa');
      final lowProbAcoustics = List<TokenNeuralAcoustics>.generate(
        subUtterance.length,
        (i) => i == slipPos
            ? TokenNeuralAcoustics(
                confScore: 0.90,
                altProbs: {'ص'.codeUnitAt(0): 0.01},
              )
            : const TokenNeuralAcoustics(confScore: 0.95),
      );
      final hardSub = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: subUtterance,
        acoustics: lowProbAcoustics,
        config: TrackerConfig.strict(),
      );
      expect(
        hardSub
            .where((e) => e.verdict == WordEvaluationVerdict.skipped)
            .map((e) => e.wordId)
            .toList(),
        [siratIdx],
      );
      final normalSub = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: subUtterance,
        acoustics: lowProbAcoustics,
        config: TrackerConfig.normal(),
      );
      expect(
        normalSub.where((e) => e.verdict == WordEvaluationVerdict.skipped),
        isEmpty,
      );

      //    - Repeated CTC consonant insertion (treated as normal 1 insert, no repeat rule):
      //      hard rejects RED, normal & easy accept GREEN.
      final repeatedCons = List<String>.of(fatihah);
      repeatedCons[3] = 'رaححiiم';
      final hardRepeat = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: repeatedCons.join(''),
        config: TrackerConfig.strict(),
      );
      expect(
        hardRepeat
            .where((e) => e.verdict == WordEvaluationVerdict.skipped)
            .map((e) => e.wordId)
            .toList(),
        [3],
      );
      final normalRepeat = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: repeatedCons.join(''),
        config: TrackerConfig.normal(),
      );
      expect(
        normalRepeat.where((e) => e.verdict == WordEvaluationVerdict.skipped),
        isEmpty,
      );

      //    - Single vowel insertion (short_to_long / vowel_ins: 'رaحiiiم') is accepted
      //      even in hard (up to maxVowelEdits) under unified insertion + vowel budget,
      //      while wrong vowel swap ('رaحuuم') still costs more than fast Madd drop ('رaحiم').
      final vowelIns = List<String>.of(fatihah);
      vowelIns[3] = 'رaحiiiم';
      final hardVowelIns = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: vowelIns.join(''),
        config: TrackerConfig.strict(),
      );
      expect(
        hardVowelIns.where((e) => e.verdict == WordEvaluationVerdict.skipped),
        isEmpty,
      );

      final wrongVowel = List<String>.of(fatihah);
      wrongVowel[0] = 'بuسم'; // 1 wrong vowel swap (i -> u)
      wrongVowel[3] = 'رaحuuم'; // 2 wrong vowel swaps (ii -> uu)
      final wrongVowelEvents = _runSequencerWithSurah(
        repo: realRepo,
        surahNumber: 1,
        utterance: wrongVowel.join(''),
        config: TrackerConfig.normal(),
      );
      expect(wrongVowelEvents[0].score, lessThan(hardMaddEvents[0].score));
      expect(wrongVowelEvents[3].score, lessThan(hardMaddEvents[3].score));
    });

    test('holds incomplete trailing vowel/Madd until arrival, next word, or timeout',
        () {
      final words29 = realRepo.getSurahWords(29);
      final int qaluIdx = words29.indexWhere((w) => w.phoneme == 'قaaلuu');
      expect(qaluIdx, greaterThanOrEqualTo(0));
      final String nextConsonant = words29[qaluIdx + 1].phoneme[0];

      final phonemeWords = words29.map((w) => w.phoneme).toList();
      final boundaries = <int>[0];
      for (final p in phonemeWords) {
        boundaries.add(boundaries.last + p.length);
      }

      DictationSequencer createSeq(List<IsolateEvent> out) {
        final seq = DictationSequencer(out.add);
        seq.updateConfig(TrackerConfig.normal());
        seq.setSurahReference(
          SetSurahReferenceCommand(
            fullPhonemes: phonemeWords.join(''),
            boundaries: boundaries,
            surahNumber: 29,
            ayahs: words29.map((w) => w.ayah).toList(),
            wordsInAyah: words29.map((w) => w.wordInAyah).toList(),
            isTajweed: true,
            startGlobalWord: qaluIdx,
            wordRules: words29.map((w) => w.rules).toList(),
            charRuleClasses:
                words29.expand((w) => w.charRuleClasses).toList(),
            wordForms: words29.map((w) => w.alternateForms).toList(),
          ),
        );
        return seq;
      }

      // 1. Mid-word trailing Madd ("قaaل" -> "قaaلuu"): holds then commits full.
      final eventsWait = <IsolateEvent>[];
      final seqWait = createSeq(eventsWait);
      seqWait.syncStream(
        const SyncStreamCommand(
          segmentId: 1,
          asrText: 'قaaل',
          timestamps: [0.10, 0.16, 0.22, 0.28],
          isFinal: false,
          tailSilenceSeconds: 0.0,
        ),
      );
      expect(eventsWait.whereType<WordMatchedEvent>(), isEmpty);

      seqWait.syncStream(
        const SyncStreamCommand(
          segmentId: 1,
          asrText: 'قaaلuu',
          timestamps: [0.10, 0.16, 0.22, 0.28, 0.34, 0.40],
          isFinal: false,
          tailSilenceSeconds: 0.0,
        ),
      );
      final matchedFull = eventsWait.whereType<WordMatchedEvent>().toList();
      expect(matchedFull.length, 1);
      expect(matchedFull.first.cleanAsr, 'قaaلuu');

      // 2. Dropped trailing Madd + next word consonant: commits at 0ms.
      final eventsNext = <IsolateEvent>[];
      final seqNext = createSeq(eventsNext);
      seqNext.syncStream(
        SyncStreamCommand(
          segmentId: 1,
          asrText: 'قaaل$nextConsonant',
          timestamps: const [0.10, 0.16, 0.22, 0.28, 0.36],
          isFinal: false,
          tailSilenceSeconds: 0.0,
        ),
      );
      final matchedNext = eventsNext.whereType<WordMatchedEvent>().toList();
      expect(matchedNext.length, 1);
      expect(matchedNext.first.cleanAsr, 'قaaل');

      // 3. Dropped trailing Madd + silence timeout or isFinal: never gets stuck.
      final eventsTimeout = <IsolateEvent>[];
      final seqTimeout = createSeq(eventsTimeout);
      seqTimeout.syncStream(
        const SyncStreamCommand(
          segmentId: 1,
          asrText: 'قaaل',
          timestamps: [0.10, 0.16, 0.22, 0.28],
          isFinal: false,
          tailSilenceSeconds: 0.70,
        ),
      );
      expect(eventsTimeout.whereType<WordMatchedEvent>().length, 1);

      final eventsFinal = <IsolateEvent>[];
      final seqFinal = createSeq(eventsFinal);
      seqFinal.syncStream(
        const SyncStreamCommand(
          segmentId: 1,
          asrText: 'قaaل',
          timestamps: [0.10, 0.16, 0.22, 0.28],
          isFinal: true,
          tailSilenceSeconds: 0.0,
        ),
      );
      expect(eventsFinal.whereType<WordMatchedEvent>().length, 1);
    });
  });
}
