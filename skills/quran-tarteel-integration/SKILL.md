---
name: quran-tarteel-integration
description: Build and debug Flutter/Dart Quran recitation tracking, Tajweed checking, skipped/mismatch word handling, voice search, and hands-free Mushaf page tracking apps using quran_tarteel and quranlab_tajweedformer. Use when adding, configuring, or reviewing quran_tarteel APIs in a host app.
compatibility: Dart ^3.11.0, Flutter >=3.44.0, quranlab_tajweedformer ^4.2.2
---

# Integrating `quran_tarteel` Into a Flutter or Dart App

`quran_tarteel` (`2.0.0`) owns Quran alignment, deterministic Tajweed verification, active-track auto-reanchor, and 6,236-ayah fuzzy voice search. The host app owns Mushaf UI, page-number mappings, microphone capture, cue muting, DSP switching, and SDK lifecycle locking.

## 1. Choose the Entry Point

- **Full Flutter app with `quranlab_tajweedformer`:** `import 'package:quran_tarteel/quran_tarteel.dart';` (re-exports `quranlab_tajweedformer`, `scoring.dart`, `TajweedTakeDecoder`, and `TajweedSessionBinder`). Do not pin a conflicting `quranlab_tajweedformer` version in `pubspec.yaml`.
- **Custom ASR / pure-Dart / unit tests:** `import 'package:quran_tarteel/scoring.dart';` and feed `TranscriptionResult` into `QuranScorer.feedTranscript(...)`.
- Reference data (`assets/words_phonemes.json`) is already bundled in `quran_tarteel`. Load with `await QuranRepository.loadBundled()`—do not copy it into the host app's `pubspec.yaml`.

## 2. Standard Integration Recipe (Copy-Paste Ready)

```dart
import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

// 1. Create one client/model at app scope (do not recreate per screen).
final client = await TajweedClient.create(
  const String.fromEnvironment('QURANLAB_KEY'),
  options: const TajweedClientOptions(
    appId: 'com.example.app', // required on unpackaged Windows builds
  ),
);
final model = await client.model(
  onProgress: (done, total) {},
);

// 2. Load bundled phonetic Quran reference.
final repo = await QuranRepository.loadBundled();

// 3. Configure QuranScorer:
//    - Use MatchingStrictness.strict for zero-tolerance Hifz / exact word checking.
//    - Use TrackerConfig.general (below) for fluent recitation & Tajweed grading.
final scorer = QuranScorer(
  repository: repo,
  isTajweed: true,
  config: TrackerConfig.general(
    speed: RecitationSpeed.normal,
    policy: const MatchingPolicy(maxLookbackWords: 0), // recommended: forward-only
    // Find the reader again further on after a slip. Leave these three out to
    // wait at the slip instead (Hifz).
    enableAutoReanchor: true,
    reanchorStallThreshold: 30,
    reanchor: const ReanchorPolicy(allowBackward: false, maxDistRatio: 0.15),
    tajweed: TajweedConfig(
      qalqalahTau: TajweedTakeDecoder.resolveValidatedQalqalahTau(model),
    ),
  ),
);
await scorer.initialize();
scorer.setTargetAyah(1, 1);

// 4. Listen to ordered events. WordPlacementEvent moves cursor; WordVerdictEvent grades.
final eventSub = scorer.onEvent.listen((RecitationEvent event) {
  switch (event) {
    case WordPlacementEvent():
      final key = scorer.keyOf(event.wordIndex, trackId: event.trackId);
      if (key == null) return; // stale track
      // Active cursor: 1-based (key.surah, key.ayah, key.word)
    case WordVerdictEvent():
      final key = scorer.keyOf(event.wordIndex, trackId: event.trackId);
      if (key == null) return;
      if (event.verdict == WordEvaluationVerdict.skipped) {
        // event.tajweedErrors is ALWAYS null here.
        // event.cleanAsr is raw tj3 phonemes, NOT Arabic script.
        if (event.skipReason == SkipReason.skipped) {
          // Truly skipped (no unconsumed ASR left)
        } else if (event.skipReason == SkipReason.mismatch) {
          // Unmatched phonemes in event.cleanAsr vs event.expectedPhonemes
        }
      } else {
        // correct or tajweedWarning (event.skipReason is null)
        // Inspect event.tajweedErrors when isTajweed is true.
      }
    case AyahCompletedEvent():
    case TrackCompletedEvent():
    case AutoReanchorEvent():
      break;
  }
});

// 5. Bind any TajweedSession (model.listen() on mobile/web, model.session() for custom PCM).
final binder = TajweedSessionBinder(
  vocab: model.tokens,
  scorer: scorer,
  onError: (err, st) => debugPrint('SDK error: $err'),
);

final session = await model.listen(
  options: const TajweedSessionOptions(
    heads: TajweedTakeDecoder.activeHeads,
    topK: TajweedTakeDecoder.defaultTopK,
  ),
);
await binder.attach(session);

// 6. On stop: report recited range BEFORE finish/flush.
await session.reportRecited(surah: 1, ayahFrom: 1, ayahTo: 1);
await binder.finishAndFlush(session);

// 7. On controller dispose:
await eventSub.cancel();
await binder.dispose();
scorer.dispose();
```

