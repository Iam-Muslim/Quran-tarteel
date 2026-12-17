# AI Agent & Developer Integration Guide (`quran_tarteel`)

> **Audience:** Human developers and AI coding agents integrating `quran_tarteel` (+ `quranlab_tajweedformer`) into a Flutter or pure-Dart Quran app.  
> Follow these rules strictly so generated bindings avoid mid-recitation stalls, false highlighting, native crashes, and audio feedback loops.

---

## 1. Choose the Right Integration Mode (Decision Tree)

1. **Pure-Dart / External ASR (`package:quran_tarteel/scoring.dart`):**
   - Use ONLY if you bring your own recognizer or run unit tests without native binaries.
   - Feeds `QuranScorer` / `VoiceSearchController` via `TranscriptionResult`.
2. **Standard Flutter App with Built-In Mic (`model.listen()` + `TajweedSessionBinder`):**
   - Best for most apps. Zero audio plugin dependencies.
   - Import `package:quran_tarteel/quran_tarteel.dart` (already re-exports `TajweedClient`, `TajweedModel`, `TajweedSession`, `TajweedError`, etc.).
3. **Production App with Custom PCM Audio (`model.session()` + `record` / native audio):**
   - Use when you need cue-playback software muting, WebRTC solo-vs-call DSP switching, or an offline ASR fallback behind a shared engine interface.
   - Import `package:quran_tarteel/quran_tarteel.dart`; keep `record` / audio routing in your app layer (do not bloat `quran_tarteel` with audio packages).

---

## 2. Non-Negotiable Runtime Invariants (DO / DON'T)

| Rule | DO | DON'T |
| :--- | :--- | :--- |
| **Continuous buffer discipline** | Keep `QuranScorer` and the active ASR session streaming continuously across natural ayah advances, breathing pauses, and Mushaf page boundaries. | Never call `scorer.resetBuffer()` mid-recitation or on automatic ayah/page progression. Only reset on manual ayah selection, explicit stop, or voice-discovery handoff. |
| **Page anchor scope** | Run page-scoped `VoiceSearchController` **only when no ayah is selected** (pressing Record unanchored, or moving to another page with no selected ayah). | Never run page anchor when an ayah is already selected/highlighted. Mid-surah long stalls (e.g. 100+ unmatched phonemes) belong to `AutoReanchorFinder`, not page search. |
| **Multi-epoch search handoff** | Buffer a `List<TranscriptionResult>` during discovery, trim opening Isti'adha / Basmalah prefix phonemes (`stripLeadingChars`) while keeping `tokens`/`timestamps`/`durations`/`neuralAcoustics` 1:1 aligned, then call `scorer.setTargetWord(...)` and replay. | Don't replay only the last partial chunk, and don't pass raw unstripped Isti'adha/Basmalah audio into ayah #2+ scoring. |
| **Stale-chunk gating** | Increment `streamEpoch` on every take reset; advance `minAcceptedEpoch` immediately on hard reset/dispose and reject any chunk with `streamEpoch < minAcceptedEpoch`. | Never let trailing chunks from a previous take emit after a manual ayah jump. |
| **Native SDK lifecycle** | Serialize `TajweedClient.create`/`close`, `client.model`, and `model.listen`/`model.session` ops under a static lock with `.timeout(...)`, and await any pending client close before reopening. | Never dispose/recreate native handles concurrently or call native SDK outside lifecycle guards on hot restarts / fast retakes. |
| **Post-take ayah hint** | Track `(surah, minAyah, maxAyah)` during active recitation and call `await session.reportRecited(surah: ..., ayahFrom: ..., ayahTo: ...)` right before `session.finish()`. | Don't skip `reportRecited` on tracked takes (SDK 4.1+ uses it to skip redundant post-take searching), and don't invent religious verdicts in UI copy. |
| **Cue playback & DSP** | Mute outgoing mic PCM frames (`muteFor`) during beeps/ayah playback; use `unprocessed` for solo recitation and switch to `voiceCommunication` (`echoCancel: true`) only during live WebRTC calls. | Don't leave hardware noise/echo suppression active on solo Tajweed telemetry, and don't let speaker playback leak into mic capture. |
| **Thresholds & judgement** | Read exact Tajweed vectors and documented rules in [`TAJWEED_RULES_AND_GRADING.md`](TAJWEED_RULES_AND_GRADING.md) and pass engine tests. | Never hardcode unmeasured calibration thresholds, string-diff decoded text against ayah text, or add LLM-based grading. |

---

## 3. Minimal Production Architecture Blueprint

Keep `quran_tarteel` focused on scoring & search, and organize app-side glue into 3 small files:

```text
your_app/lib/engine/
├── app_sdk_runner.dart          # Native lock, timeouts, streamEpoch/minAcceptedEpoch, reportRecited()
├── page_anchor_coordinator.dart # Armed ONLY when no ayah selected; buffers epochs + stripLeadingChars
└── tarteel_engine.dart          # Wires AppSdkRunner + QuranScorer + AutoReanchor + VoiceSearch + Cue Mute
```

### Canonical Flow Diagram

```text
[User presses Record]
   ├── Ayah already selected? ──YES──▶ scorer.setTargetWord(s, a, 0)
   │                                       └─ continuous stream across ayahs & page turns!
   │                                       └─ long stall in surah? ─▶ AutoReanchorFinder
   └── No ayah selected?      ──YES──▶ arm PageAnchor (ayahFilter = visiblePage)
                                           ├─ user swipes unanchored page ─▶ clear discovery & update page
                                           └─ VoiceSearch confirms (s, a, w):
                                                1. disarm PageAnchor
                                                2. strip Isti'adha/Basmalah prefix
                                                3. scorer.setTargetWord(s, a, w)
                                                4. replay trimmed discovery epochs ─▶ continuous stream!

[Session Stop / Manual Ayah Change]
   ├─ Stop / Soft Flush: reportRecited(s, minAyah, maxAyah) ─▶ session.finish() ─▶ scorer.resetBuffer()
   └─ Manual Jump:       minAcceptedEpoch = ++streamEpoch ─▶ scorer.resetBuffer() ─▶ new target
```

---

## 4. Reference Checklist for AI Agents Writing Bindings

Before finishing an integration PR, verify every item:

1. `pubspec.yaml` depends on `quran_tarteel` (no duplicate `quranlab_tajweedformer` version conflicts unless overridden intentionally).
2. `TajweedTakeDecoder.activeHeads` + `defaultTopK` are used when Tajweed diagnostics are enabled, or `wordOnlyHeads` during pure voice search / Tajweed-off mode.
3. If using `TajweedTakeDecoder.decodeSessionStream(...)` or `TajweedSessionBinder`, decide explicitly whether you need `AppSdkRunner`'s multi-take epoch locking or single-session `TajweedSessionBinder`.
4. Continuous recitation across pages never clears `QuranScorer` or re-arms page anchor.
5. Audio cue playback zeroes/mutes PCM input (`muteFor`) during playback + echo decay.
6. Only documented APIs from [`API_GUIDE.md`](API_GUIDE.md), [`HANDS_FREE_PAGE_REANCHOR.md`](HANDS_FREE_PAGE_REANCHOR.md), [`VOICE_SEARCH_AND_REANCHOR.md`](VOICE_SEARCH_AND_REANCHOR.md), and [`TAJWEED_RULES_AND_GRADING.md`](TAJWEED_RULES_AND_GRADING.md) are used.
