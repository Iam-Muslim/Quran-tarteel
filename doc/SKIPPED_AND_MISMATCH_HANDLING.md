# Skipped & Mismatch Word Handling Guide

This guide explains what `quran_tarteel` emits on red (`WordEvaluationVerdict.skipped`) words, how consumer apps should display or map a `mismatch`, and when to choose `MatchingStrictness.strict` vs `MatchingStrictness.general`.

---

## 1. Event Contract (`WordPlacementEvent` vs `WordVerdictEvent`)

`QuranScorer.onEvent` emits two distinct word events per word:

- **`WordPlacementEvent`** — moves the active Mushaf cursor (`wordIndex`, `trackId`, `wordGeneration`). Contains no verdict.
- **`WordVerdictEvent`** — sets the grading state for a word (never moves the cursor):
  - `verdict`: `WordEvaluationVerdict.correct`, `WordEvaluationVerdict.tajweedWarning`, or `WordEvaluationVerdict.skipped`
  - `isStructuralSkip`: `true` when the word was skipped during forward lookahead
  - `skipReason`: `SkipReason?` (exported from `package:quran_tarteel/scoring.dart` and `quran_tarteel.dart`)
  - `cleanAsr`: raw **tj3 phoneme string** consumed or skipped for this word
  - `expectedPhonemes`: expected reference tj3 phoneme string from `assets/words_phonemes.json`
  - `tajweedErrors`: `List<ReciterError>?` (populated on matched words when `isTajweed: true` and errors are found; **`null` on skipped words**)

### What Red (`WordEvaluationVerdict.skipped`) Words Return

`skipReason` is set on every `WordEvaluationVerdict.skipped` event regardless of whether `isTajweed` is `true` or `false` (and independent of individual `TajweedConfig` toggles):

| Case | `verdict` | `isStructuralSkip` | `skipReason` | `cleanAsr` | `expectedPhonemes` | `tajweedErrors` |
| :--- | :--- | :---: | :--- | :--- | :--- | :---: |
| Matched (`correct` / `tajweedWarning`) | `correct` / `tajweedWarning` | `false` | `null` | matched tj3 slice | reference tj3 | `List<ReciterError>?` |
| Truly skipped (no unconsumed ASR left) | `skipped` | `true` | `SkipReason.skipped` | `''` | reference tj3 | `null` |
| Recited something that failed matching | `skipped` | `true` | `SkipReason.mismatch` | skipped tj3 slice (e.g. `لiغaضiu`, `مuسلiمiiن`) | reference tj3 | `null` |

> **Why `tajweedErrors` is `null` on skipped words:** `quran_tarteel` intentionally keeps the scoring core minimal and passes the raw unaligned phoneme slice (`cleanAsr`) directly to the consumer app. The package does not run a second alignment or synthesize fake Arabic spellings inside the engine.

### Multi-Word Skip Behavior

When the reciter jumps over multiple words in one lookahead (for example, skipping words `w`, `w+1`, and `w+2` before anchoring on `w+3`):
- Only the **first** skipped word (`w`) receives the unconsumed ASR gap slice (`cleanAsr`). If that gap is non-empty, `w` reports `SkipReason.mismatch`; otherwise it reports `SkipReason.skipped`.
- Every **subsequent** skipped word (`w+1`, `w+2`) receives `cleanAsr: ''` and `skipReason: SkipReason.skipped`.

If your app displays a single summary for a contiguous skipped run, group consecutive `skipped` events and inspect `cleanAsr` on the first event in the run.

---

## 2. Minimal Consumer Example

```dart
scorer.onEvent.listen((RecitationEvent event) {
  switch (event) {
    case WordPlacementEvent():
      final key = scorer.keyOf(event.wordIndex, trackId: event.trackId);
      // Move cursor to (key.surah, key.ayah, key.word) — 1-based.
    case WordVerdictEvent():
      final key = scorer.keyOf(event.wordIndex, trackId: event.trackId);
      if (key == null) return;

      if (event.verdict == WordEvaluationVerdict.skipped) {
        if (event.skipReason == SkipReason.skipped) {
          // Word was skipped (no ASR phonemes left before the next anchor).
          // Highlight the expected Uthmani word in red as "skipped".
        } else if (event.skipReason == SkipReason.mismatch) {
          // User recited phonemes that did not match this word.
          // event.cleanAsr = raw tj3 phonemes (e.g. "لiغaضiu")
          // event.expectedPhonemes = expected tj3 phonemes (e.g. "لiغaدi")
          showMismatch(
            wordKey: key,
            expectedPhonemes: event.expectedPhonemes,
            heardPhonemes: event.cleanAsr,
          );
        }
      } else {
        // Matched word: event.verdict is correct or tajweedWarning.
        // event.skipReason is always null here.
        // Inspect event.tajweedErrors when isTajweed is true.
      }
    case AyahCompletedEvent():
    case TrackCompletedEvent():
    case AutoReanchorEvent():
      break;
  }
});
```

---

## 3. How to Handle and Map `SkipReason.mismatch` in Your App

`event.cleanAsr` is **raw tj3 phonetic tokens**, not Uthmani Arabic script:
- Consonants are Arabic characters (e.g., `ل`, `غ`, `ض`, `م`, `س`, `ن`).
- Vowels/madd are Latin markers (`a`, `i`, `u` for short harakat; `aa`, `ii`, `uu` for madd).
- Because it comes from a streaming CTC model, it may contain partial fragments, ASR substitutions, extra noise letters, or multiple merged tokens when the reciter tripped or restarted.

### Recommended UX (Standard Across Quran Apps)

