# Hands-Free Per-Page Auto-Reanchor Guide

This guide shows Flutter developers and AI coding agents how to wire **hands-free Mushaf page tracking** (recite any ayah on the currently open Mushaf page without tapping a verse first) using `VoiceSearchController`, `QuranScorer`, and `AutoReanchorFinder`.

---

## Integration Contract (TL;DR for Developers & AI Agents)

1. **`quran_tarteel` has no Mushaf page numbers.** `QuranVerse` stores `surah`, `ayah`, and phoneme/Tajweed data only—never page numbers—because page layouts vary across Mushafs (Madani 604-page, IndoPak, Warsh, Qalun, etc.). Keep the `page -> Set<(int surah, int ayah)>` index in the **host app**, and pass it via `ayahFilter: (surah, ayah) => ...` on `VoiceSearchController.processRealtime(...)` and `VoiceSearchController.stopSearch(...)`.
2. **Do not modify `AutoReanchorFinder` (`TrackerConfig.enableAutoReanchor`) for page entry.** `AutoReanchorFinder` only scans inside the **currently targeted Surah** (bidirectional by default; strictly forward when `ReanchorPolicy.allowBackward` is `false`). Use scoped `VoiceSearchController` to **discover or switch** the active `(surah, ayah, word)` anchor on a page, then hand off into `QuranScorer`.
3. **Lower `minLength` only on finalization when page-scoped.** Keep `processRealtime` at its default `minLength: 6` while the user is still speaking to avoid false locks on noise, and use `stopSearch(..., ayahFilter: ..., minLength: 2)` when finalizing short utterances (such as Fawatih / Muqatta'at or short last verses).
4. **Reset on every page turn.** Call `voiceSearch.clear()` (or `await voiceSearch.startSearch()`) whenever the active Mushaf page changes so in-flight or queued queries from the previous page are discarded (`_sessionEpoch`).
5. **Preserve anchor consistency on multi-ayah spans.** When `m.startAyah != m.endAyah` (a span crossing an ayah or Surah boundary), `m.startWordIdx` can belong to `m.startAyah` (or the preceding Surah). Always anchor with `m.startAyah == m.endAyah ? m.startWordIdx : m.wordIdx` (or `scorer.setTargetAyah(m.surah, m.startAyah)`).

---

## Responsibility Split

| Layer | Owns | Why |
| :--- | :--- | :--- |
| **Host App (Mushaf UI / Controller)** | Current page state, `page -> {(surah, ayah)}` lookup, anchoring state (`searching` vs `tracking`), page swipe `clear()`, optional fallback policy | Layout-specific; decoupled from phoneme scoring |
| **`VoiceSearchController` (Scoped)** | `ayahFilter` pre-ranking filter, normalized `minLength` gate, `ignorePrefixes` (Isti'adha / Basmala), `isUnique` gating | Resolves initial anchor, multi-Surah pages, backward page jumps, and short final verses across only the visible page |
| **`QuranScorer` + `AutoReanchorFinder`** | Word-by-word DTW (`WordPlacementEvent` / `WordVerdictEvent`), Tajweed verification (`WordTajweedRule`), small skips (`maxLookaheadWords`), and in-Surah stall recovery (`AutoReanchorEvent`) | High-accuracy streaming evaluation once locked onto a Surah cursor |

---

## How `ayahFilter` & `minLength` Work Internally

1. **Normalization check (`_normalizeAndCheckMinLength`):** Incoming text is normalized against `coreCodeMask` (`PhoneticSearch.normalizeQuery`). If normalized length is `< max(1, minLength)`, `processRealtime` and `stopSearch` return `null` immediately (`stopSearch` also clears `currentResult` / emits `null` on `onSearchResult`).
2. **Pre-ranking candidate filter:** Inside `_executeSearch`, raw Myers/DP hits (`PhonemesSearchResult`) are filtered by `ayahFilter(m.mid.surahIdx, m.mid.ayahIdx)` **before**:
   - grouping best match per ayah (`bestPerAyah`),
   - slicing `maxCandidates`, and
   - computing `isUnique`.
3. **Why filtering before `isUnique` matters:** If an ayah on page 50 repeats verbatim on page 300, global search sees two identical-distance hits (`d0 == d1 == 0`) and reports `isUnique == false`. With `ayahFilter` scoped to page 50, the page-300 hit is excluded before `isUnique` runs, so page 50 resolves uniquely at once.
4. **Backward compatibility:** Omitting `ayahFilter` and `minLength` preserves 100% of the original global `VoiceSearchController` behavior (`minLength = 6` on `processRealtime`, `minLength = 4` on `stopSearch`).

---

## Step-by-Step Wiring Blueprint

### 1. Build an O(1) Page Filter in the Host App

Build your Mushaf page index once (for example, `Map<int, Set<(int, int)>>`) from your Mushaf layout data:

```dart
// Host-app Mushaf data structure (Madani 604-page, IndoPak, etc.)
final Map<int, Set<(int surah, int ayah)>> pageAyahIndex = {
  // Example: Al-Ikhlas / Al-Falaq / An-Nas on page 604
  604: {
    (112, 1), (112, 2), (112, 3), (112, 4),
    (113, 1), (113, 2), (113, 3), (113, 4), (113, 5),
    (114, 1), (114, 2), (114, 3), (114, 4), (114, 5), (114, 6),
  },
};

bool isOnCurrentPage(int surah, int ayah, int currentPage) {
  return pageAyahIndex[currentPage]?.contains((surah, ayah)) ?? false;
}
```

### 2. Configure `VoiceSearchController` and `QuranScorer`

```dart
final repo = await QuranRepository.loadBundled();

final voiceSearch = VoiceSearchController(
  repository: repo,
  // Optional: strip Isti'adha / Basmala before matching page ayahs
  ignorePrefixes: const [
    'a3uuTHubillaahiminashshayTaanirrajiim',
    'bismillaahirraHmaanirraHiim',
  ],
  useAdaptiveErrorRatio: true,
  allowSuffixFallback: true,
);
await voiceSearch.preloadIndex();

final scorer = QuranScorer(
  repository: repo,
  isTajweed: true,
  config: TrackerConfig(
    enableAutoReanchor: true, // handles forward jumps once anchored in a Surah
    tajweed: TajweedConfig(
      qalqalahTau: TajweedTakeDecoder.resolveValidatedQalqalahTau(model),
    ),
  ),
);
await scorer.initialize();
```

### 3. Hands-Free Stream Loop (`Searching Page` -> `Tracking Scorer`)

When the user starts reciting with no pre-selected verse, decode the `TajweedSession` into `TranscriptionResult`, discover the unique page anchor with `voiceSearch.processRealtime(...)`, and immediately hand off into `scorer`:

```dart
final decoder = TajweedTakeDecoder(vocab: model.tokens);

int currentPage = 604;
bool isAnchored = false;
TranscriptionResult? latestTranscript;
int epoch = 0;

/// Called ONLY when moving to another page while unanchored (no ayah selected),
/// or when the user explicitly clears the current ayah to search on `newPage`.
/// Do NOT call this while actively reciting across a natural Mushaf page turn —
/// let `QuranScorer` advance continuously across page boundaries without resets.
Future<void> onUnanchoredPageChanged(int newPage) async {
  currentPage = newPage;
  if (isAnchored) {
    // Reciter is actively tracking a known ayah: keep scorer & ASR buffer continuous.
    return;
  }
  voiceSearch.clear();
  // Reset only discovery search state (or buffered pre-anchor epochs);
  // never flush/reset an active continuous recitation scorer here.
}

Future<void> startHandsFreeOnPage() async {
  isAnchored = false;
  await voiceSearch.startSearch();
  epoch++;
  final int sessionEpoch = epoch;
  decoder.resetTake();

  final session = await model.listen(
    options: const TajweedSessionOptions(
      heads: TajweedTakeDecoder.activeHeads,
      topK: TajweedTakeDecoder.defaultTopK,
    ),
  );

  session.chunks.listen((chunk) async {
    final res = decoder.decodeChunk(chunk, streamEpoch: sessionEpoch);
    latestTranscript = res;

    if (isAnchored) {
      // Already locked onto a Surah/Ayah: evaluate word-by-word + Tajweed
      scorer.feedTranscript(res);
      return;
    }

    if (res.text.isEmpty) return;

    // Step A: Scoped live search across only the visible page
    final VoiceSearchResult? unique = await voiceSearch.processRealtime(
      res.text,
      minLength: 6, // default; waits for ~6 normalized phoneme chars
      ayahFilter: (s, a) => isOnCurrentPage(s, a, currentPage),
    );

    if (unique != null && unique.topMatch != null && !isAnchored) {
      _anchorScorerFromMatch(unique.topMatch!, latestTranscript);
    }
  });
}

void _anchorScorerFromMatch(
  AyahSearchMatch m,
  TranscriptionResult? replayTranscript,
) {
  isAnchored = true;
  if (m.startAyah != m.endAyah) {
    // Span crossed an ayah or surah boundary: use midpoint (surah, ayah, wordIdx)
    scorer.setTargetWord(
      surah: m.surah,
      ayah: m.ayah,
      wordIndex: m.wordIdx,
    );
  } else {
    scorer.setTargetWord(
      surah: m.surah,
      ayah: m.ayah,
      wordIndex: m.startWordIdx,
    );
  }
  // Replay all buffered pre-anchor epochs (after stripping any Isti'adha /
  // Basmalah prefix characters — see "Prefix Trimming & Multi-Epoch Replay" below).
  for (final chunk in bufferedDiscoveryChunks) {
    final trimmed = trimLeadingPhonemes(chunk, remainingStripChars);
    if (trimmed.text.isNotEmpty || trimmed.tokens.isNotEmpty) {
      scorer.feedTranscript(trimmed);
      if (trimmed.isFinal) {
        scorer.resetBuffer();
      }
    }
  }
  bufferedDiscoveryChunks.clear();
}
```

### 4. Finalization Fallback for Very Short Verses / Fawatih

If the reciter stops after speaking only a short opening (for example, `الم`, `يس`, `طه`, or a 1–2 word ayah tail) before `processRealtime` (`minLength: 6`) fires, run `stopSearch` on the final decoded transcript with a lower `minLength`:

```dart
Future<void> stopHandsFree(TajweedSession session, int sessionEpoch) async {
  final heads = await session.finish();
  final finalRes = decoder.decodeFinishedHeads(heads, streamEpoch: sessionEpoch);
  latestTranscript = finalRes;

  if (isAnchored) {
    scorer.feedTranscript(finalRes);
    return;
  }

  // Page-scoped final lookup can safely drop minLength to 2 for short verses/Fawatih
  final pageResult = await voiceSearch.stopSearch(
    finalRes.text,
    minLength: 2,
    requireUnique: true,
    ayahFilter: (s, a) => isOnCurrentPage(s, a, currentPage),
  );

  if (pageResult != null && pageResult.topMatch != null) {
    _anchorScorerFromMatch(pageResult.topMatch!, finalRes);
  }
}
```

---

## Handling Tricky Mushaf Scenarios

| Scenario | Behavior & Recommended App Handling |
| :--- | :--- |
| **Same ayah exists on another page** | `ayahFilter` removes off-page matches before `isUnique` runs, so the active page resolves cleanly. |
| **Two similar ayahs (Mutashabihat) start the same way on the *same* page** | Both remain inside `ayahFilter`, so `isUnique` stays `false` during the shared prefix. `processRealtime` keeps listening (`null` return, while `onSearchResult` / `currentResult` holds `candidates`) until the reciter crosses the diverging word and `isUnique` flips to `true`. |
| **Multi-Surah pages (e.g., Juz 'Amma)** | Include every `(surah, ayah)` on the page in `ayahFilter`. Unlike `AutoReanchorFinder` (which only scans the single active Surah), scoped `VoiceSearchController` searches all Surahs on the page in one pass. |
| **Reciter jumps backward on the same page or switches Surahs while already anchored** | `AutoReanchorFinder` only scans within the current Surah (bidirectional by default, or forward-only when `allowBackward: false`). If `QuranScorer` emits no `WordPlacementEvent` progress while new ASR text keeps growing (app-side stall timer/char delta), pause/re-enter searching mode (`isAnchored = false`, `voiceSearch.startSearch()`) on the tail of the recent transcript with `ayahFilter`. |
| **Short opening letters (Fawatih) or quick stop on a 1-word ayah end** | Keep `processRealtime` at `minLength >= 6` while streaming so noise doesn't misfire; pass `minLength: 2` (with `ayahFilter` active) on `stopSearch(...)`. Avoid `minLength < 4` on **unfiltered** 6,236-ayah global searches. |
| **Reciter starts with Isti'adha or Basmalah** | Pass phonetic Isti'adha / Basmala strings in `VoiceSearchController(ignorePrefixes: ...)` (normalized once at `preloadIndex()`). |
| **User swipes to another page** | Call `voiceSearch.clear()` immediately so any queued `_queuedText` / `_queuedAyahFilter` or in-flight search from the old page (`_sessionEpoch`) is aborted. |


---

## Strict Activation & Buffer Rules

1. **Page anchor runs ONLY when no ayah is selected:**
   - **Arm** page discovery in two cases:
     1. User presses Record with no target ayah selected.
     2. User shifts to a different page during a recording session while no ayah is selected (or manually clears selection).
   - **Never arm or trigger** page-level search while an ayah is already selected or actively highlighted. Mid-surah recovery after long stalls belongs to `AutoReanchorFinder` (e.g., 100+ unmatched phonemes), **not** page anchor.
2. **Treat continuous recitation across pages as one unbroken stream:**
   - When the reciter crosses from the last word/ayah of page $N$ onto page $N+1$ naturally, UI page auto-scroll updates `currentPage` visually, while `QuranScorer` keeps advancing sequentially. Never call `scorer.resetBuffer()` or re-arm search on automatic page transitions.
3. **Only reset ASR/scorer buffers on manual intervention or stop:**
   - Reset buffers only when stopping the session, switching targets manually, or completing a fresh voice-discovery handoff.

---

## Prefix Trimming & Multi-Epoch Replay

Single-chunk replay (`TranscriptionResult? lastChunk`) breaks if the reciter pauses cleanly (causing `isFinal: true` before confirmation) or opens with **Isti'adha** / **Basmalah** before the anchored ayah:

1. **Buffer a `List<TranscriptionResult>` of discovery epochs** (preserving cumulative phonemes across chunks and resetting search epochs cleanly if an intermediate chunk was empty/unrelated).
2. **Strip opening formulas before replaying into `QuranScorer`:**
   - If discovery anchored on the start of an ayah (not Al-Fatihah `surah == 1` and not an explicit Basmalah line), align or measure the opening Isti'adha (`اعوذ بالله من الشيطان الرجيم`) and Basmalah phoneme lengths against the leading buffer (`stripLeadingChars`) before slicing.
   - When trimming tokens (`TranscriptionResult.tokens`), scale `durations` proportionally on partial token slices, preserve `timestamps` and `neuralAcoustics` arrays aligned `1:1` with remaining `tokens`, and skip zeroed control tokens so `QuranScorer` Tajweed checks (`Madd`, `Ghunnah`, `Shaddah`, `Qalqalah`) keep accurate acoustics!
   - Never fabricate or apply ad-hoc confidence thresholds outside the documented `QuranScorer` / engine vectors.
