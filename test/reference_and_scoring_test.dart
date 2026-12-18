import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';

/// Builds a minimal valid `words_phonemes.json` payload with 1 surah, 2 ayahs:
/// Ayah 1: word 0 = "بiس", word 1 = "مaa" (Madd Normal ruleId=1 on 'aa')
/// Ayah 2: word 0 = "لaهu"
const String _syntheticJson = '''
{
  "1:1": [
    {"p": "بiس"},
    {
      "p": "مaa",
      "r": [{"id": 1}],
      "c": [0, 1, 1]
    }
  ],
  "1:2": [
    {"p": "لaهu"}
  ]
}
''';

final CalibrationProfile _testCal = CalibrationProfile.tryParseJson(r'''
{
  "format": "quranlab.tajweed-calibration/1",
  "default_context": "c16_l64",
  "contexts": {
    "c16_l64": {
      "fusion": {"heads": ["log_probs", "inter1_log_probs"], "a": {"cons_sub": 0.5, "cons_del": 0.5, "default": 0.8}, "clip": [-30, 30]},
      "word": {"status": "validated", "presets": {"strict": {"tau": 7.0224}, "general": {"tau": 5.5368}, "beginner": {"tau": 3.9759}}}
    }
  }
}
''')!;

void main() {
  group('QuranRepository & words_phonemes.json strict loading', () {
    test('rejects malformed or schema-invalid JSON with QuranTarteelException', () {
      for (final bad in const [
        'not json',
        '[]',
        '{}',
        '{"1:1": [{"p": ""}]}',
        '{"1:1": [{"p": "ب", "r": [{"id": 1}]}]}',
        '{"1:1": [{"p": "ب", "r": [{"id": 99}], "c": [1]}]}',
        '{"1:2": [{"p": "ب"}]}',
      ]) {
        expect(
          () => QuranRepository.fromJsonString(bad),
          throwsA(
            isA<QuranTarteelException>().having(
              (e) => e.code,
              'code',
              QuranTarteelErrorCode.invalidReferenceData,
            ),
          ),
        );
      }
    });

    test('throws uninitialized before load and RangeError on invalid coords', () {
      final emptyRepo = QuranRepository();
      expect(
        () => emptyRepo.getSurah(1),
        throwsA(isA<QuranTarteelException>()),
      );

      final repo = QuranRepository.fromJsonString(_syntheticJson);
      expect(repo.surahCount, 1);
      expect(() => repo.getSurah(2), throwsRangeError);
      expect(() => repo.getVerse(1, 3), throwsRangeError);
      expect(() => repo.getWordGlobalIndex(1, 1, 5), throwsRangeError);

      final ayah1 = repo.getVerse(1, 1);
      expect(ayah1.phonemeWords, ['بiس', 'مaa']);
      expect(ayah1.wordRules[1].single.ruleId, 1);
      expect(ayah1.wordRules[1].single.goldenLen, 2);
      expect(ayah1.wordCharClasses[0], [0, 0, 0]);
      expect(ayah1.wordCharClasses[1], [0, 1, 1]);
    });

    test('rejects duplicate unforced loadJsonString and allows forceReload', () {
      final repo = QuranRepository.fromJsonString(_syntheticJson);

      expect(
        () => repo.loadJsonString(_syntheticJson),
        throwsStateError,
      );

      expect(
        () => repo.loadJsonString(_syntheticJson, forceReload: true),
        returnsNormally,
      );
    });
  });

  group('QuranScorer immediate alignment & Tajweed grading', () {
    test('commits words immediately at live frontier without waiting for next word', () async {
      final repo = QuranRepository.fromJsonString(_syntheticJson);
      final scorer = QuranScorer(
        repository: repo,
        config: TrackerConfig(
          calibration: _testCal,
          tajweed: const TajweedConfig(),
        ),
        isTajweed: true,
      );

      expect(
        () => scorer.setTargetSurah(1),
        throwsA(isA<QuranTarteelException>()),
      );

      await scorer.initialize();
      scorer.setTargetSurah(1);

      final events = <WordMatchedEvent>[];
      final sub = scorer.onWordEvaluated.listen(events.add);

      // Feed word 0 ("بiس") + word 1 ("مaa") with isFinal: false and NO next word.
      scorer.feedTranscript(
        const TranscriptionResult(
          text: 'بiس مaa',
          isFinal: false,
          tokens: ['ب', 'i', 'س', '|', 'م', 'a', 'a'],
          timestamps: [0.10, 0.16, 0.24, 0.28, 0.36, 0.42, 0.48],
          durations: [0.06, 0.04, 0.06, 0.02, 0.06, 0.04, 0.04],
          streamEpoch: 1,
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 80));
      // Both word 0 and word 1 ("مaa") commit immediately without waiting for word 2!
      expect(events.length, 2);
      expect(events[0].wordInAyah, 0);
      expect(events[0].verdict, WordEvaluationVerdict.correct);
      expect(events[1].wordInAyah, 1);
      expect(events[1].verdict, WordEvaluationVerdict.correct);

      // Next word arrives later and also commits cleanly.
      scorer.feedTranscript(
        const TranscriptionResult(
          text: 'بiس مaa لaهu',
          isFinal: true,
          tokens: ['ب', 'i', 'س', '|', 'م', 'a', 'a', '|', 'ل', 'a', 'ه', 'u'],
          timestamps: [
            0.10, 0.16, 0.24, 0.28, 0.36, 0.42, 0.48, 0.72, 0.80, 0.86, 0.94, 1.00,
          ],
          durations: [
            0.06, 0.04, 0.06, 0.02, 0.06, 0.04, 0.04, 0.02, 0.06, 0.04, 0.06, 0.04,
          ],
          streamEpoch: 1,
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(events.length, 3);
      expect(events[2].ayah, 2);
      expect(events[2].wordInAyah, 0);
      expect(events[2].verdict, WordEvaluationVerdict.correct);

      await sub.cancel();
      scorer.dispose();
    });

    test('throws disposed on lifecycle mutators after dispose()', () async {
      final repo = QuranRepository.fromJsonString(_syntheticJson);
      final scorer = QuranScorer(repository: repo);
      await scorer.initialize();
      scorer.dispose();
      // dispose() itself remains idempotent.
      scorer.dispose();

      Matcher throwsDisposed() => throwsA(
            isA<QuranTarteelException>().having(
              (e) => e.code,
              'code',
              QuranTarteelErrorCode.disposed,
            ),
          );

      expect(() => scorer.resetBuffer(), throwsDisposed());
      expect(() => scorer.setTajweedMode(false), throwsDisposed());
      expect(() => scorer.updateConfig(const TrackerConfig()), throwsDisposed());
      expect(
        () => scorer.updateTajweedConfig(const TajweedConfig()),
        throwsDisposed(),
      );
      expect(() => scorer.setTargetSurah(1), throwsDisposed());
      expect(
        () => scorer.feedTranscript(const TranscriptionResult(text: 'بiس')),
        throwsDisposed(),
      );
    });

    test('emits diagnostic logs only when enableDebugLogs is true', () async {
      final repo = QuranRepository.fromJsonString(_syntheticJson);
      final scorer = QuranScorer(
        repository: repo,
        config: TrackerConfig(calibration: _testCal),
        isTajweed: false,
      );
      final logs = <QuranTarteelLog>[];
      final sub = scorer.onLog.listen(logs.add);

      await scorer.initialize();
      scorer.setTargetSurah(1);
      scorer.feedTranscript(
        const TranscriptionResult(
          text: 'بiس',
          isFinal: true,
          tokens: ['ب', 'i', 'س'],
          timestamps: [0.10, 0.16, 0.24],
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(logs, isEmpty);

      // Enable at runtime (mirrors user toggling debug logs in app settings).
      scorer.updateConfig(scorer.config.copyWith(enableDebugLogs: true));
      scorer.jumpToWord(0);
      scorer.feedTranscript(
        const TranscriptionResult(
          text: 'بiس مaa',
          isFinal: true,
          tokens: ['ب', 'i', 'س', '|', 'م', 'a', 'a'],
          timestamps: [0.10, 0.16, 0.24, 0.28, 0.36, 0.42, 0.48],
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(
        logs.any((l) => l.tag == 'Scorer' && l.message.contains('Debug logging enabled')),
        isTrue,
      );
      expect(
        logs.any((l) => l.tag == 'Sequencer' && l.message.contains('Jumped to word 0')),
        isTrue,
      );
      final matchedLog = logs.firstWhere(
        (l) => l.tag == 'Sequencer' && l.message.contains('Matched word 0'),
      );
      expect(matchedLog.message, contains('ref="بiس"'));
      expect(matchedLog.message, contains('asr="بiس"'));
      expect(matchedLog.toString(), startsWith('\x1B[32m'));
      expect(matchedLog.toString(ansi: false), isNot(contains('\x1B[')));

      // Skipped word logs use red color and include unconsumed asrSkipped.
      scorer.jumpToWord(0);
      logs.clear();
      scorer.feedTranscript(
        const TranscriptionResult(
          text: 'فaفa مaa لaهu',
          isFinal: true,
          tokens: ['ف', 'a', 'ف', 'a', '|', 'م', 'a', 'a', '|', 'ل', 'a', 'ه', 'u'],
          timestamps: [
            0.10, 0.14, 0.18, 0.22, 0.26, 0.30, 0.36, 0.42, 0.46, 0.50, 0.54, 0.58, 0.62,
          ],
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));

      final skippedLog = logs.firstWhere(
        (l) => l.tag == 'Sequencer' && l.message.contains('Skipped word 0'),
      );
      expect(skippedLog.message, contains('ref="بiس"'));
      expect(skippedLog.message, contains('asrSkipped="فaفa"'));
      expect(skippedLog.message, contains('asr="مaa"'));
      expect(skippedLog.toString(), startsWith('\x1B[31m'));
      expect(skippedLog.toString(ansi: false), isNot(contains('\x1B[')));

      // Disable again at runtime -> no new logs emitted.
      final int countBeforeDisable = logs.length;
      scorer.updateConfig(scorer.config.copyWith(enableDebugLogs: false));
      scorer.jumpToWord(1);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(logs.length, countBeforeDisable);

      await sub.cancel();
      scorer.dispose();
    });

    test('commits shortened Madd while letting TajweedEngine still flag it',
        () async {
      final repo = QuranRepository.fromJsonString(_syntheticJson);
      final scorer = QuranScorer(
        repository: repo,
        config: TrackerConfig.strict(
          calibration: _testCal,
          enableAutoReanchor: false,
        ),
        isTajweed: true,
      );
      await scorer.initialize();
      scorer.setTargetSurah(1);

      final events = <WordMatchedEvent>[];
      final sub = scorer.onWordEvaluated.listen(events.add);

      // Word 1 has "مaa" (Madd Normal). Reciter shortens Madd to 1 short vowel ("مa", 0.04s).
      // It should commit cleanly, and TajweedEngine still flags the underheld Madd.
      scorer.feedTranscript(
        const TranscriptionResult(
          text: 'بiس مa لaهu',
          isFinal: true,
          tokens: ['ب', 'i', 'س', '|', 'م', 'a', '|', 'ل', 'a', 'ه', 'u'],
          timestamps: [0.10, 0.16, 0.24, 0.28, 0.34, 0.40, 0.44, 0.48, 0.54, 0.60, 0.66],
          durations: [0.06, 0.04, 0.06, 0.02, 0.06, 0.04, 0.02, 0.06, 0.04, 0.06, 0.04],
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(events.length, 3);
      expect(events[1].wordInAyah, 1);
      expect(events[1].verdict, WordEvaluationVerdict.tajweedWarning);

      await sub.cancel();
      scorer.dispose();
    });
  });
}
