# `quran_tarteel` Documentation

`quran_tarteel` wraps pure-Dart Quran alignment, deterministic Tajweed verification, and phonetic search around the official `quranlab_tajweedformer` SDK (`^4.2.2`).

## Guides

| Guide | Covers |
| :--- | :--- |
| **[AI Agent & Developer Integration Guide](AI_INTEGRATION_GUIDE.md)** | Start here when wiring a production app (human or AI coding agent): strict DO/DON'T invariants (continuous buffer rule, unanchored-only page search, stale-epoch filtering, native lifecycle lock, cue mute, DSP switching) and copy-paste app layout. |
| **[API, SDK Wiring & Configuration](API_GUIDE.md)** | Official SDK wiring (`TajweedClient` -> `TajweedModel` -> `TajweedSession`), `TajweedSessionBinder`, `TajweedTakeDecoder`, custom/raw PCM (`model.session()`, Android DSP flags, `pumpPcm16`), pure-Dart `scoring.dart`, `TrackerConfig`, `MatchingPolicy`, production guardrails (Section 7), and error handling. |
| **[Voice Search & Auto-Reanchor](VOICE_SEARCH_AND_REANCHOR.md)** | `VoiceSearchController` (`ayahFilter`, `minLength`), `PhoneticSearch`, prefix ignoring, adaptive ratios, uniqueness detection, optional local lookback, and `AutoReanchorFinder` active-track stall recovery. |
| **[Hands-Free Per-Page Auto-Reanchor](HANDS_FREE_PAGE_REANCHOR.md)** | Blueprint for Mushaf apps & AI agents: wiring page-scoped `ayahFilter`, short-verse `minLength` handling, Mutashabihat disambiguation, and `QuranScorer` handoff without storing page layouts in `quran_tarteel`. |
| **[Tajweed Rules & Grading](TAJWEED_RULES_AND_GRADING.md)** | `words_phonemes.json` rule taxonomy (`1..11`), `TajweedConfig`, `RecitationSpeed` duration tables, `SpanDurationCalculator`, per-span grading, Qalqalah burst scoring, and `WordPlacementEvent` / `WordVerdictEvent` / `ReciterError`. |

## Data Flow

```text
  Microphone / PCM Stream
    ├─ Mobile/Web mic: model.listen(...)
    ├─ Desktop (`record`): TajweedRecorder().start(model)
    └─ Custom / Raw PCM: RecordConfig(DSP off) ──► pumpPcm16 ──► session.pushInt16(Int16List)
                           │
                           ▼
              quranlab_tajweedformer SDK
     (TajweedClient ──► TajweedModel ──► TajweedSession)
                           │
           ┌───────────────┴───────────────┐
           │ Voice Search / ASR Only       │ Full Recitation Scoring
           ▼                               ▼
  TajweedTakeDecoder              TajweedSessionBinder
   (TranscriptionResult)                   │
           │                               ▼
           ▼                          QuranScorer
  VoiceSearchController        (Token Expansion)
  (PhoneticSearch Isolate)                 │
   ──► VoiceSearchResult                   ▼
                                PhonemeAlignmentIsolate
                             ┌─────────────┴─────────────┐
                             ▼                           ▼
                    DictationSequencer            TajweedEngine
               (DP Word Match + Lookahead    (Blank Attribution +
                + Lookback + AutoReanchor)     Qalqalah / Duration)
                             │                           │
                             └─────────────┬─────────────┘
                                           ▼
                          RecitationEvent (WordPlacementEvent / WordVerdictEvent / AyahCompletedEvent / TrackCompletedEvent / AutoReanchorEvent)
```

## Module Layout (`lib/`)

```text
lib/
├── quran_tarteel.dart              # Main entrypoint: re-exports quranlab_tajweedformer + scoring.dart + TajweedTakeDecoder + TajweedSessionBinder
├── scoring.dart                    # Pure-Dart entrypoint: QuranScorer + exported config/core/reference/search/tajweed types
└── src/
    ├── calibration.dart            # CalibrationProfile parser for model.calibration JSON
    ├── config.dart                 # RecitationSpeed, TajweedConfig, MatchingStrictness, MatchingPolicy, ReanchorPolicy, TrackerConfig
    ├── core_types.dart             # WordEvaluationVerdict, QuranWordKey, QuranTarteelException, PhoneticSymbols, TokenNeuralAcoustics, TranscriptionResult
    ├── sdk_bridge.dart             # TajweedTakeDecoder
    ├── reference/
    │   ├── quran_repository.dart   # In-memory Surah/Ayah cache & QuranTrack builder
    │   └── words_phonemes_loader.dart # Strict words_phonemes.json parser, WordTajweedRule, ComposedWord, QuranVerse
    ├── dictation/
    │   ├── auto_reanchor.dart      # AutoReanchorFinder (active-track fuzzy scan + Mutashabihat guard)
    │   ├── sequencer.dart          # DictationSequencer (direct commit, lookahead, optional lookback, auto-reanchor, pending Qalqalah revision-2)
    │   ├── word_matcher.dart       # DP QuranDictationMatcher, trailing wait & edit caps, VariantWordMatcher
    │   ├── worker.dart             # RecitationEvent hierarchy, AutoReanchorEvent, PhonemeAlignmentIsolate
    │   └── worker_transport_{io,web}.dart
    ├── search/
    │   ├── fuzzy_matcher.dart      # 64-bit Myers bit-parallel + DP fallback near-matcher
    │   ├── search_transport_{io,web}.dart
    │   └── voice_search.dart       # PhoneticSearch index + VoiceSearchController
    └── tajweed/
        ├── tajweed_engine.dart     # SpanDurationCalculator, TajweedEngine
        └── tajweed_types.dart      # TajweedRuleType (1..11), AcousticThreshold tables, TajweedRule hierarchy, ReciterError
```
