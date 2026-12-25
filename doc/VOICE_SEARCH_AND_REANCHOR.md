# Voice Search & Auto-Reanchor Guide

## 1. Voice Search (`VoiceSearchController`)

`VoiceSearchController` searches all 6,236 ayahs in an off-main-thread worker (`SearchWorkerTransport`: `Isolate` on IO, in-process on Web) using `PhoneticSearch`.

### How Indexing & Normalization Work
1. `preloadIndex()` iterates every word in `words_phonemes.json` (`QuranRepository`), builds a contiguous global phoneme string paired with `(surah, ayah, wordIdx)` coordinates, and builds a 2048-code-unit `coreCodeMask` from all loaded phoneme characters.
2. `PhoneticSearch.normalizeQuery(query, coreCodeMask: mask)` filters out non-vocab chars, collapses consecutive identical consonants (`cc -> c`), and caps consecutive identical vowels at 2 (`aaa -> aa`, preserving Madd length while preventing long-hold bloat).
3. `fuzzy_matcher.dart` runs Gene Myers' 64-bit bit-parallel approximate string search (`findNearMatches`) for queries `<= 64` chars, falling back to DP for longer queries, then refines each match start in reverse so minimal-distance spans are exact.

### Setup & Live Recite-to-Navigate Flow

```dart
final search = VoiceSearchController(
  repository: repo,
  // Optional: strip Isti'adha / Basmala prefixes when user starts with them
  ignorePrefixes: const [
    'ءaعuuذuبiلaaهiمiنaشaيطaaنiرaجiiم', // tj3 Isti'adha, normalized against coreCodeMask
    'بiسمiلaaهiرaحمaaنiرaحiiم', // tj3 Basmala (from 1:1)
  ],
  useAdaptiveErrorRatio: true,
  allowSuffixFallback: true,
);

await search.preloadIndex();

search.onIndexLoadingChanged.listen((loading) { /* spinner state */ });
search.onSearchResult.listen((VoiceSearchResult? result) {
  if (result == null) return;
  if (result.isUnique && result.topMatch != null) {
    final m = result.topMatch!;
    // Navigate directly to (m.surah, m.ayah)
  } else {
    // Show result.candidates list
  }
});

// New search session:
await search.startSearch();

// On each ASR chunk while listening (use wordOnlyHeads to avoid unneeded Qalqalah overhead):
final session = await model.listen(
  options: const TajweedSessionOptions(heads: TajweedTakeDecoder.wordOnlyHeads),
);
TajweedTakeDecoder.decodeSessionStream(
  session,
  vocab: model.tokens,
  requireQalqalahHead: false,
).listen((res) {
  if (res.text.isNotEmpty) {
    search.processRealtime(res.text);
  }
});

// On stop / final transcript:
final finalResult = await search.stopSearch(lastText, requireUnique: false);
```

### Constructor & Call Options

| Option | Default | Behavior |
| :--- | :--- | :--- |
| `ignorePrefixes` | `const []` | Normalized once during `preloadIndex()`. If query length `> 18` and a prefix fuzzy-matches near index `0..3` (distance `<= 15%`, clamped `1..4`), searches the remaining suffix first (falls back to full query if no match). **Enable this alongside `allowSuffixFallback`** when reciters start with Isti'adha or Basmala so long prefixes don't get sliced mid-ayah. |
| `useAdaptiveErrorRatio` | `false` | Overrides `errorRatio` by normalized query length: `< 16` -> `0.15`, `< 28` -> `0.20`, `>= 28` -> `errorRatio.clamp(0.20, 0.25)`. Tightens short queries against noisy hits and relaxes long queries (note: very short ambiguous strings like 6-char Fawatih can still match multiple ayahs at `distance = 0`). |
| `allowSuffixFallback` | `false` | If query length `>= 12` yields 0 matches, retries substrings starting at `25%`, `45%`, and `65%` of the query (requiring suffix length `>= 8`). Best paired with `ignorePrefixes` so known opening formulas are stripped cleanly before fallback slicing runs. |
| `enableDebugLogs` | `false` | Emits structured `QuranTarteelLog` entries on `search.onLog` for index load, unique matches, and non-unique `stopSearch` results. |
| `processRealtime(...)` | `errorRatio = 0.20`, `minLength = 6`, `maxCandidates = 8`, `ayahFilter` | Coalesces concurrent queries (`_queuedText` / `_queuedAyahFilter`) so main thread never queues stale searches; requires at least `max(1, minLength)` normalized chars; returns early once `isUnique` becomes `true`. |
| `stopSearch(...)` | `errorRatio = 0.22`, `minLength = 4`, `maxCandidates = 8`, `requireUnique = false`, `ayahFilter` | Requires at least `max(1, minLength)` normalized chars (clamped, clears result to `null` if shorter); if `requireUnique: true` and ambiguous, returns `null` (while still updating `onSearchResult`). |

