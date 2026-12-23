<div align="center">

### الحمد لله رب العالمين • بفضل الله و برحمته

</div>

# Example App

This example demonstrates real-time Quran recitation tracking, deterministic Tajweed verification, and voice search using `quran_tarteel` with `quranlab_tajweedformer`.

## Setup

1. Notice `words_phonemes.json` is already bundled inside `quran_tarteel` (`QuranRepository.loadBundled()` / `loadAsset()`) — no manual copy needed in `example/assets`.
2. Fetch dependencies and run with your free QuranLab API key (from [sdk.quranlab.ai](https://sdk.quranlab.ai)):

```bash
flutter pub get
flutter run --dart-define=QURANLAB_KEY=qlk_v1_your_api_key_here
```

## What This Demonstrates

1. **Direct SDK Ownership:** `TajweedClient`, `TajweedModel`, and `TajweedSession` owned directly by the app screen and bound to `QuranScorer` via `TajweedSessionBinder`.
2. **Native SDK Microphone Capture:** Standard `model.listen()` capture bound directly into `TajweedSessionBinder`.
3. **Word Evaluation Colors:**
   - **Lead Cursor:** Currently awaited word.
   - **Green:** Recited correctly with valid Tajweed.
   - **Yellow:** Recited correctly with a Tajweed timing/burst warning.
   - **Red:** Mispronounced or skipped word (`WordEvaluationVerdict.skipped` with `skipReason`: `SkipReason.skipped` or `SkipReason.mismatch` and raw tj3 `cleanAsr`).
4. **Voice Navigation:** Real-time phonetic verse lookup via `VoiceSearchController`.
5. **Matching Presets:** Pick `MatchingStrictness.strict` for zero-tolerance Hifz/exact word grading, or `TrackerConfig.general(...)` for everyday recitation and Tajweed grading.
