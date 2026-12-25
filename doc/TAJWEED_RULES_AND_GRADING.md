# Tajweed Rules, Acoustic Timing & Grading Guide

## 1. Rule Taxonomy (`words_phonemes.json` Single Source of Truth)

Tajweed sites are read exclusively from `words_phonemes.json` (`WordTajweedRule` and per-character `charRuleClasses` in `QuranVerse` / `ComposedWord`). Nothing is hardcoded by phoneme letter in Dart.

| `ruleId` | `TajweedRuleType` | Model / Description | Canonical `goldenLen` |
| :---: | :--- | :--- | :---: |
| `1` | `maddNormal` | Madd Tabee'i (`MaddRule`) | `2` harakat |
| `2` | `maddMonfasel` | Madd Ja'iz Monfasel (`MaddRule`) | `2 / 4 / 5` (by speed) |
| `3` | `maddMottasel` | Madd Wajib Mottasel (`MaddRule`) | `4 / 4 / 5` (by speed) |
| `4` | `maddMottaselPause` | Madd Wajib Mottasel on Waqf (`MaddRule`) | `4 / 4 / 6` (by speed) |
| `5` | `maddAared` | Madd 'Arid lis-Sukoon (`MaddRule`) | `2 / 4 / 6` (by speed) |
| `6` | `maddLazem` | Madd Lazem (`MaddRule`) | `6` harakat |
| `7` | `maddLeen` | Madd Leen (`MaddRule`) | `2 / 4 / 6` (by speed) |
| `8` | `qalqalah` | Qalqalah burst (`QalqalahRule`: `level` `1` sughra, `2` kubra) | `1` |
| `9` | `shaddah` | Gemination (`ShaddahRule`) | `1.5` |
| `10` | `ghunnah` | Nasalization (`MushaddadGhunnahRule`: `ghunnaExpected` `2` mushaddad, `3` ikhfaa/iqlab, `4` idgham) | `2` |
| `11` | `plainLetter` | Plain non-tajweed consonant span (`PlainLetterRule`) | `0` |

Note on unknown rule IDs: `TajweedRuleType.fromId` and `TajweedRuleFactory.instantiateFromId` throw `ArgumentError` on IDs outside `1..11`.

Note on Qalqalah suppression at Wasl: if `buildWordSpans` sees a `qalqalah` span immediately followed within the same word by a phonetic vowel (`PhoneticSymbols.isVowelChar`), Qalqalah is marked inactive (`isQalqalah: false`) because the consonant is vocalized, not sakin.

---

## 2. Calibrated Acoustic Thresholds (`TajweedDurationStatus`)

Each `TajweedRule` evaluates measured duration in seconds against `AcousticThreshold(minSeconds, targetSeconds, maxSeconds)` selected by `TrackerConfig.recitationSpeed`:

| Rule | `fast` (`min` / `target` / `max` s) | `normal` (`min` / `target` / `max` s) | `slow` (`min` / `target` / `max` s) |
| :--- | :--- | :--- | :--- |
| `maddNormal` (1) | `0.110 / 0.240 / 0.800` | `0.180 / 0.300 / 0.850` | `0.220 / 0.360 / 1.000` |
| `maddMonfasel` (2) | `0.110 / 0.240 / 1.800` | `0.450 / 0.600 / 2.000` | `0.650 / 0.900 / 2.500` |
| `maddMottasel` (3) | `0.350 / 0.480 / 2.200` | `0.450 / 0.600 / 2.500` | `0.650 / 0.900 / 2.800` |
| `maddMottaselPause` (4) | `0.350 / 0.480 / 2.200` | `0.450 / 0.600 / 2.500` | `0.800 / 1.080 / 3.000` |
| `maddAared` (5), `maddLeen` (7) | `0.110 / 0.240 / 1.800` | `0.450 / 0.600 / 2.200` | `0.800 / 1.080 / 2.500` |
| `maddLazem` (6) | `0.540 / 0.720 / 4.000` | `0.680 / 0.900 / 4.000` | `0.850 / 1.080 / 4.500` |
| `ghunnah` (10) | `0.260 / 0.360 / 1.100` | `0.300 / 0.450 / 1.300` | `0.380 / 0.600 / 1.700` |
| `shaddah` (9) | `0.140 / 0.200 / 0.650` | `0.180 / 0.280 / 0.850` | `0.220 / 0.360 / 1.000` |
| `plainLetter` (11) | `0.000 / 0.080 / 0.350` | `0.000 / 0.120 / 0.450` | `0.000 / 0.160 / 0.600` |
| `qalqalah` (8) duration table | `0.040 / 0.120 / 0.350` *(all speeds)* | — | — |