### `VoiceSearchResult` & `AyahSearchMatch`

- Candidates are deduplicated to best match per `(surah, ayah)` sorted by lowest edit `distance`, capped at `maxCandidates`.
- **Single candidate uniqueness:** `isUnique = true` when `distance <= 1` or `distance / searchLen <= 0.12`.
- **Multi-candidate uniqueness:**
  - `d0 == 0`: requires `d1 - d0 >= 2` (for `searchLen >= 18`) or `>= 3` (shorter queries).
  - `d0 <= 1` and `searchLen >= 18`: requires `d1 - d0 >= 3`.
- **`AyahSearchMatch` fields:**
  - `surah`, `ayah` (midpoint anchor), `wordIdx`
  - `startAyah`, `endAyah` (check `startAyah != endAyah` for multi-ayah spans; resets `startAyah = 1` if span straddles a Surah boundary)
  - `startWordIdx`, `endWordIdx`
  - `distance` (edit distance), `score` (`(1.0 - distance / searchLen).clamp(0.0, 1.0)`)
  - To fetch the verse reference for a match, call `repository.getVerse(match.surah, match.ayah)`. Check `result.candidates.isNotEmpty` on `VoiceSearchResult`.

### Scoped Search (`ayahFilter` & `minLength`)

Both `processRealtime(...)` and `stopSearch(...)` accept two optional parameters while keeping full backwards compatibility when omitted:

- **`bool Function(int surah, int ayah)? ayahFilter`:** Evaluated on `(m.mid.surahIdx, m.mid.ayahIdx)` **before** per-ayah deduplication (`bestPerAyah`), `maxCandidates` truncation, and `isUnique` calculation. This lets Mushaf apps restrict matching to the active page or Surah set without external Mutashabihat diluting `isUnique`.
- **`int minLength` (`6` on `processRealtime`, `4` on `stopSearch`):** Minimum normalized phoneme length required before querying (clamped via `max(1, minLength)`). Keep `>= 6` during streaming to suppress partial noise; lower to `2..3` on final `stopSearch` when `ayahFilter` is narrow (such as a single Mushaf page) to catch short Fawatih or 1–2 word utterances.

For the complete Mushaf hands-free page workflow (mapping pages in the host app, same-page Mutashabihat handling, page-turn resets, and handing off into `QuranScorer`), see **[Hands-Free Per-Page Auto-Reanchor Guide](HANDS_FREE_PAGE_REANCHOR.md)**.

Lifecycle: call `search.clear()` between queries (or on page turns) and `search.dispose()` when done to kill the search isolate.

---

## 2. Auto-Reanchor (`AutoReanchorFinder`) & Local Lookback

During active recitation, minor word skips (`1..maxLookaheadWords`, default `3`) are handled immediately inside `DictationSequencer` when the skipped word + the *next* word both match cleanly via the shared `_matchConfirmedAnchor` check (requiring a strict 2-word pair `(w, w+1)` everywhere, including at ayah boundaries).

After forward matching fails, if `maxLookbackWords > 0` (default `8`) and `lookbackTargetVerdicts` is non-empty, `DictationSequencer` checks previously committed words `w` within `1..maxLookbackWords` back whose verdict is in `lookbackTargetVerdicts`. It requires:
1. A strict 2-word pair `(w, w+1)` via `_matchConfirmedAnchor(w, disallowSkippedCons: m0Info != null || prevVerdict == WordEvaluationVerdict.correct)`.
2. No competing forward pair inside `cursor + (maxLookaheadWords + 1 .. maxLookbackWords)` (`forwardInScope` veto — forward always wins over backward).

When both pass, `DictationSequencer` performs an immediate **local lookback** (calls `_invalidateFrom(w)`, emits `AutoReanchorEvent` with `editDistance: 0` and incremented `newGenerations`, and re-commits from `w`).

