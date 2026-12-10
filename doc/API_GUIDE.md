# API, SDK Wiring & Configuration Guide

## 1. Using `quranlab_tajweedformer` Directly (No Wrapper Layer)

`quranlab_tajweedformer` (`^4.2.1`) is designed around four standard calls that `quran_tarteel` re-exports directly:

```dart
final client = await TajweedClient.create(
  const String.fromEnvironment('QURANLAB_KEY'),
  options: const TajweedClientOptions(
    appId: 'com.example.app', // required on unpackaged Windows builds
  ),
);
final model = await client.model(
  onProgress: (done, total) { /* optional progress bar */ },
);
```

Notes on SDK behavior:
- **Process singleton:** `TajweedClient.create(key)` is idempotent for the same key (even across hot restarts). Keep `client` and `model` alive at app scope rather than recreating per screen.
- **Built-in microphone (`model.listen()`):** Handles permissions, interruptions, route changes, and backgrounding on Android (with a 60s capture backlog in Android SDK 4.1.1+ so slow devices never lose audio), iOS, and Web. On Windows/Linux, `model.listen()` throws `TajweedErrorCode.runtimeUnsupported` because the C SDK has no microphone — pair with [`quranlab_tajweedformer_record`](https://pub.dev/packages/quranlab_tajweedformer_record) (`^4.2.1`) (`TajweedRecorder().start(model)`) or push PCM into `model.session()`.
- **On Web:** Ensure your Content-Security-Policy and Service Worker do not block `quranlab_tajweedformer`'s cross-origin loader, worker, or model requests. Copy [`doc/web/sw.js`](web/sw.js) as a ready-to-use COOP/COEP + cross-origin passthrough template if your host needs it.
- **No API key yet?** You can still import [`package:quran_tarteel/scoring.dart`](../lib/scoring.dart) with `QuranRepository.loadBundled()` / `QuranRepository.fromJsonString(...)` and feed `QuranScorer` from any `TranscriptionResult` stream.

---

## 2. Choose Your Integration Mode

### Mode A: Full SDK + Recitation Scoring (`TajweedSessionBinder`)
Use when building from scratch with `quranlab_tajweedformer` + `quran_tarteel.dart`.

```dart
import 'package:flutter/services.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

// 1. Initialize SDK once (e.g. app startup)
final client = await TajweedClient.create(apiKey);
final model = await client.model();

// 2. Load bundled words_phonemes.json into QuranRepository
final repo = await QuranRepository.loadBundled();

// 3. Configure and start QuranScorer
final qalqalahTau = TajweedTakeDecoder.resolveValidatedQalqalahTau(model);
final scorer = QuranScorer(
  repository: repo,
  isTajweed: true,
  config: TrackerConfig(
    recitationSpeed: RecitationSpeed.normal,
    tajweed: TajweedConfig(qalqalahTau: qalqalahTau),
  ),
);
await scorer.initialize();
scorer.setTargetAyah(112, 1);

// 4. Listen to results
scorer.onWordEvaluated.listen((WordMatchedEvent event) { /* ... */ });
scorer.onAutoReanchored.listen((AutoReanchorEvent event) { /* ... */ });

// 5. Bind sessions per recording take
final binder = TajweedSessionBinder(
  vocab: model.tokens,
  scorer: scorer,
  onError: (error, stackTrace) { /* handle SDK error */ },
);

final session = await model.listen(
  options: const TajweedSessionOptions(
    heads: TajweedTakeDecoder.activeHeads,
    topK: TajweedTakeDecoder.defaultTopK,
  ),
);
await binder.attach(session);

// Stop take:
await binder.finishAndFlush(session);

// Dispose when leaving screen/controller:
await binder.dispose();
scorer.dispose();
```

### Mode B: Existing App Already Configured `quranlab_tajweedformer` (Add Scoring Only)
If your app already creates `TajweedClient`, holds a `TajweedModel`, and starts `TajweedSession`s:

1. Ensure sessions request `TajweedTakeDecoder.activeHeads` (`['log_probs', 'attr_qalqalah', 'conf']`) and `topK: TajweedTakeDecoder.defaultTopK` (`6`) when grading Tajweed (`TajweedTakeDecoder.wordOnlyHeads` = `['log_probs', 'conf']` suffices for plain tracking/search).
2. Load `words_phonemes.json` directly into `QuranRepository`:
   ```dart
   final repo = QuranRepository.fromJsonString(wordsPhonemesJson);
   ```
3. Create `QuranScorer` + `TajweedSessionBinder` and attach your existing `TajweedSession`:
   ```dart
   final scorer = QuranScorer(
     repository: repo,
     config: TrackerConfig(
       tajweed: TajweedConfig(
         qalqalahTau: TajweedTakeDecoder.resolveValidatedQalqalahTau(model),
       ),
     ),
   );
   await scorer.initialize();
   scorer.setTargetAyah(surah, ayah);

   final binder = TajweedSessionBinder(vocab: model.tokens, scorer: scorer);
   await binder.attach(existingSession);
   ```
`TajweedSessionBinder` never disposes `model` or `client`, and `binder.finishAndFlush(session)` finishes the session cleanly and feeds final heads to `scorer`.

### Mode C: Custom PCM or Raw Audio Input (`model.session()` + `pumpPcm16`)
Use `model.listen()` by default on Android, iOS, and Web. Only switch to `model.session()` when:
- Capturing on Windows or Linux (`TajweedRecorder` from `quranlab_tajweedformer_record` wraps `model.session()` + `pumpPcm16` for standard desktop capture), or
- Supplying a custom `AudioRecorder` / audio pipeline (e.g., requesting Android's unprocessed mic source, software muting while reciting playback plays, or coexisting with a WebRTC call).

> **Important for Raw Model Input (Disable Solo DSP Flags):**
> TajweedFormer V4 grades fine acoustic cues (Madd vowel length, Qalqalah burst release, Ghunnah nasality, and consonant place). If you capture PCM manually with `package:record`, **keep hardware/OS speech DSP disabled** in solo recitation (`autoGain: false`, `echoCancel: false`, `noiseSuppress: false`) so AGC/NS/AEC do not distort vowel tails or suppress weak consonants:
> - `record_android`'s `AudioEffectsManager` explicitly sets Android `AutomaticGainControl`, `AcousticEchoCanceler`, and `NoiseSuppressor` `.enabled` from those three booleans.
> - On Android, `RecordConfig.androidConfig` defaults to `AndroidAudioSource.defaultSource`; if a device's OEM HAL still applies processing on `defaultSource`, set `AndroidRecordConfig(audioSource: AndroidAudioSource.unprocessed)` (or switch to `voiceCommunication` / `speakerphone: true` only while sharing the mic with an active WebRTC call).
> - Note: `TajweedRecorder` in `quranlab_tajweedformer_record` (`^4.2.1`, over `record ^7.2.0`) uses a fixed `const RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: 16000, numChannels: 1)` (where `autoGain`, `echoCancel`, `noiseSuppress` default to `false`, `audioRouteChange` defaults to `AudioRouteChangeMode.pause`, and `androidConfig` is default) and `pumpPcm16` buffers backpressure cleanly without dropping captured chunks when `session.pushInt16` waits. Use `AudioRecorder` directly below whenever you need custom `androidConfig` / `iosConfig` / `audioRouteChange`, software playback muting, or WebRTC call toggling.

```dart
import 'dart:async';

import 'package:quranlab_tajweedformer_record/quranlab_tajweedformer_record.dart';
import 'package:record/record.dart';

final session = await model.session(
  options: const TajweedSessionOptions(
    heads: TajweedTakeDecoder.activeHeads,
    topK: TajweedTakeDecoder.defaultTopK,
  ),
);
await binder.attach(session);

final recorder = AudioRecorder();
final stream = await recorder.startStream(
  const RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: 16000,
    numChannels: 1,
    // Keep speech DSP off in solo mode so TajweedFormer receives raw acoustic frames:
    autoGain: false,
    echoCancel: false,
    noiseSuppress: false,
    androidConfig: AndroidRecordConfig(
      audioSource: AndroidAudioSource.unprocessed,
      manageBluetooth: false,
    ),
  ),
);

// pumpPcm16 (from quranlab_tajweedformer_record) handles odd-byte carry & Int16LE framing
// and pushes directly into session.pushInt16 (or pass your own Float32List/Int16List to push/pushInt16):
unawaited(pumpPcm16(stream, session.pushInt16));

// Stop:
await recorder.stop();
await binder.finishAndFlush(session);
```

### Mode D: Model Output Only (ASR Tokens & Neural Scores Without Quran Alignment)
Use `TajweedTakeDecoder` directly when you only want phonetic text, token timestamps, `qalqalahScore`, `confScore`, and `altProbs`:

```dart
final session = await model.listen(
  options: const TajweedSessionOptions(
    heads: TajweedTakeDecoder.activeHeads,
    topK: TajweedTakeDecoder.defaultTopK,
  ),
);

await for (final result in TajweedTakeDecoder.decodeSessionStream(
  session,
  vocab: model.tokens,
)) {
  // result.text, result.tokens, result.timestamps, result.durations, result.neuralAcoustics
}
```
- Pass `requireQalqalahHead: false` if your session uses `TajweedTakeDecoder.wordOnlyHeads`.
- On `session.finish()`, call `decoder.decodeFinishedHeads(heads)` to decode the full finalized take.

### Mode E: Pure-Dart Scoring (`package:quran_tarteel/scoring.dart`)
Zero Flutter or `record` imports — usable in server/CLI Dart tools, unit tests, or custom ASR wrappers:

```dart
import 'package:quran_tarteel/scoring.dart';

final repo = QuranRepository.fromJsonString(wordsPhonemesJson);
final scorer = QuranScorer(
  repository: repo,
  isTajweed: true,
  config: TrackerConfig(tajweed: TajweedConfig(qalqalahTau: 0.50)),
);
await scorer.initialize();
scorer.setTargetSurah(1);
scorer.feedTranscript(transcriptionResult);
```

---

## 3. Navigation & Runtime Control on `QuranScorer`

| Method | Effect |
| :--- | :--- |
| `setTarget({required int surah, int? ayah, int? wordIndex})` | Dispatches to Surah, Ayah, or 0-based word within Ayah. |
| `setTargetSurah(int surah, {int startGlobalWord = 0})` | Loads Surah phonemes and Tajweed rules into the worker and resets the segment cursor. |
| `setTargetAyah(int surah, int ayah)` | Loads Surah if needed and jumps to the first word of 1-based `ayah`. |
| `setTargetWord({required int surah, required int ayah, required int wordIndex})` | Jumps to 0-based `wordIndex` within 1-based `(surah, ayah)`. |
| `jumpToWord(int globalWordIndex)` | Seeks cursor within active Surah (`0 <= index <= surahWords.length`) and clears pending words from `>= index`. |
| `resetBuffer()` | Starts a new ASR transcript buffer segment while keeping committed Surah word progress intact. |
| `setTajweedMode(bool active)` | Toggles Tajweed evaluation at runtime. |
| `updateConfig(TrackerConfig newConfig)` | Updates speed, strictness, policy, reanchor, and Tajweed config at runtime. |
| `updateTajweedConfig(TajweedConfig newTajweedConfig)` | Updates only Tajweed toggles/threshold at runtime. |
| `dispose()` | Stops background worker and closes streams. Subsequent mutators throw `QuranTarteelErrorCode.disposed`. |

`TranscriptionResult` Contract for Custom Producers:
- `feedTranscript(result)` expects **cumulative** partial transcripts per stream epoch (`result.streamEpoch`).
- When switching takes or resetting segments without calling `resetBuffer()`, increment `streamEpoch`; `QuranScorer` auto-resets segment state when `streamEpoch` changes on non-final results.
- `QuranScorer` trims consumed text offsets automatically as `PhonemeAlignmentIsolate` emits `BufferTrimmedEvent` (keeping a 20-char cushion).

---

## 4. Configuration Reference

### `TrackerConfig`
Presets:
- `const TrackerConfig()` / `TrackerConfig.normal()`: `RecitationSpeed.normal`, `MatchingStrictness.normal`, `enableAutoReanchor: false`
- `TrackerConfig.fast()`: `RecitationSpeed.fast`, `MatchingStrictness.easy`, `enableAutoReanchor: true`
- `TrackerConfig.easy()`: `RecitationSpeed.fast`, `MatchingStrictness.easy`, `enableAutoReanchor: false`
- `TrackerConfig.strict()`: `RecitationSpeed.slow`, `MatchingStrictness.hard`, `enableAutoReanchor: false`

Fields:
- `recitationSpeed` (`RecitationSpeed`: `fast`, `normal`, `slow`): Selects harakat duration thresholds in `TajweedEngine`.
- `matchingStrictness` (`MatchingStrictness`: `easy`, `normal`, `hard`): Selects default `MatchingPolicy` when `policy` is `null`.
- `policy` (`MatchingPolicy?`): Explicit DTW & consonant gate overrides.
- `enableAutoReanchor` (`bool`, default `false`): Enables forward recovery when dictation stalls.
- `reanchorStallThreshold` (`int`, default `100`): Minimum unconsumed phonetic chars before auto-reanchor probes.
- `reanchor` (`ReanchorPolicy`): Fine-grained query window and ambiguity thresholds.
- For initial hands-free Mushaf page entry, multi-Surah pages, backward page jumps, or short-verse lookup (outside single-Surah forward recovery), pair `QuranScorer` with scoped `VoiceSearchController` (`ayahFilter` & `minLength`) — see **[Voice Search & Auto-Reanchor](VOICE_SEARCH_AND_REANCHOR.md)** and **[Hands-Free Per-Page Auto-Reanchor](HANDS_FREE_PAGE_REANCHOR.md)**.
- `tajweed` (`TajweedConfig`): Per-rule toggles and `qalqalahTau`.

### `MatchingPolicy` Defaults by `MatchingStrictness`

| Field | `easy` | `normal` (default) | `hard` |
| :--- | :---: | :---: | :---: |
| `defaultMaxPathCost` | `0.38` | `0.30` | `0.22` |
| `shortWordPathCost` (<=2 cons) | `0.35` | `0.26` | `0.20` |
| `mediumWordPathCost` (<=4 cons) | `0.35` | `0.30` | `0.22` |
| `skipMaxPathCost` | `0.30` | `0.25` | `0.18` |
| `maxSkipWords` | `2` | `2` | `1` |
| `acousticConfusionCost` | `0.15` | `0.20` | `0.35` |
| `minAltProbThreshold` | `0.015` | `0.02` | `0.15` |
| `standardInsertionCost` | `0.60` | `0.75` | `1.00` |
| `standardDeletionCost` | `0.80` | `1.00` | `1.00` |
| `maxTokenDurationAllowed` (s) | `3.0` | `2.5` | `2.0` |
| `enforceAcousticOverlapLimit` | `false` | `true` | `true` |
| `minConsonantsForAcousticOverlap` | `2` | `2` | `3` |
| `highConfidenceThreshold` | `0.70` | `0.50` | `0.50` |
| `allowSingleLowConfSlipOnLongWords` | `true` | `true` | `false` |
| `maxLowConfNonAcousticSubs` | `2` | `1` | `1` |
| `allowMissingConsonantOnLongWords` | `true` | `true` | `false` |
| `minMatchedConsonantRatio` | `0.55` | `0.65` | `0.65` |

Structural word-gate invariants enforced by `QuranDictationMatcher`:
- Terminal deleted Madd (2+ deleted Madd chars at word end) fails matching so held endings aren't prematurely committed.
- Deleting the last consonant always fails matching; deleting the first consonant when `matchStart > 0` fails matching.
- High-confidence non-acoustic consonant substitutions (`confScore >= highConfidenceThreshold` and `altProb < minAltProbThreshold`) always fail matching.
- Words with multiple acceptable Tajweed/Waqf/Wasl pronunciations (`surahWordForms` from `words_phonemes.json`) are evaluated against canonical + alternate forms via `VariantWordMatcher`.

---

## 5. Error Semantics (`QuranTarteelException`)

Every failure condition raises a typed `QuranTarteelException(code, [cause])`:

| `QuranTarteelErrorCode` | When Thrown |
| :--- | :--- |
| `uninitialized` | `initialize()` / `setTarget*` / `feedTranscript` / `VoiceSearchController` before repository or scorer is initialized. |
| `disposed` | Using `QuranScorer` or `TajweedSessionBinder` after `dispose()`. |
| `invalidReferenceData` | Malformed `words_phonemes.json` structure, non-contiguous surah/ayah keys, or invalid rule/class metadata. |
| `missingCalibrationThreshold` | `TajweedConfig.checkQalqalah` triggers on a Qalqalah letter while `qalqalahTau == null`, or `requireValidatedQalqalahTau(model)` finds no `'validated'` threshold. |
| `missingAcousticHead` | `log_probs` is missing, or `requireQalqalahHead: true` and `attr_qalqalah` is missing / `classes < 3` / invalid `frameMs`. |
| `isolateStartTimeout` | Background alignment isolate did not complete startup handshake within 10 seconds. |

Repository loading guard: calling `repo.loadJsonString(...)` / `loadJsonMap(...)` twice throws `StateError` unless `forceReload: true`.

---

## 6. Download Resilience, Device Checks & Switching to a Fallback ASR Model

`quranlab_tajweedformer` (`^4.2.1`) handles downloads, verification, retries, backup failover, background model updates, and hardware attestation natively — handle `TajweedError` directly in `catch`:

- **Non-disruptive updates, reference pack & session reporting (`4.2.0+`):**
  - Newer model builds download beside the active one, run an on-device trial, and only become active on a subsequent `client.model()` call after `model.close()` or app restart.
  - `session.reportRecited(...)` reports where the learner recited: reporting during the take or within 30 seconds after it ends avoids a redundant SDK ayah search.
  - `model.reference` (`fetch()`, `words()`, `crossAyah()`, `names()`) exposes Quran Lab's raw reference pack when needed, while `QuranRepository.loadBundled()` continues to power `quran_tarteel`'s `1..11` rule taxonomy and word alignment.

- **Downloads, slow links, and network cuts:**
  - `client.prefetch()` / `client.model()` downloads are **resumable** (inside a single call and across app restarts) and use whatever network is available.
  - The native/C SDK retries broken/stalled (30s) transfers internally (up to 5 times with growing backoff) and switches to backup CDN/API servers automatically before throwing `TajweedErrorCode.downloadFailed` or `TajweedErrorCode.needsConnection` (with `e.cause?.needs == TajweedErrorCause.needsModel` or `TajweedErrorCause.needsLease`).
  - Every file is checked against a signed manifest via SHA-256 (`checksumMismatch`, `signatureInvalid`, `modelInvalid`). If local files are corrupted, call `await client.removeModels()` and call `client.model()` again.

- **Device compatibility, attestation & switching to a fallback ASR model:**
  - `quranlab_tajweedformer` automatically falls back from NPU/Neural Engine to CPU internally (`TajweedBackendStage.demoted`).
  - Handle `TajweedError` directly to inspect `e.code`, `e.message`, `e.fix`, `e.docs`, and `e.cause`:

```dart
try {
  final model = await client.model(onProgress: updateUi);
} on TajweedError catch (e) {
  switch (e.code) {
    case TajweedErrorCode.checksumMismatch:
    case TajweedErrorCode.signatureInvalid:
    case TajweedErrorCode.modelInvalid:
    case TajweedErrorCode.modelMissing:
      await client.removeModels();
      // Retry client.model() cleanly
    case TajweedErrorCode.runtimeUnsupported:
    case TajweedErrorCode.modelIncompatible:
    case TajweedErrorCode.serverRejected:
    case TajweedErrorCode.engineFailed:
      // Device, attestation, OS/ABI, or engine unsupported/refused here;
      // switch cleanly to an alternative ASR model and feed QuranScorer directly:
      fallbackAsrStream.listen(scorer.feedTranscript);
    case TajweedErrorCode.needsConnection:
    case TajweedErrorCode.downloadFailed:
    case TajweedErrorCode.networkNotPermitted:
      // Show e.message / e.fix (e.cause?.needs == TajweedErrorCause.needsModel or needsLease)
    default:
      // Show e.message / e.fix (e.g. invalidKey, sdkTooOld)
  }
}
```
