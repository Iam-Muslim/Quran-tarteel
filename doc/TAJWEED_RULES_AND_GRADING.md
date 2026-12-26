# Tajweed

With `isTajweed: true`, a word with a Tajweed mistake is yellow (`tajweedWarning`), and `event.tajweedErrors` says what was wrong, the most serious first.

## Showing a mistake

```dart
String describe(ReciterError e) {
  switch (e.errorType) {
    case ErrorCategory.normal: // a letter
      return switch (e.speechErrorType) {
        SpeechErrorType.delete => 'Letter left out: ${e.expectedPh}',
        SpeechErrorType.insert => 'Letter added: ${e.predictedPh}',
        SpeechErrorType.replace => 'Read ${e.predictedPh} instead of ${e.expectedPh}',
      };
    case ErrorCategory.tashkeel: // a short vowel
      return 'Wrong vowel: ${e.predictedPh} instead of ${e.expectedPh}';
    case ErrorCategory.tajweed: // a rule
      final rule = e.expectedRule?.ruleType;
      if (rule == TajweedRuleType.qalqalah) return 'Qalqalah is missing';
      final length = e.actualDuration == null
          ? ''
          : ' (${e.actualDuration!.toStringAsFixed(1)} s, about ${e.expectedDuration!.toStringAsFixed(1)} s expected)';
      return e.durationStatus == TajweedDurationStatus.overheld
          ? '${rule?.name} is too long$length'
          : '${rule?.name} is too short$length';
  }
}
```

`expectedPh` and `predictedPh` are sounds ([how they look](SKIPPED_AND_MISMATCH_HANDLING.md#what-cleanasr-looks-like)). `refSpan` says which letters of the word are meant.

**A mistake can arrive late.** A Madd at the end of a word is only over when the next letter is heard. Then the word turns yellow with a second `WordVerdictEvent` (`revision` 2 or more). Always show the newest event of a word.

Tell your users that automatic feedback can be wrong and does not replace a teacher.

## The rules

| `TajweedRuleType` | Id | Rule | Counts (fast / normal / slow) |
| :--- | :---: | :--- | :---: |
| `maddNormal` | 1 | Madd Tabee'i | 2 |
| `maddMonfasel` | 2 | Madd Monfasel | 2 / 4 / 5 |
| `maddMottasel` | 3 | Madd Mottasel | 4 / 4 / 5 |
| `maddMottaselPause` | 4 | Madd Mottasel when stopping | 4 / 4 / 6 |
| `maddAared` | 5 | Madd 'Aared | 2 / 4 / 6 |
| `maddLazem` | 6 | Madd Lazem | 6 |
| `maddLeen` | 7 | Madd Leen | 2 / 4 / 6 |
| `qalqalah` | 8 | Qalqalah | |
| `shaddah` | 9 | Shaddah | |
| `ghunnah` | 10 | Ghunnah, also in ikhfaa, iqlab and idgham | 2 |
| `plainLetter` | 11 | A letter without a rule, held too long | |

Where each rule applies comes from `assets/words_phonemes.json`, also for the other ways to read a word (joined, or stopped on).

## Choosing the speed

`recitationSpeed` decides how long a hold must be. Take the one closest to your users' reading; `normal` is right for most.

Accepted seconds, from the shortest to the longest:

| Rule | `fast` | `normal` | `slow` |
| :--- | :---: | :---: | :---: |
| `maddNormal` | 0.11 – 0.80 | 0.18 – 0.85 | 0.22 – 1.00 |
| `maddMonfasel` | 0.11 – 1.80 | 0.45 – 2.00 | 0.65 – 2.50 |
| `maddMottasel` | 0.35 – 2.20 | 0.45 – 2.50 | 0.65 – 2.80 |
| `maddMottaselPause` | 0.35 – 2.20 | 0.45 – 2.50 | 0.80 – 3.00 |
| `maddAared`, `maddLeen` | 0.11 – 1.80 | 0.45 – 2.20 | 0.80 – 2.50 |
| `maddLazem` | 0.54 – 4.00 | 0.68 – 4.00 | 0.85 – 4.50 |
| `ghunnah` | 0.26 – 1.10 | 0.30 – 1.30 | 0.38 – 1.70 |
| `shaddah` | 0.14 – 0.65 | 0.18 – 0.85 | 0.22 – 1.00 |
| `plainLetter` | up to 0.35 | up to 0.45 | up to 0.60 |

These limits come from real recitation: 4 fast imams, 8 of normal speed, and 3 slow reciters (Al-Husary, Al-Minshawi, Mohammed Ayyub).

## Choosing the checks

All are on by default:

```dart
scorer.updateTajweedConfig(TajweedConfig(
  checkMadd: true,
  checkGhunnah: true,
  checkShaddah: true,
  checkQalqalah: true,
  checkTashkeel: true, // short vowels
  checkLetterSwap: true, // wrong, missing or added letters
  checkPlainLetters: false, // letters without a rule, held too long
  qalqalahTau: TajweedTakeDecoder.resolveValidatedQalqalahTau(model),
));
```

- **`qalqalahTau` always comes from the model**, never a number of your own. Without it there is no Qalqalah check, and `missingCalibrationThreshold` arrives once as an error on `onEvent`.
- **Beginners:** start with Madd and Ghunnah only. Too many yellow words discourage.
- **No Tajweed at all:** `scorer.setTajweedMode(false)`. Words then also appear a little sooner.

## What it cannot do

- **Qalqalah when stopping on the letter:** the model hears one even when it is missing. Inside a phrase the check is reliable.
- **A hold right before a silence:** it is not called too long, because the reader may simply have stopped.
- **Red words** have no Tajweed result.
- It does not check makhraj finely, tafkheem, or the rules of stopping.