Post-final-word edge case: once `targetWordCursor == wordCount`, the sequencer skips forward matching and exits immediately unless local lookback (`canLookback`) or backward auto-reanchor (`enableAutoReanchor && reanchor.allowBackward`) is enabled. A wrong jump into the last ayah can still be undone from there.

> **Recommended: keep local lookback off (`maxLookbackWords: 0`).** There is no separate boolean toggle — setting `MatchingPolicy(maxLookbackWords: 0)` (or `lookbackTargetVerdicts: const {}`) disables local lookback completely. Leave it disabled unless your app specifically wants automatic backward jumps and highlight clearing when a reciter re-reads earlier words. If you also enable global auto-reanchor (`enableAutoReanchor: true`), pair `maxLookbackWords: 0` with `ReanchorPolicy(allowBackward: false)` to block backward jumps there too.

> **Choosing `lookbackTargetVerdicts`:**
> - `{WordEvaluationVerdict.skipped, WordEvaluationVerdict.tajweedWarning}` — **default**: red (skipped) and tajweed warnings only.
> - `{WordEvaluationVerdict.skipped}` — red (skipped) words only.
> - `{WordEvaluationVerdict.tajweedWarning}` — tajweed warnings only.
> - `{WordEvaluationVerdict.skipped, WordEvaluationVerdict.tajweedWarning, WordEvaluationVerdict.correct}` — all verdicts including green.
> - `{}` — disabled.

> **Host app UI handling on lookback:** When `scorer.onEvent` emits an `AutoReanchorEvent` with `event.newWordIndex < event.previousWordIndex`, clear UI highlights/verdicts for words `>= event.newWordIndex` and move the active cursor back to `event.newWordIndex`. Subsequent `WordPlacementEvent` / `WordVerdictEvent` updates for re-spoken words carry an incremented `generation` so the app can cleanly replace prior state.

When a reciter jumps further in the active track (skipping an ayah, resuming elsewhere in the track, etc.), local matching stalls and unconsumed ASR characters accumulate.

### Enabling Auto-Reanchor
Auto-reanchor is **off by default** in `TrackerConfig` (`const TrackerConfig()`, `TrackerConfig.general()`, `MatchingStrictness.strict`). Enable it explicitly:

```dart
final scorer = QuranScorer(
  repository: repo,
  config: TrackerConfig.general(
    enableAutoReanchor: true,
    reanchorStallThreshold: 40, // default is 100 normalized phonetic chars
    reanchor: const ReanchorPolicy(
      // allowBackward defaults to true so the tracker follows the reciter
      // forward or backward inside the active track. Set false for forward-only.
      allowBackward: true,
    ),
  ),
);

scorer.onEvent.listen((RecitationEvent event) {
  if (event is AutoReanchorEvent) {
    final key = scorer.keyOf(event.newWordIndex, trackId: event.trackId);
    // UI cursor updated to key?.surah, key?.ayah, key?.word (1-based)
    // event.previousWordIndex -> event.newWordIndex (track-local word indices)
  }
});
```

> **Forward-only apps:** Do **not** try to enforce forward-only by ignoring backward `AutoReanchorEvent` callbacks — the sequencer has already moved `targetWordCursor` and invalidated committed marks before emitting the event, which desyncs the UI from the engine. Set `ReanchorPolicy(allowBackward: false)` instead so filtering happens inside `AutoReanchorFinder`.

### Trigger Conditions & Probe Windows
Inside `DictationSequencer._attemptAutoReanchor()`:
1. Local DTW failed to match `targetWordCursor .. targetWordCursor + maxLookaheadWords` and local lookback did not match.
2. `config.enableAutoReanchor == true` and `unconsumedLen >= config.reanchorStallThreshold`.
3. Deduplicated per `(asrCharAnchor, segmentLength)` so the same stalled buffer isn't re-probed twice.
4. `AutoReanchorFinder.findReanchor` probes up to 3 query windows against `fullPhonemes` using `findNearMatches(..., maxDist + ambiguityDistGap)`, where `maxDist = (qLen * maxDistRatio).toInt()` is the limit for the match itself and the rest only shows its rivals:
   - **Full window:** first `min(fullQueryMaxLen, rawQuery.length)` chars (`offset = 0`)
   - **Front window** (if needed and `fullLen > frontQueryMaxLen`): first `frontQueryMaxLen` chars (`offset = 0`)
   - **Tail window** (if needed and `rawQuery.length > tailQueryMaxLen`): last `tailQueryMaxLen` chars (`offset = rawQuery.length - tailLen`) — recovers when earlier speech was noisy.
