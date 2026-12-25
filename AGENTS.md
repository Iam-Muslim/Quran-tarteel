# AGENTS.md

## Commands
- Install deps: `flutter pub get`
- Analyze: `dart analyze lib test`
- Test all: `flutter test`
- Run example: `cd example && flutter run --dart-define=QURANLAB_KEY=qlk_v1_...`

## Repo Overview
- `quran_tarteel` (`2.0.0`, Dart `^3.11.0`, Flutter `>=3.44.0`) wraps pure-Dart Quran alignment, deterministic Tajweed checking, active-track auto-reanchor, and voice search around `quranlab_tajweedformer: ^4.2.2`.
- `lib/quran_tarteel.dart`: re-exports `quranlab_tajweedformer`, `scoring.dart`, `TajweedTakeDecoder`, and `TajweedSessionBinder`.
- `lib/scoring.dart`: standalone scoring layer (`QuranRepository`, `QuranScorer`, `VoiceSearchController`, `TrackerConfig`, `TajweedConfig`, `SkipReason`, events, Tajweed types). Only `QuranRepository.loadBundled()` / `loadAsset()` uses `package:flutter/services.dart`.
- `assets/words_phonemes.json`: bundled single source of truth for phonemes, variants, and Tajweed rules (`1..11`). Never hardcode Arabic letters or rule sites in Dart.
- Consumer-app integration skill: `skills/quran-tarteel-integration/SKILL.md`.

## Verified Rules & API Truth
- **General preset (default):** `TrackerConfig.general(...)` (`MatchingStrictness.general`: `maxConsonantEdits: 3`, `maxVowelEdits: 2`, `maxTotalCost: 6.5`; runtime consonant cap `refCons ~/ 4` plus up to 1 `altProbs >= 0.20` rescue). Best for everyday fluent recitation and when `isTajweed: true` so `TajweedEngine` grades errors in context.
- **Strict preset:** `MatchingStrictness.strict` uses `maxConsonantEdits: 0`, `maxVowelEdits: 0`, `maxTotalCost: 0.0`, rejects `trailingVowel`, and disables `altProbs` rescue. On stop (`!speech || isFinal`), allows dropping one non-doubled trailing short vowel (waqf) when `refCons >= 2`; holds prefix-extension while `speech == true`. Best for zero-tolerance Hifz / memorization checking and strict word-by-word grading. Both presets keep free leading skip in `QuranDictationMatcher`.
- **Separate speed vs strictness:** `RecitationSpeed` (`fast`, `normal`, `slow`) affects only Tajweed duration thresholds, not word matching.
- **Events:** `WordPlacementEvent` moves cursor (`keyOf(wordIndex, trackId: event.trackId)`, 1-based `QuranWordKey`); `WordVerdictEvent` carries grading state (`correct`, `tajweedWarning`, `skipped`).
- **Red words:** Every `WordEvaluationVerdict.skipped` event sets `isStructuralSkip: true`, `skipReason` (`SkipReason.skipped` when `asrSkipped` is empty, `SkipReason.mismatch` otherwise), raw tj3 `cleanAsr`, `expectedPhonemes`, and `tajweedErrors: null`. On multi-word skips, only the first skipped word gets the non-empty `cleanAsr` slice.
- **Qalqalah:** Pass `qalqalahTau: TajweedTakeDecoder.resolveValidatedQalqalahTau(model)` when `checkQalqalah: true`; with `null`, `QuranTarteelErrorCode.missingCalibrationThreshold` reaches `onEvent` and only the Qalqalah check is left out.
- **Local lookback:** `MatchingPolicy.maxLookbackWords` defaults to `8` (`lookbackTargetVerdicts: {skipped, tajweedWarning}`); docs recommend `0` for predictable forward-only tracking (pair with `ReanchorPolicy(allowBackward: false)` if `enableAutoReanchor: true`). With `0`, a wrong auto-reanchor jump is not undone either.
- **Buffer discipline:** Never call `scorer.resetBuffer()` on silence, breathing pauses, or natural ayah/page transitions. Reset only on start/stop, manual jump, or voice-discovery handoff.

## Boundaries
- Keep Mushaf UI, page-number tables, audio capture, cue muting, DSP switching, native SDK locking, and fallback ASR routing in the host app—never in `quran_tarteel`.
- Do NOT document removed/unimplemented APIs (`CtcWordScorer`, `TrackerConfig.strict()`, `TrackerConfig.beginner()`, `MatchingStrictness.beginner`, `TajweedConfig.none()`, `SkipReason.noise`, `QuranDictationMatcher.alignWord`).
- Keep changes minimal and strictly scoped to the task. Avoid duplicating reference tables across docs; link to the canonical file in `doc/`.
