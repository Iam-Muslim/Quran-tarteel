# AI Agent & Developer Integration Guide (`quran_tarteel`)

> **Audience:** Human developers and AI coding agents integrating `quran_tarteel` (+ `quranlab_tajweedformer`) into a Flutter or pure-Dart Quran app.

---

## 1. Choose the Right Integration Mode

1. **Pure-Dart / External ASR (`package:quran_tarteel/scoring.dart`):**
   - For custom recognizers or unit tests without native SDK binaries. Feeds `QuranScorer` / `VoiceSearchController` via `TranscriptionResult`.
2. **Standard Flutter App (`model.listen()` + `TajweedSessionBinder`):**
   - Default for most apps; no extra audio plugin needed. Import `package:quran_tarteel/quran_tarteel.dart` (re-exports `quranlab_tajweedformer`).
3. **Custom PCM Audio (`model.session()` + `record` / native audio):**
   - Use when you need cue-playback software muting, solo-vs-call DSP switching, or an offline ASR fallback. Keep audio routing in your app layer.

---

## 2. Runtime Invariants (DO / DON'T)

| Rule | DO | DON'T |
| :--- | :--- | :--- |
| **Continuous buffer discipline** | Keep `QuranScorer` and the active ASR session streaming continuously across natural ayah advances, breathing pauses, and Mushaf page boundaries. | Don't call `scorer.resetBuffer()` mid-recitation or on automatic ayah/page progression. Reset only on manual selection, stop, or voice-discovery handoff. |
| **Page anchor scope** | Run page-scoped `VoiceSearchController` **only when no ayah is selected**. | Don't run page search when an ayah is already active. Mid-track long stalls (e.g., 100+ unmatched phonemes) belong to `AutoReanchorFinder`. |
| **Multi-epoch search handoff** | Buffer a `List<TranscriptionResult>` during discovery, trim opening Isti'adha / Basmalah phonemes in your app helper while keeping `tokens`/`timestamps`/`durations`/`neuralAcoustics` aligned 1:1, then call `scorer.setTargetWord(...)` and replay. | Don't replay only the last partial chunk or pass unstripped opening formulas into ayah #2+ scoring. |
| **Stale-chunk gating** | Increment `streamEpoch` on every take reset; advance `minAcceptedEpoch` on hard reset/dispose and drop chunks with `streamEpoch < minAcceptedEpoch`. | Don't let trailing chunks from a previous take emit after a manual jump. |
| **Native SDK lifecycle** | Serialize `TajweedClient.create`/`close`, `client.model`, and `model.listen`/`model.session` under one async lock with `.timeout(...)`, awaiting pending close before reopening. | Don't dispose/recreate native handles concurrently. |
| **Post-take ayah hint** | Track `(surah, minAyah, maxAyah)` during active recitation and call `await session.reportRecited(surah: ..., ayahFrom: ..., ayahTo: ...)` right before `session.finish()`. | Don't skip `reportRecited` on tracked takes (SDK 4.1+ uses it to skip redundant post-take searching). |
| **Cue playback & DSP** | Mute outgoing PCM frames during beeps/ayah playback; keep `autoGain`, `echoCancel`, `noiseSuppress` `false` (`AndroidAudioSource.unprocessed`) in solo mode and switch to `voiceCommunication` (`echoCancel: true`) only during active WebRTC calls. | Don't leave hardware noise/echo suppression active on solo Tajweed telemetry, and don't let speaker playback leak into mic capture. |
| **Thresholds & grading** | Pick `MatchingStrictness.strict` for zero-tolerance Hifz/exact checking or `TrackerConfig.general(...)` for everyday recitation and `isTajweed: true`; always pass `TajweedTakeDecoder.resolveValidatedQalqalahTau(model)` for Qalqalah, and handle `event.skipReason` + raw `event.cleanAsr` on `WordEvaluationVerdict.skipped` ([`TAJWEED_RULES_AND_GRADING.md`](TAJWEED_RULES_AND_GRADING.md), [`SKIPPED_AND_MISMATCH_HANDLING.md`](SKIPPED_AND_MISMATCH_HANDLING.md)). | Don't hardcode unmeasured thresholds, leave `general` on when users expect zero-tolerance strict checking, expect `tajweedErrors` on skipped words, or render `cleanAsr` directly as Arabic script. |
| **Local lookback policy** | Disable local lookback (`MatchingPolicy(maxLookbackWords: 0)`) unless your app explicitly wants automatic backward jumps and cleared highlights. If enabled, configure `lookbackTargetVerdicts` deliberately (default `{skipped, tajweedWarning}`). | Don't assume lookback clears green (`correct`) words under default settings, and set `ReanchorPolicy(allowBackward: false)` too if `enableAutoReanchor: true` should be forward-only. |

---

## 3. Suggested App-Side Layout

`quran_tarteel` intentionally ships no UI, audio, or lifecycle wrapper. In your host app, separate integration into 3 small files (names are suggestions, not package APIs):

```text
your_app/lib/engine/
├── sdk_runner.dart          # Native lock, timeouts, streamEpoch gating, reportRecited()
├── page_anchor.dart         # Armed ONLY when no ayah selected; buffers epochs + prefix trim
└── tarteel_engine.dart      # Wires SDK runner + QuranScorer + VoiceSearch + cue mute
```

### Flow

```text
[User presses Record]
   ├── Ayah already selected? ──YES──▶ scorer.setTargetWord((surah: s, ayah: a, word: 1))
   │                                       └─ continuous stream across ayahs & page turns
   │                                       └─ long stall in track? ─▶ AutoReanchorFinder
   └── No ayah selected?      ──YES──▶ arm page search (ayahFilter = visiblePage)
                                           ├─ user swipes unanchored page ─▶ clear discovery & update page
                                           └─ VoiceSearch confirms (s, a, w):
                                                1. disarm page search
                                                2. strip Isti'adha/Basmalah prefix
                                                3. scorer.setTargetWord((surah: s, ayah: a, word: w))
                                                4. replay trimmed discovery epochs

[Session Stop / Manual Ayah Change]
   ├─ Stop / Flush: reportRecited(s, minAyah, maxAyah) ─▶ session.finish() ─▶ scorer.resetBuffer()
   └─ Manual Jump:  advance minAcceptedEpoch ─▶ scorer.resetBuffer() ─▶ new target
```

---

## 4. Integration Checklist

1. `pubspec.yaml` depends on `quran_tarteel` (avoid conflicting `quranlab_tajweedformer` version pins).
2. Use `TajweedTakeDecoder.activeHeads` + `defaultTopK` when Tajweed grading is enabled, or `wordOnlyHeads` for pure word tracking / voice search.
3. Never call `scorer.resetBuffer()` or re-arm page search on natural page turns.
4. Mute outgoing PCM frames during speaker playback + echo decay.
5. Verify all referenced APIs against [`API_GUIDE.md`](API_GUIDE.md), [`SKIPPED_AND_MISMATCH_HANDLING.md`](SKIPPED_AND_MISMATCH_HANDLING.md), [`HANDS_FREE_PAGE_REANCHOR.md`](HANDS_FREE_PAGE_REANCHOR.md), [`VOICE_SEARCH_AND_REANCHOR.md`](VOICE_SEARCH_AND_REANCHOR.md), and [`TAJWEED_RULES_AND_GRADING.md`](TAJWEED_RULES_AND_GRADING.md).