The limits of each speed were set from real reciters of that speed run through the model: 4 fast imams, 8 of normal speed, and 3 slow ones (Al-Husary, Al-Minshawi, Mohammed Ayyub). Aared and leen are held 2 counts in `fast`, 4 in `normal` and 6 in `slow`, so two counts pass in `fast` only. The longest holds of `normal` sit just above nearly all of Al-Husary's.

Status outcome:
- `measuredSeconds < minSeconds` -> `TajweedDurationStatus.underheld`
- `measuredSeconds > maxSeconds` -> `TajweedDurationStatus.overheld`
- Otherwise -> `TajweedDurationStatus.valid`

---

## 3. How Grading Works Under the Hood

### Active Model Heads
`TajweedTakeDecoder` strictly uses 3 model outputs (`TajweedTakeDecoder.activeHeads`):
1. **`log_probs`**: Decoded CTC tokens, `firstMs`/`lastMs` timings, and `topK` alternative character probabilities (`altProbs`) used for acoustic confusion tolerance.
2. **`attr_qalqalah`**: 3-class frame probabilities; `extractTokenQalqalah` averages `at(f, 1) + at(f, 2)` over the loudest `240 ms` window (12 frames at 20 ms/frame) that starts from `0` to `240 ms` after the token's spike. The burst follows the spike at no fixed distance, so a fixed window often misses it. If the frames are incomplete or have a gap, it returns `score: null` and `isComplete: false`.
3. **`conf`**: Requested in `activeHeads` / `wordOnlyHeads` by the SDK, not stored on `TokenNeuralAcoustics` and not used in `TajweedEngine` grading or `QuranDictationMatcher` gating.

### Measuring a Hold (`SpanDurationCalculator`)
CTC writes a held sound as a brief spike surrounded by `<blk>` frames, so the length is the spike plus the gaps that belong to it:
- **Long vowels:** the spike opens the hold, so the gap after it counts.
- **Held consonants (Shaddah, Ghunnah, Leen):** the spike sits inside the hold, so the gaps on both sides count.
- **Adjacent held sounds:** `_shareGap` splits the gap between them by `targetSeconds`; what is left over once the second has its own belongs to the first.
- **Plain letters:** a vowel owns the gap after it unless a vowelless letter follows, whose own sound fills that gap.
- **Unknown holds (`null`, not graded):** no letter was heard after the sound yet, or none before a held consonant that opens the take, or the sound ends its word, lasts past its rule's maximum, and is followed by a silent chunk (`speech: false`) or by the end of the ayah, where the reciter may have stopped.
- **Multi-char CTC tokens (`aa`, `ii`, `uu`):** Both characters share the same `charTokenIndices` entry, so `touchedTokens` (`Set<int>`) counts each token once.