## 3. Matching Preset & Head Selection Rules

- **Word matching preset (`MatchingStrictness`):**
  - `TrackerConfig(matchingStrictness: MatchingStrictness.strict, ...)`: `maxConsonantEdits: 0`, `maxVowelEdits: 0`, `maxTotalCost: 0.0`, rejects `trailingVowel`, no `altProbs` rescue. Recommend this whenever the user wants **zero-tolerance Hifz / memorization checking** or strict word-by-word grading that turns any wrong word/vowel red immediately.
  - `TrackerConfig.general(...)` (default): `maxConsonantEdits: 3`, `maxVowelEdits: 2`, `maxTotalCost: 6.5` (runtime consonant cap `refCons ~/ 4` + 1 `altProbs >= 0.20` rescue). Recommend this for **everyday fluent recitation, learners, and `isTajweed: true`** so `TajweedEngine` reports exact letter/vowel/duration diagnostics instead of blunt skips.
  - Both presets keep free leading skip in `QuranDictationMatcher`.
  - `RecitationSpeed` (`fast`, `normal`, `slow`) is separate—it only shifts Tajweed duration thresholds.
- **Model heads:** Use `TajweedTakeDecoder.activeHeads` + `defaultTopK` when `isTajweed: true`. Use `TajweedTakeDecoder.wordOnlyHeads` + `requireQalqalahHead: false` for plain tracking or voice search.
- **Custom PCM capture (`record`):** Keep `autoGain: false`, `echoCancel: false`, `noiseSuppress: false` (`AndroidAudioSource.unprocessed` if OEM HAL processes default input) during solo recitation, and mute outgoing frames during speaker playback cues.

## 4. Red-Word (`SkipReason`) Rules

- On every `WordVerdictEvent` where `verdict == WordEvaluationVerdict.skipped`:
  - `isStructuralSkip` is `true`, `tajweedErrors` is `null`.
  - `skipReason` is `SkipReason.skipped` (when `cleanAsr == ''`) or `SkipReason.mismatch` (when `cleanAsr` holds raw tj3 phonemes).
- On multi-word skips, only the **first** skipped word in the contiguous run gets the non-empty `cleanAsr` slice; subsequent skipped words have `cleanAsr == ''` and `SkipReason.skipped`.
- Never render `event.cleanAsr` directly as Mushaf Arabic text. Highlight the expected Uthmani word in red and optionally align `cleanAsr` vs `expectedPhonemes` or run a tight threshold lookup against `words_phonemes.json`.

## 5. Voice Search & Hands-Free Page Tracking

- Use `VoiceSearchController(repository: repo, ignorePrefixes: [...], useAdaptiveErrorRatio: true, allowSuffixFallback: true)`.
- Run page-scoped search (`ayahFilter: (surah, ayah) => ...`) **only when no ayah is selected**. Keep `processRealtime` at `minLength: 6`; lower to `minLength: 2` only on final `stopSearch` when `ayahFilter` is page-scoped.
- Call `voiceSearch.clear()` when the user swipes pages while unanchored.
- When handing off from `AyahSearchMatch m`, anchor with `m.startAyah == m.endAyah ? m.startWordIdx : m.wordIdx` (+1 for 1-based `QuranWordKey.word`), strip any opening Isti'adha/Basmalah phonemes, and replay buffered discovery epochs while keeping `tokens`/`timestamps`/`durations`/`neuralAcoustics` aligned `1:1`.

## 6. Hard Anti-Patterns (DO NOT)

- **Do NOT** call `scorer.resetBuffer()` on silence, breathing pauses, or natural ayah/page advances. Reset only on start/stop, manual jump, or voice-discovery handoff.
- **Do NOT** pass a hardcoded `qalqalahTau`—always use `TajweedTakeDecoder.resolveValidatedQalqalahTau(model)`.
- **Do NOT** expect `event.tajweedErrors` on skipped words or `event.skipReason` on matched words.
- **Do NOT** dispose/recreate `TajweedClient`/`TajweedModel`/`TajweedSession` concurrently—serialize under one async lock with `.timeout(...)` and fence late chunks by `streamEpoch`.
- **Do NOT** ignore backward `AutoReanchorEvent` callbacks in UI to enforce forward-only mode—set `MatchingPolicy(maxLookbackWords: 0)` and `ReanchorPolicy(allowBackward: false)` on the engine.
- **Do NOT** call removed APIs: `TrackerConfig.strict()`, `TrackerConfig.beginner()`, `MatchingStrictness.beginner`, `TajweedConfig.none()`, `CtcWordScorer`, `SkipReason.noise`, `QuranDictationMatcher.alignWord`.
