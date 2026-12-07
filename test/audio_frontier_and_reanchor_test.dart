import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:quran_tarteel/src/dictation/auto_reanchor.dart';
import 'package:quran_tarteel/src/dictation/sequencer.dart';
import 'package:quran_tarteel/src/dictation/worker.dart';
import 'package:quran_tarteel/src/tajweed/tajweed_engine.dart';

void main() {
  group('HeldFrontierShield & AutoReanchorFinder', () {
    test('holds word ending with Madd at live frontier and releases next word', () {
      const refPhonemes = 'مaa';
      final trace = [
        const PhonemeGroupAlignment(
            opType: AlignmentOp.match, refIdx: 0, predIdx: 0),
        const PhonemeGroupAlignment(
            opType: AlignmentOp.match, refIdx: 1, predIdx: 1),
        const PhonemeGroupAlignment(
            opType: AlignmentOp.match, refIdx: 2, predIdx: 2),
      ];
      const rules = [WordTajweedRule(ruleId: 1, goldenLen: 2)];
      const charClasses = [0, 1, 1];

      final held = HeldFrontierShield.shouldHold(
        trace: trace,
        refPhonemes: refPhonemes,
        refEnd: refPhonemes.length,
        charRuleClasses: charClasses,
        wordRules: rules,
        tajweedConfig: const TajweedConfig(),
        asrCharAnchor: 0,
        segmentTimestamps: const [0.10, 0.14, 0.18],
        segmentCharTokenIndices: const [0, 1, 2],
        segmentTokenStarts: const [0.06, 0.10, 0.14],
        segmentTokenEnds: const [0.10, 0.14, 0.18],
        checkFrontier: true,
      );
      expect(held, isTrue);

      final released = HeldFrontierShield.shouldHold(
        trace: trace,
        refPhonemes: refPhonemes,
        refEnd: refPhonemes.length,
        charRuleClasses: charClasses,
        wordRules: rules,
        tajweedConfig: const TajweedConfig(),
        asrCharAnchor: 0,
        segmentTimestamps: const [0.10, 0.14, 0.18],
        segmentCharTokenIndices: const [0, 1, 2],
        segmentTokenStarts: const [0.06, 0.10, 0.14],
        segmentTokenEnds: const [0.10, 0.14, 0.18],
        checkFrontier: false,
      );
      expect(released, isFalse);
    });

    test('AutoReanchorFinder recovers unique forward jump and blocks Mutashabihat', () {
      final words = ['أaو', 'بiس', 'مaa', 'لaهu', 'قuل', 'هuوaلaهuأaحaد'];
      final full = words.join('');
      final boundaries = <int>[0];
      for (final w in words) {
        boundaries.add(boundaries.last + w.length);
      }

      const config = TrackerConfig(
        enableAutoReanchor: true,
        reanchorStallThreshold: 8,
      );

      final uniqueHit = AutoReanchorFinder.findForwardReanchor(
        rawQuery: 'قuلهuوaلaهuأaحaد',
        fullPhonemes: full,
        wordBoundaries: boundaries,
        wordCount: words.length,
        targetWordCursor: 0,
        config: config,
      );
      expect(uniqueHit, isNotNull);
      expect(uniqueHit!.wordIndex, 4);

      // Duplicated verse passage -> Mutashabihat guard returns null!
      final duplicatedWords = [
        'أaو',
        'قuلأaعuوذu',
        'مaa',
        'تiن',
        'فiق',
        'قuلأaعuوذu',
      ];
      final dupFull = duplicatedWords.join('');
      final dupBoundaries = <int>[0];
      for (final w in duplicatedWords) {
        dupBoundaries.add(dupBoundaries.last + w.length);
      }

      final ambiguousHit = AutoReanchorFinder.findForwardReanchor(
        rawQuery: 'قuلأaعuوذu',
        fullPhonemes: dupFull,
        wordBoundaries: dupBoundaries,
        wordCount: duplicatedWords.length,
        targetWordCursor: 0,
        config: config,
      );
      expect(ambiguousHit, isNull);
    });
  });

  group('DictationSequencer strict reference validation', () {
    test('throws ArgumentError when charRuleClasses is shorter than fullPhonemes', () {
      final seq = DictationSequencer((_) {});
      expect(
        () => seq.setSurahReference(
          const SetSurahReferenceCommand(
            fullPhonemes: 'بiس',
            boundaries: [0, 3],
            surahNumber: 1,
            charRuleClasses: [0, 1], // missing 3rd char class
          ),
        ),
        throwsArgumentError,
      );
    });
  });

  group('DictationSequencer lookahead skip boundary', () {
    test('does not bypass next-word check at last word of ayah when surah continues', () {
      final events = <IsolateEvent>[];
      final seq = DictationSequencer(events.add);
      final words = ['ءiذaa', 'رuجaتi', 'لءaرضu', 'رaجaa', 'وaبuسaتi'];
      final full = words.join('');
      final boundaries = <int>[0];
      for (final w in words) {
        boundaries.add(boundaries.last + w.length);
      }

      seq.setSurahReference(
        SetSurahReferenceCommand(
          fullPhonemes: full,
          boundaries: boundaries,
          surahNumber: 56,
          ayahs: const [4, 4, 4, 4, 5],
          wordsInAyah: const [1, 2, 3, 4, 1],
          wordForms: const [
            [],
            [],
            [],
            ['رaجa'],
            [],
          ],
        ),
      );

      // Utterance matches word 0 ("ءiذaa") and partial word 1 ("رuجa") which
      // also resembles ayah-ending word 3 ("رaجaa" / form "رaجa").
      // Since word 3 is NOT the last word of the surah (word 4 follows in ayah 5),
      // lookahead must NOT skip words 1..2 without word 4 also matching.
      const asr = 'ءiذaaرuجa';
      seq.syncStream(
        SyncStreamCommand(
          asrText: asr,
          timestamps: List<double>.generate(asr.length, (i) => i * 0.1),
        ),
      );

      final wordEvents = events.whereType<WordMatchedEvent>().toList();
      expect(wordEvents.map((e) => e.wordId).toList(), [0]);
      expect(seq.targetWordCursor, 1);

      // Once the next ayah word ("وaبuسaتi") is also present after "رaجa",
      // lookahead confirms word 3 + word 4 and skips words 1..2.
      const asrWithNext = 'ءiذaaرaجaوaبuسaتi';
      seq.syncStream(
        SyncStreamCommand(
          asrText: asrWithNext,
          timestamps: List<double>.generate(asrWithNext.length, (i) => i * 0.1),
        ),
      );

      final allWordEvents = events.whereType<WordMatchedEvent>().toList();
      expect(allWordEvents.map((e) => (e.wordId, e.verdict)).toList(), [
        (0, WordEvaluationVerdict.correct),
        (1, WordEvaluationVerdict.skipped),
        (2, WordEvaluationVerdict.skipped),
        (3, WordEvaluationVerdict.correct),
        (4, WordEvaluationVerdict.correct),
      ]);
    });

    test('bypasses next-word check at last word of surah', () {
      final events = <IsolateEvent>[];
      final seq = DictationSequencer(events.add);
      final words = ['ءiذaa', 'رuجaتi', 'لءaرضu', 'رaجaa'];
      final full = words.join('');
      final boundaries = <int>[0];
      for (final w in words) {
        boundaries.add(boundaries.last + w.length);
      }

      seq.setSurahReference(
        SetSurahReferenceCommand(
          fullPhonemes: full,
          boundaries: boundaries,
          surahNumber: 56,
          ayahs: const [4, 4, 4, 4],
          wordsInAyah: const [1, 2, 3, 4],
        ),
      );

      const asr = 'ءiذaaرaجaa';
      seq.syncStream(
        SyncStreamCommand(
          asrText: asr,
          timestamps: List<double>.generate(asr.length, (i) => i * 0.1),
        ),
      );

      final wordEvents = events.whereType<WordMatchedEvent>().toList();
      expect(wordEvents.map((e) => (e.wordId, e.verdict)).toList(), [
        (0, WordEvaluationVerdict.correct),
        (1, WordEvaluationVerdict.skipped),
        (2, WordEvaluationVerdict.skipped),
        (3, WordEvaluationVerdict.correct),
      ]);
    });
  });
}