### Direct Word Commit & Per-Span Grading (`DictationSequencer` + `TajweedEngine`)
`DictationSequencer` commits matched words directly once `QuranDictationMatcher` / `VariantWordMatcher` accepts `cursor` (a word that ends with a Monfasel waits for the next letter or a silent chunk, which end its Madd), then calls `TajweedEngine.evaluateWord(...)` only when `isTajweed && config.tajweed.isAnyCheckEnabled`:
1. **Letter presence / swap (early return per span only):** Missing sounds emit `tajweed/delete` (when the span's rule is enabled) or `normal/delete`. Swapped/extra/missing consonants emit `normal/replace`, `delete`, or `insert` and return immediately for **that span only** (skipping duration/Qalqalah/tashkeel on that letter while remaining spans in the word are still graded). Consecutive CTC consonant repeats (`تت`) collapse via `_uniqueConsonants`, while vowel-separated repeats (`تaت`) stay distinct.
2. **Duration check:** Evaluates Madd (`1..7`), Ghunnah (`10`), Shaddah (`9`), and plain letters (`11`) when `spanDuration != null`.
3. **Qalqalah burst check:** Independent of duration for active non-Madd Qalqalah spans (`8`, and combined Shaddah+Qalqalah).
4. **Tashkeel check:** Compares extracted vowels, ignoring pure terminal vowel drops at `wordRefEnd` and length-only differences on Madd spans (`sameMaddVowelOnly`, e.g. `aa` -> `a`, which are handled by step 2).

### Undecided Checks & `revision`
A held sound that ends a word is known once the next letter is heard, and a Qalqalah burst once its frames are complete. Such a word is committed at once with what is known; `DictationSequencer` grades it again on every sync and emits another `WordVerdictEvent` with `revision: 2` (`tajweedWarning`) if an error shows up, and with `3` or more for each later one. Lookback and a new segment drop the waiting word; buffer trimming keeps it.

### Qalqalah Burst Grading
When `TajweedConfig.checkQalqalah` is `true` and a span has `isQalqalah`:
- `TajweedConfig.qalqalahTau` is **required** — if `null`, the first word with a Qalqalah puts `QuranTarteelException(QuranTarteelErrorCode.missingCalibrationThreshold)` on `onEvent` as an error, and every other check goes on without the Qalqalah one.
- Retrieve it from the loaded SDK model via `TajweedTakeDecoder.resolveValidatedQalqalahTau(model)`.
- Emits a `ReciterError` (`errorType: ErrorCategory.tajweed`, `expectedRule: QalqalahRule`) if `qalqalahScore < qalqalahTau`.
- **Model limit:** when the reciter stops on the letter, the model scores a burst even if the echo is silenced, so a missing Qalqalah is reliably caught only inside a phrase.

---

## 4. `TajweedConfig` Rule Toggles

All checks default to `true`; call `scorer.setTajweedMode(false)` or set all 7 flags to `false` for word-tracking only:

| Flag | Default | Controls |
| :--- | :---: | :--- |
| `checkMadd` | `true` | Duration grading & missing held-sound grading on rules `1..7`. |
| `checkTashkeel` | `true` | Short vowel (`a`, `i`, `u`) mismatches (`ErrorCategory.tashkeel`), skipping pure terminal vowel drops (common at Waqf). |
| `checkGhunnah` | `true` | Duration & missing-sound grading on rule `10`. |
| `checkShaddah` | `true` | Duration & missing-sound grading on rule `9`. |
| `checkQalqalah` | `true` | Neural burst grading via `attr_qalqalah` vs `qalqalahTau` on rule `8`. |
| `checkLetterSwap` | `true` | Consonant deletion/replacement errors (`ErrorCategory.normal`) within matched words. |
| `checkPlainLetters` | `true` | Duration overhold/underhold on non-tajweed `plainLetter` (`11`) spans. |
| `qalqalahTau` | `null` | Required calibrated `attr_qalqalah` threshold from `model.calibration`; reports `missingCalibrationThreshold` if `null` when an active Qalqalah span is graded. |

---

## 5. Interpreting `WordPlacementEvent`, `WordVerdictEvent` & `ReciterError`

`scorer.onEvent` emits ordered `RecitationEvent`s: `WordPlacementEvent` advances the cursor without carrying a verdict, and `WordVerdictEvent` delivers the grading result for that word attempt without moving the cursor:

| `WordEvaluationVerdict` | Meaning |
| :--- | :--- |
| `correct` | Matched within `MatchingPolicy` and passed enabled Tajweed checks. |
| `tajweedWarning` | Word recognized (cursor advances), with 1+ diagnostics in `tajweedErrors`. |
| `skipped` | Word skipped during forward lookahead. Sets `isStructuralSkip: true`, `skipReason` (`SkipReason.skipped` or `SkipReason.mismatch`), raw tj3 `cleanAsr`, and `tajweedErrors: null` — see [SKIPPED_AND_MISMATCH_HANDLING.md](SKIPPED_AND_MISMATCH_HANDLING.md). |

Inside `event.tajweedErrors` (`List<ReciterError>?`), errors are sorted by `priority` (`0..6`) and deduplicated:
- **Priority `0` (`ErrorCategory.normal`):** Consonant deletion/swap (`SpeechErrorType.delete` / `replace`).
- **Priority `1` (`ErrorCategory.tashkeel`):** Short vowel error (`delete` / `replace`).
- **Priority `2..5` (`ErrorCategory.tajweed`):**
  - `2`: Madd (`1..7`) — `durationStatus` (`underheld` / `overheld`), plus `expectedDuration` & `actualDuration` in seconds.
  - `3`: Ghunnah (`10`)
  - `4`: Shaddah (`9`)
  - `5`: Qalqalah (`8`) — `durationStatus: underheld` when `qalqalahScore < qalqalahTau`.
- **Priority `6`:** Other / `plainLetter` overhold (`ErrorCategory.tajweed`).
