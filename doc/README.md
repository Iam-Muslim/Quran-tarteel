# `quran_tarteel` Documentation

`quran_tarteel` (`2.0.0`) provides pure-Dart Quran alignment, deterministic Tajweed verification, active-track auto-reanchor, and phonetic voice search around `quranlab_tajweedformer` (`^4.2.2`).

## Guides

| Guide | Covers |
| :--- | :--- |
| [AI_INTEGRATION_GUIDE.md](AI_INTEGRATION_GUIDE.md) | Production DO/DON'T invariants, buffer/epoch discipline, cue muting, DSP switching, and 3-file host-app layout. |
| [API_GUIDE.md](API_GUIDE.md) | Integration modes (`model.listen()`, existing SDK, raw PCM, pure `scoring.dart`), `QuranScorer` controls, exact `MatchingPolicy` defaults, errors, and SDK download/fallback handling. |
| [TAJWEED_RULES_AND_GRADING.md](TAJWEED_RULES_AND_GRADING.md) | `words_phonemes.json` rule taxonomy (`1..11`), `RecitationSpeed` duration tables, `SpanDurationCalculator`, Qalqalah burst scoring, late errors (`revision`), `TajweedConfig`, and `ReciterError`. |
| [SKIPPED_AND_MISMATCH_HANDLING.md](SKIPPED_AND_MISMATCH_HANDLING.md) | Red-word `SkipReason` (`skipped` vs `mismatch`), raw tj3 `cleanAsr` mapping patterns, multi-word skips, and choosing `MatchingStrictness.strict` vs `general`. |
| [VOICE_SEARCH_AND_REANCHOR.md](VOICE_SEARCH_AND_REANCHOR.md) | `VoiceSearchController` (`ayahFilter`, `minLength`, `ignorePrefixes`), local lookback, and `AutoReanchorFinder` active-track stall recovery. |
| [HANDS_FREE_PAGE_REANCHOR.md](HANDS_FREE_PAGE_REANCHOR.md) | Host-app blueprint for page-scoped hands-free Mushaf tracking and multi-epoch `QuranScorer` handoff. |

AI discovery files at repo root: [`../llms.txt`](../llms.txt), [`../AGENTS.md`](../AGENTS.md), and [`../skills/quran-tarteel-integration/SKILL.md`](../skills/quran-tarteel-integration/SKILL.md).

## Data Flow

```text
Microphone / PCM Stream
  ├─ Mobile/Web mic: model.listen(...)
  ├─ Desktop (record): TajweedRecorder().start(model)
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
(PhoneticSearch Worker)                  │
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
├── quran_tarteel.dart                # Full entrypoint: re-exports quranlab_tajweedformer + scoring.dart + TajweedTakeDecoder + TajweedSessionBinder
├── scoring.dart                      # Pure scoring entrypoint: QuranScorer + exported config/core/reference/search/tajweed types
└── src/
    ├── calibration.dart              # CalibrationProfile parser for model.calibration JSON
    ├── config.dart                   # RecitationSpeed, TajweedConfig, MatchingStrictness, MatchingPolicy, ReanchorPolicy, TrackerConfig
    ├── core_types.dart               # WordEvaluationVerdict, SkipReason, QuranWordKey, QuranTarteelException, PhoneticSymbols, TokenNeuralAcoustics, TranscriptionResult
    ├── sdk_bridge.dart               # TajweedTakeDecoder
    ├── reference/
    │   ├── quran_repository.dart     # In-memory Surah/Ayah cache & QuranTrack builder
    │   └── words_phonemes_loader.dart # Strict words_phonemes.json parser, WordTajweedRule, ComposedWord, QuranVerse
    ├── dictation/
    │   ├── auto_reanchor.dart        # AutoReanchorFinder (active-track fuzzy scan + Mutashabihat guard)
    │   ├── sequencer.dart            # DictationSequencer (direct commit, lookahead, lookback, SkipReason, auto-reanchor, revision-2 for undecided Tajweed checks)
    │   ├── word_matcher.dart         # DP QuranDictationMatcher (free leading skip, altProbs rescue, trailingVowel check), VariantWordMatcher
    │   ├── worker.dart               # RecitationEvent hierarchy, WordVerdictEvent.skipReason, PhonemeAlignmentIsolate
    │   └── worker_transport_{io,web}.dart
    ├── search/
    │   ├── fuzzy_matcher.dart        # 64-bit Myers bit-parallel + DP fallback near-matcher
    │   ├── search_transport_{io,web}.dart
    │   └── voice_search.dart         # PhoneticSearch index + VoiceSearchController
    └── tajweed/
        ├── tajweed_engine.dart       # SpanDurationCalculator, TajweedEngine
        └── tajweed_types.dart        # TajweedRuleType (1..11), AcousticThreshold tables, TajweedRule hierarchy, ReciterError
```
