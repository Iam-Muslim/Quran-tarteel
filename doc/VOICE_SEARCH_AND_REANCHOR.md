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
    'a3uuTHubillaahiminashshayTaanirrajiim', // normalized against coreCodeMask at load time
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
  - To fetch the verse reference for a match, call `repository.getVerse(match.surah, match.ayah)`. Check `result.candidates.isNotEmpty` rather than a `hasCandidates` getter.

### Scoped Search (`ayahFilter` & `minLength`)

Both `processRealtime(...)` and `stopSearch(...)` accept two optional parameters while keeping full backwards compatibility when omitted:

- **`bool Function(int surah, int ayah)? ayahFilter`:** Evaluated on `(m.mid.surahIdx, m.mid.ayahIdx)` **before** per-ayah deduplication (`bestPerAyah`), `maxCandidates` truncation, and `isUnique` calculation. This lets Mushaf apps restrict matching to the active page or Surah set without external Mutashabihat diluting `isUnique`.
- **`int minLength` (`6` on `processRealtime`, `4` on `stopSearch`):** Minimum normalized phoneme length required before querying (clamped via `max(1, minLength)`). Keep `>= 6` during streaming to suppress partial noise; lower to `2..3` on final `stopSearch` when `ayahFilter` is narrow (such as a single Mushaf page) to catch short Fawatih or 1–2 word utterances.

For the complete Mushaf hands-free page workflow (mapping pages in the host app, same-page Mutashabihat handling, page-turn resets, and handing off into `QuranScorer`), see **[Hands-Free Per-Page Auto-Reanchor Guide](HANDS_FREE_PAGE_REANCHOR.md)**.

Lifecycle: call `search.clear()` between queries (or on page turns) and `search.dispose()` when done to kill the search isolate.

---

## 2. Auto-Reanchor (`AutoReanchorFinder`) & Local Rewind

During active recitation, minor word skips (`1..maxLookaheadWords`, default `3`) are handled immediately inside `DictationSequencer` when the skipped word + the *next* word both match cleanly via the shared `_matchConfirmedAnchor` check (`strictSkip: true` + `_confirmChainAfter`). After an exact `m0` check and forward lookahead skip fail (and before accepting a non-exact `m0` match), if the reciter replays any skipped word within `1..maxLookbackWords` words back (default `8`; `w` in `committedRedWords`, or the 1 green word directly before it) — including across ayah boundaries — using that exact same `_matchConfirmedAnchor(w, disallowSkippedCons: m0Info != null)` rule (with `VariantWordMatcher` preferring exact-cost forms with smaller `matchStart` such as leading hamzat al-wasl `ءa`), `DictationSequencer` performs an immediate **local backward rewind** (emits `AutoReanchorEvent` with `editDistance: 0`, calls `_invalidateFrom(w)`, and re-commits from `w`).

> **Disabling local backward rewind:** There is no separate boolean toggle — setting `MatchingPolicy(maxLookbackWords: 0)` turns off local backward rewind completely. **Recommendation:** set it to `0` (disabled) unless your app specifically wants automatic backward rewind and highlight clearing when a reciter re-reads skipped words (the code default is currently `8`). If you also enable global auto-reanchor (`enableAutoReanchor: true`), pair `maxLookbackWords: 0` with `ReanchorPolicy(allowBackward: false)` to block backward jumps there too.

> **Host app UI handling on rewind:** When `scorer.onEvent` emits an `AutoReanchorEvent` with `event.newWordIndex < event.previousWordIndex`, clear UI highlights/verdicts for words `>= event.newWordIndex` and move the active cursor back to `event.newWordIndex`. Subsequent `WordPlacementEvent` / `WordVerdictEvent` updates for re-spoken words carry an incremented `generation` so the app can cleanly replace prior state.

When a reciter jumps further in the Surah (skipping an ayah, resuming elsewhere in the Surah, etc.), local matching stalls and unconsumed ASR characters accumulate.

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
      // forward or backward inside the Surah. Set false for forward-only.
      allowBackward: true,
    ),
  ),
);

scorer.onEvent.listen((RecitationEvent event) {
  if (event is AutoReanchorEvent) {
    // UI cursor updated to event.surah, event.ayah, event.wordInAyah
    // event.previousWordIndex -> event.newWordIndex (global Surah word indices)
  }
});
```

> **Forward-only apps:** Do **not** try to enforce forward-only by ignoring backward `AutoReanchorEvent` callbacks — the sequencer has already moved `targetWordCursor` and invalidated committed marks before emitting the event, which desyncs the UI from the engine. Set `ReanchorPolicy(allowBackward: false)` instead so filtering happens inside `AutoReanchorFinder`.

### Trigger Conditions & Probe Windows
Inside `DictationSequencer._attemptAutoReanchor()`:
1. Local DTW failed to match `targetWordCursor .. targetWordCursor + maxLookaheadWords` and local backward rewind did not match.
2. `config.enableAutoReanchor == true` and `unconsumedLen >= config.reanchorStallThreshold`.
3. Deduplicated per `(asrCharAnchor, segmentLength)` so the same stalled buffer isn't re-probed twice.
4. `AutoReanchorFinder.findReanchor` probes up to 3 query windows against `fullPhonemes` using `findNearMatches(..., maxDist = (qLen * maxDistRatio).toInt())`:
   - **Full window:** first `min(fullQueryMaxLen, rawQuery.length)` chars (`offset = 0`)
   - **Front window** (if needed and `fullLen > frontQueryMaxLen`): first `frontQueryMaxLen` chars (`offset = 0`)
   - **Tail window** (if needed and `rawQuery.length > tailQueryMaxLen`): last `tailQueryMaxLen` chars (`offset = rawQuery.length - tailLen`) — recovers when earlier speech was noisy.
5. **Direction & self-match filter:** All Surah matches participate in sorting and the Mutashabihat ambiguity guard first (so stalling at a repeated passage cannot make its distant twin appear "unique"). If the best match is `targetWordCursor` (or `<= targetWordCursor` when `allowBackward` is `false`), reanchor returns `null`.
6. **Mutashabihat ambiguity guard:** Candidates are sorted by `(dist, wordIndex)`. If any competing candidate differs in position by `> ambiguityWordGap` words AND has distance within `< ambiguityDistGap` of the best match (`(c.dist - best.dist) < ambiguityDistGap`), reanchor returns `null` and waits for more reciter context instead of jumping to the wrong verse.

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
| `allowBackward` | `true` | Allow Surah-wide backward re-anchoring on stalls. Set `false` to restrict `AutoReanchorFinder` to strictly forward jumps (`wordIndex > targetWordCursor`). |

When a jump succeeds:
- `targetWordCursor` moves to `result.wordIndex` (so forward jumps skip intervening words without emitting `skipped` red errors for every intervening word).
- Any previously committed marks at `>= targetWordCursor` are cleared so alignment resumes cleanly from the new anchor, and matching immediately continues from `asrCharAnchor += result.probeOffset`.
- Handle `AutoReanchorEvent` on `scorer.onEvent` to jump your UI highlight/scroll state synchronously.

> **Note — Scope of `AutoReanchorFinder` vs. `VoiceSearchController`:** `AutoReanchorFinder` only searches inside the **active Surah** once `QuranScorer` has a target (bidirectional by default, or strictly forward when `allowBackward: false`). For initial hands-free Mushaf page entry, multi-Surah pages, or short-utterance finalization, pair `QuranScorer` with page-scoped `VoiceSearchController` (`ayahFilter` + `minLength`) as detailed in **[Hands-Free Per-Page Auto-Reanchor Guide](HANDS_FREE_PAGE_REANCHOR.md)**.
