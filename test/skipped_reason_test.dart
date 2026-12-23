import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/scoring.dart';

import 'sequencer_harness.dart';

void main() {
  const strict = TrackerConfig(matchingStrictness: MatchingStrictness.strict);
  const general = TrackerConfig(matchingStrictness: MatchingStrictness.general);

  WordVerdictEvent verdictOf(SequencerHarness h, int wordIndex) =>
      h.verdicts.lastWhere((v) => v.wordIndex == wordIndex);

  test('pure skipped word reports SkipReason.skipped and empty cleanAsr', () {
    final h = SequencerHarness.fromWords(
      ['فaكaaنa', 'لaهu', 'رaسuuلu', 'لaaهi'],
      config: general,
    );
    h.feed('فaكaaنaرaسuuلuلaaهi');

    final v = verdictOf(h, 1);
    expect(v.verdict, WordEvaluationVerdict.skipped);
    expect(v.isStructuralSkip, isTrue);
    expect(v.skipReason, SkipReason.skipped);
    expect(v.cleanAsr, '');
    expect(v.expectedPhonemes, 'لaهu');
    expect(v.tajweedErrors, isNull);
    expect(verdictOf(h, 0).skipReason, isNull);
  });

  test('multi-word skip marks all skipped words as SkipReason.skipped', () {
    final h = SequencerHarness.fromWords(
      ['لمuصaوiرu', 'لaهu', 'لءaسمaaءu', 'لحuسنaa', 'يuسaبiحu', 'لaهuu'],
      config: general,
    );
    h.feed('لمuصaوiرuيuسaبiحuلaهuu');

    final expected = ['لaهu', 'لءaسمaaءu', 'لحuسنaa'];
    for (int i = 0; i < expected.length; i++) {
      final v = verdictOf(h, i + 1);
      expect(v.verdict, WordEvaluationVerdict.skipped);
      expect(v.isStructuralSkip, isTrue);
      expect(v.skipReason, SkipReason.skipped);
      expect(v.cleanAsr, '');
      expect(v.expectedPhonemes, expected[i]);
      expect(v.tajweedErrors, isNull);
    }
  });

  test('consonant replace reports mismatch with raw cleanAsr', () {
    final h = SequencerHarness.fromWords(
      ['قaدaمaت', 'لiغaدi', 'وaتaقu', 'لaaهa'],
      config: general,
    );
    h.feed('قaدaمaتلiغaضiuوaتaقuلaaهa');

    final v = verdictOf(h, 1);
    expect(v.verdict, WordEvaluationVerdict.skipped);
    expect(v.isStructuralSkip, isTrue);
    expect(v.skipReason, SkipReason.mismatch);
    expect(v.cleanAsr, 'لiغaضiu');
    expect(v.expectedPhonemes, 'لiغaدi');
    expect(v.tajweedErrors, isNull);
  });

  test('consonant delete reports mismatch with raw cleanAsr', () {
    final h = SequencerHarness.fromWords(
      ['قaدaمaت', 'وaلaa', 'تaكuuنuu', 'كaلaذiiنa'],
      config: general,
    );
    h.feed('قaدaمaتaلaaتaكuuنuuكaلaذiiنa');

    final v = verdictOf(h, 1);
    expect(v.verdict, WordEvaluationVerdict.skipped);
    expect(v.isStructuralSkip, isTrue);
    expect(v.skipReason, SkipReason.mismatch);
    expect(v.cleanAsr, 'aلaa');
    expect(v.expectedPhonemes, 'وaلaa');
    expect(v.tajweedErrors, isNull);
  });

  test('strict vowel swap reports mismatch with raw cleanAsr', () {
    final h = SequencerHarness.fromWords(
      ['قaدaمaت', 'مuسلiمuuن', 'وaتaقu', 'لaaهa'],
      config: strict,
    );
    h.feed('قaدaمaتمuسلiمiiنوaتaقuلaaهa');

    final v = verdictOf(h, 1);
    expect(v.verdict, WordEvaluationVerdict.skipped);
    expect(v.isStructuralSkip, isTrue);
    expect(v.skipReason, SkipReason.mismatch);
    expect(v.cleanAsr, 'مuسلiمiiن');
    expect(v.expectedPhonemes, 'مuسلiمuuن');
    expect(v.tajweedErrors, isNull);
  });

  test('strict terminal vowel drop reports mismatch with raw cleanAsr', () {
    final h = SequencerHarness.fromWords(
      ['فaكaaنa', 'عaلaa', 'وaتaقu', 'لaaهa'],
      config: strict,
    );
    h.feed('فaكaaنaعaلوaتaقuلaaهa');

    final v = verdictOf(h, 1);
    expect(v.verdict, WordEvaluationVerdict.skipped);
    expect(v.isStructuralSkip, isTrue);
    expect(v.skipReason, SkipReason.mismatch);
    expect(v.cleanAsr, 'عaل');
    expect(v.expectedPhonemes, 'عaلaa');
    expect(v.tajweedErrors, isNull);
  });

  test('mismatch reason and raw cleanAsr are emitted when isTajweed is true', () {
    final h = SequencerHarness.fromWords(
      ['قaدaمaت', 'لiغaدi', 'وaتaقu', 'لaaهa'],
      isTajweed: true,
      config: const TrackerConfig(
        matchingStrictness: MatchingStrictness.general,
        tajweed: TajweedConfig(
          checkMadd: false,
          checkTashkeel: false,
          checkGhunnah: false,
          checkShaddah: false,
          checkQalqalah: false,
          checkLetterSwap: false,
          checkPlainLetters: false,
        ),
      ),
    );
    h.feed('قaدaمaتلiغaضiuوaتaقuلaaهa');

    final v = verdictOf(h, 1);
    expect(v.verdict, WordEvaluationVerdict.skipped);
    expect(v.isStructuralSkip, isTrue);
    expect(v.skipReason, SkipReason.mismatch);
    expect(v.cleanAsr, 'لiغaضiu');
    expect(v.expectedPhonemes, 'لiغaدi');
    expect(v.tajweedErrors, isNull);
  });
}