5. **Direction & self-match filter:** All active-track matches participate in sorting and the Mutashabihat ambiguity guard first (so stalling at a repeated passage cannot make its distant twin appear "unique"). If the best match is further than `maxDist`, is `targetWordCursor`, or is before it when `allowBackward` is `false`, reanchor returns `null` (one exception: undoing a jump, below).
6. **Mutashabihat ambiguity guard:** Candidates are sorted by `(dist, wordIndex)`. If any competing candidate differs in position by `> ambiguityWordGap` words AND has distance within `< ambiguityDistGap` of the best match (`(c.dist - best.dist) < ambiguityDistGap`), reanchor returns `null` and waits for more reciter context instead of jumping to the wrong verse. A competitor counts even when it is just past `maxDist`.

### Undoing a Wrong Jump
A reader who slips into a similar ayah really recites its words, so no guard can stop that jump. When they correct themselves, the tracker returns to where they were, also when `allowBackward` is `false`. This needs local lookback (with `maxLookbackWords: 0` or no `lookbackTargetVerdicts`, `allowBackward: false` is strictly forward-only) and is limited, so that tracking keeps moving forward:

- **Only to the reader's own place:** the words around where the jump left (up to `maxLookbackWords` before it), or on a stall also further on, but always before the jump's landing. A second jump on top of the first keeps the first place.
- **Only for a while:** at once within `maxLookbackWords` words after the jump, and on a stall within four times as many (`32` by default). After that the jump stands.
- **Not back and forth:** after an undo, there is no jump to the same place until the reader has read more than `maxLookbackWords` words on. A forgotten ayah elsewhere is still found.

An undo is an `AutoReanchorEvent` with `newWordIndex < previousWordIndex`, handled like a local lookback. `jumpToWord` and a new target forget the jump; a new mic take does not.

> **Low thresholds:** with a `reanchorStallThreshold` of `30`..`40`, a skip is usually found within 5 to 10 words. Pair it with `ReanchorPolicy(allowBackward: false, maxDistRatio: 0.15)`. Then `maxLookbackWords` decides what happens after a wrong jump: at its default the jump can be undone, and with `0` (strictly forward-only) it stands.

### `ReanchorPolicy` Reference

| Field | Default | Purpose |
| :--- | :---: | :--- |
| `minQueryLen` | `8` | Minimum probe length when `reanchorStallThreshold <= 0`. |
| `maxMinQueryLen` | `18` | Upper cap on minimum required probe length (`min(maxMinQueryLen, reanchorStallThreshold)`). |
| `maxDistRatio` | `0.22` | Max Levenshtein edit distance as a fraction of probe length. |
| `fullQueryMaxLen` | `64` | First probe window length (fits Myers 64-bit word). |
| `frontQueryMaxLen` | `36` | Shorter leading fallback probe length. |
| `tailQueryMaxLen` | `28` | Trailing fallback probe length to shed corrupted prefix audio. |
| `ambiguityWordGap` | `2` | Minimum word separation considered a distinct Mutashabihat occurrence. |
| `ambiguityDistGap` | `3` | Required edit-distance lead over a distant competing match to commit jump. |
| `allowBackward` | `true` | Allow active-track backward re-anchoring on stalls. Set `false` for forward jumps only (`wordIndex > targetWordCursor`), apart from undoing one. |

When a jump succeeds:
- `targetWordCursor` moves to `result.wordIndex` (so forward jumps skip intervening words without emitting `skipped` red errors for every intervening word).
- Any previously committed marks at `>= targetWordCursor` are cleared so alignment resumes cleanly from the new anchor, and matching immediately continues from `asrCharAnchor += result.probeOffset`.
- Handle `AutoReanchorEvent` on `scorer.onEvent` to jump your UI highlight/scroll state synchronously.

> **Note — Scope of `AutoReanchorFinder` vs. `VoiceSearchController`:** `AutoReanchorFinder` only searches inside the **active track** once `QuranScorer` has a target (a single Surah for `setTargetSurah`/`setTargetAyah`, or a custom range for `setTargetTrack`/`setTargetRange`). For initial hands-free Mushaf page entry, multi-Surah discovery, or short-utterance finalization, pair `QuranScorer` with page-scoped `VoiceSearchController` (`ayahFilter` + `minLength`) as detailed in **[Hands-Free Per-Page Auto-Reanchor Guide](HANDS_FREE_PAGE_REANCHOR.md)**.