1. **Always highlight the expected Uthmani word in red** (the same pattern used by Tarteel AI: expected word marked red with an optional subtle underline/indicator, tappable for details). Never replace the Mushaf text itself with raw phonemes.
2. **Label `skipped` vs `mismatch` clearly** in your word-detail sheet or tooltip:
   - `SkipReason.skipped` → *"Skipped / missed word"*
   - `SkipReason.mismatch` → *"Recited differently"* (and optionally show the diff details below)

### Three Ways to Map `cleanAsr` (Pick What Fits Your App)

#### Option A — Expected-Word Highlight + Reason Label (Simplest & Safest)
Display the expected Uthmani word in red with *"Skipped"* vs *"Mismatch"*. Zero risk of showing misleading guessed words when ASR is noisy.

#### Option B — Phoneme Diff Against `expectedPhonemes` (Best for Per-Letter/Vowel Feedback)
Align `event.cleanAsr` against `event.expectedPhonemes` in your app using standard Levenshtein/Needleman-Wunsch DP:
- Compare **consonant tokens** separately from **vowel tokens** (`a`/`i`/`u`/`aa`/`ii`/`uu`).
- Surface which expected position was replaced, deleted, or had an extra sound (e.g., `دi` vs `ضiu` → consonant mismatch; `مuu` vs `مii` → vowel mismatch).
- For user-facing display, convert tj3 vowels (`a`/`i`/`u` → fatha/kasra/damma; `aa`/`ii`/`uu` → alif/ya/waw madd) only as an annotation on top of the expected word, or show the phoneme pair in a debug/teacher view.
- If the edit distance is very large relative to `expectedPhonemes.length` (e.g., user spoke unrelated words or heavy noise), fall back to Option A (*"Mismatch / unclear recitation"*) rather than highlighting every letter as a single-letter typo.

#### Option C — Optional Vocabulary Lookup Against `assets/words_phonemes.json` (Only With a Tight Threshold)
If you want to tell a user *"You said `<wrong Quran word>` instead of `<expected word>`"* (e.g., `مuسلiمiiن` → **مُسْلِمِينَ**, or `قaaلa` → **قَالَ** vs `كaaنa` → **كَانَ**):
1. Build a lookup map from the bundled `words_phonemes.json` phoneme strings to their Uthmani word text.
2. First check for an **exact match** on `event.cleanAsr`.
3. Only if exact lookup fails, allow a **tight nearest-neighbor match** (for example, ≤ 1 edit on short words, normalized distance strictly capped) — and **prefer candidates near the current ayah/surah** when ambiguous.
4. **Never force noisy, partial, or gibberish phonemes into a random Quran word.** If nothing passes the tight threshold (e.g., truncated `aلaa`, `a`, or heavy noise), fall back to Option A (show the expected word in red as *"Mismatch"* without inventing a wrong Arabic word).

> **Important:** A single `cleanAsr` slice can also cover a **wrong restart or multiple merged words** before the next anchor. Always check length ratio between `cleanAsr` and `expectedPhonemes` before presenting it as a single substituted word.

---

## 4. Choosing `MatchingStrictness`: `strict` vs `general`

Pick the preset that matches your grading goal (do not leave `general` enabled blindly if your users expect zero-tolerance checking):

- **`strict` (`MatchingStrictness.strict`):** Best for **Hifz / memorization checking and strict word-by-word grading** where any wrong word, consonant swap, or vowel error must turn red immediately. Requires exact consonants, exact vowels, `maxTotalCost: 0.0`, no `altProbs` rescue, and rejects `trailingVowel`.
- **`general` (`MatchingStrictness.general`, default):** Best for **everyday fluent/fast recitation, learners, and Tajweed-grading mode (`isTajweed: true`)**. Allows bounded edits (`refCons ~/ 4` hard consonant cap + up to 1 `altProbs >= 0.20` confusion rescue), so `TajweedEngine` grades the exact letter, vowel, or duration error in context instead of rejecting the word as a blunt red `skipped` (`mismatch`).

For the full `MatchingPolicy` defaults table, see [API_GUIDE.md](API_GUIDE.md#matchingpolicy-defaults-by-matchingstrictness).

```dart
// Zero-tolerance Hifz / strict word-by-word checking:
final strictScorer = QuranScorer(
  repository: repo,
  isTajweed: false,
  config: const TrackerConfig(matchingStrictness: MatchingStrictness.strict),
);

// Everyday recitation & detailed Tajweed grading (default):
final tajweedScorer = QuranScorer(
  repository: repo,
  isTajweed: true,
  config: TrackerConfig.general(
    speed: RecitationSpeed.normal,
    tajweed: TajweedConfig(
      qalqalahTau: TajweedTakeDecoder.resolveValidatedQalqalahTau(model),
    ),
  ),
);
```

---

## 5. Quick Reference Checklist for AI Agents & Integrators

- Import `SkipReason` from `package:quran_tarteel/quran_tarteel.dart` or `package:quran_tarteel/scoring.dart`.
- Always check `event.verdict == WordEvaluationVerdict.skipped` first, then switch on `event.skipReason` (`SkipReason.skipped` vs `SkipReason.mismatch`).
- Do **not** expect `event.tajweedErrors` to be populated when `event.verdict == WordEvaluationVerdict.skipped` — it is always `null`.
- Treat `event.cleanAsr` on a `mismatch` as **raw tj3 phonemes**, never as ready-to-render Arabic text.
- On multi-word skips, remember only the first skipped word in the contiguous run receives the non-empty `cleanAsr` slice.
- Pick `MatchingStrictness.strict` for zero-tolerance Hifz / exact word checking, or `TrackerConfig.general(...)` for everyday recitation and `isTajweed: true` grading.
- Keep `scorer.resetBuffer()` out of normal recitation flow (only start/stop, manual jumps, or voice-discovery handoff).
