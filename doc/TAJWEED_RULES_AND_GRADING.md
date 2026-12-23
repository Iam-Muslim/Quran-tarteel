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
| `maddNormal` (1) | `0.075 / 0.240 / 0.600` | `0.150 / 0.300 / 0.700` | `0.180 / 0.360 / 0.850` |
| `maddMonfasel` (2) | `0.180 / 0.240 / 0.800` | `0.450 / 0.600 / 1.400` | `0.650 / 0.900 / 1.800` |
| `maddMottasel` (3) | `0.350 / 0.480 / 1.200` | `0.450 / 0.600 / 1.500` | `0.650 / 0.900 / 1.800` |
| `maddMottaselPause` (4) | `0.350 / 0.480 / 1.800` | `0.450 / 0.600 / 2.000` | `0.800 / 1.080 / 2.500` |
| `maddAared` (5), `maddLeen` (7) | `0.120 / 0.240 / 1.800` | `0.300 / 0.600 / 2.200` | `0.500 / 1.080 / 2.500` |
| `maddLazem` (6) | `0.540 / 0.720 / 4.000` | `0.680 / 0.900 / 4.000` | `0.850 / 1.080 / 4.500` |
| `ghunnah` (10) | `0.180 / 0.240 / 0.850` | `0.225 / 0.300 / 0.850` | `0.270 / 0.360 / 1.600` |
| `shaddah` (9) | `0.140 / 0.200 / 0.650` | `0.160 / 0.220 / 0.850` | `0.190 / 0.260 / 1.000` |
| `plainLetter` (11) | `0.000 / 0.080 / 0.350` | `0.000 / 0.120 / 0.450` | `0.000 / 0.160 / 0.600` |
| `qalqalah` (8) duration table | `0.040 / 0.120 / 0.350` *(all speeds)* | — | — |

Status outcome:
- `measuredSeconds < minSeconds` -> `TajweedDurationStatus.underheld`
- `measuredSeconds > maxSeconds` -> `TajweedDurationStatus.overheld`
- Otherwise -> `TajweedDurationStatus.valid`

---

## 3. How Grading Works Under the Hood

### Active Model Heads
`TajweedTakeDecoder` strictly uses 3 model outputs (`TajweedTakeDecoder.activeHeads`):
1. **`log_probs`**: Decoded CTC tokens, `firstMs`/`lastMs` timings, and `topK` alternative character probabilities (`altProbs`) used for acoustic confusion tolerance.
2. **`attr_qalqalah`**: 3-class frame probabilities; `extractTokenQalqalah` averages `at(f, 1) + at(f, 2)` across a fixed `240 ms` window (`max(1, 240 ~/ frameMs)` frames, i.e. 12 frames at 20 ms/frame) starting at `((token.lastMs + baseFrameMs) ~/ frameMs) + 2`. If the window is incomplete or has any uncovered frame gap, it returns `score: null` and `isComplete: false`.
3. **`conf`**: Requested in `activeHeads` / `wordOnlyHeads` by the SDK, not stored on `TokenNeuralAcoustics` and not used in `TajweedEngine` grading or `QuranDictationMatcher` gating.

### Bidirectional CTC Blank Attribution (`SpanDurationCalculator`)
CTC collapses held sounds into brief emission spikes surrounded by `<blk>` frames (`>= 0.040 s` gaps):
- **Madd (`1..7`):** `baseDuration + _shareGap(rawAfter)`, with `maxGap = 2.50 s` for `ruleId` in `{4, 5, 6, 7}` and `1.25 s` otherwise.
- **Shaddah (`9`) & Ghunnah (`10`):** Captures both preceding closure/transition (`_closureGap`, `< 1.25 s`) and trailing prolongation (`_continuationGap`, `< 1.25 s`):
  `baseDuration + min(1.25, beforeShare + afterShare)`.
- **Adjacent held spans:** Shared gaps are split proportionally to each span's `targetSeconds` via `_shareGap`.
- **Word-end Waqf pause & live frontier (`nullOnPause: true`):** If a word-ending held span is followed by a gap `>= maxGap` (silence/pause after word), or has no following token and `< 0.040 s` elapsed since token end at a live frontier, duration returns `null` rather than failing the user.
- **Multi-char CTC tokens (`aa`, `ii`, `uu`):** Both characters share the same `charTokenIndices` entry, so `touchedTokens` (`Set<int>`) counts each token's duration once.

### Direct Word Commit & Per-Span Grading (`DictationSequencer` + `TajweedEngine`)
`DictationSequencer` commits matched words directly once `QuranDictationMatcher` / `VariantWordMatcher` accepts `cursor`, then calls `TajweedEngine.evaluateWord(...)` only when `isTajweed && config.tajweed.isAnyCheckEnabled`:
1. **Letter presence / swap (early return per span only):** Missing sounds emit `tajweed/delete` (when the span's rule is enabled) or `normal/delete`. Swapped/extra/missing consonants emit `normal/replace`, `delete`, or `insert` and return immediately for **that span only** (skipping duration/Qalqalah/tashkeel on that letter while remaining spans in the word are still graded). Consecutive CTC consonant repeats (`تت`) collapse via `_uniqueConsonants`, while vowel-separated repeats (`تaت`) stay distinct.
2. **Duration check:** Evaluates Madd (`1..7`), Ghunnah (`10`), Shaddah (`9`), and plain letters (`11`) when `spanDuration != null`.
3. **Qalqalah burst check:** Independent of duration for active non-Madd Qalqalah spans (`8`, and combined Shaddah+Qalqalah).
4. **Tashkeel check:** Compares extracted vowels, ignoring pure terminal vowel drops at `wordRefEnd` and length-only differences on Madd spans (`sameMaddVowelOnly`, e.g. `aa` -> `a`, which are handled by step 2).

### Qalqalah Burst Grading & Pending `revision: 2`
When `TajweedConfig.checkQalqalah` is `true` and a span has `isQalqalah`:
- `TajweedConfig.qalqalahTau` is **required** — if `null`, `TajweedEngine` throws `QuranTarteelException(QuranTarteelErrorCode.missingCalibrationThreshold)`.
- Retrieve it from the loaded SDK model via `TajweedTakeDecoder.resolveValidatedQalqalahTau(model)`.
- If the Qalqalah window is incomplete (`!isQalqalahComplete`) without a frame gap, `TajweedEngine` abstains on commit and records a `PendingQalqalahSite`; `DictationSequencer` re-checks it as subsequent chunks arrive and emits a `WordVerdictEvent` with `revision: 2` (`tajweedWarning`) if `qalqalahScore < qalqalahTau`. (On a frame gap or buffer trim/lookback invalidation, the pending site is dropped.)
- Emits a `ReciterError` (`errorType: ErrorCategory.tajweed`, `expectedRule: QalqalahRule`) if `spanAcoustics.qalqalahScore < effectiveTau`.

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
| `qalqalahTau` | `null` | Required calibrated `attr_qalqalah` threshold from `model.calibration`; throws `missingCalibrationThreshold` if `null` when an active Qalqalah span is graded. |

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
