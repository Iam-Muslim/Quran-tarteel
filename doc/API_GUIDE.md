# API, SDK Wiring & Configuration Guide

## 1. Using `quranlab_tajweedformer` Directly (No Wrapper Layer)

`quranlab_tajweedformer` (`^4.2.2`) is designed around four standard calls that `quran_tarteel` re-exports directly:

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
- **Built-in microphone (`model.listen()`):** Handles permissions, interruptions, route changes, and backgrounding on Android (with a 60s capture backlog in Android SDK 4.1.1+ so slow devices never lose audio), iOS, and Web. On Windows/Linux, `model.listen()` throws `TajweedErrorCode.runtimeUnsupported` because the C SDK has no microphone — pair with [`quranlab_tajweedformer_record`](https://pub.dev/packages/quranlab_tajweedformer_record) (`^4.2.2`) (`TajweedRecorder().start(model)`) or push PCM into `model.session()`.
- **On Web:** Ensure your Content-Security-Policy and Service Worker do not block `quranlab_tajweedformer`'s cross-origin loader, worker, or model requests. Copy [`doc/web/sw.js`](web/sw.js) as a ready-to-use COOP/COEP + cross-origin passthrough template if your host needs it.
- **No API key yet?** You can still import [`package:quran_tarteel/scoring.dart`](../lib/scoring.dart) with `QuranRepository.loadBundled()` / `QuranRepository()..loadJsonString(...)` and feed `QuranScorer` from any `TranscriptionResult` stream.

---

## 2. Choose Your Integration Mode

### Mode A: Full SDK + Recitation Scoring (`TajweedSessionBinder`)
Use when building from scratch with `quranlab_tajweedformer` + `quran_tarteel.dart`.

```dart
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
  config: TrackerConfig.general(
    speed: RecitationSpeed.normal,
    tajweed: TajweedConfig(qalqalahTau: qalqalahTau),
  ),
);
await scorer.initialize();
scorer.setTargetAyah(112, 1);

// 4. Listen to ordered recitation events
scorer.onEvent.listen((RecitationEvent event) {
  switch (event) {
    case WordPlacementEvent():
      // Advances active cursor (no verdict)
    case WordVerdictEvent():
      // Sets verdict (correct / tajweedWarning / skipped), skipReason, cleanAsr, tajweedErrors
    case AyahCompletedEvent():
      // Ayah boundary / stream final completion
    case TrackCompletedEvent():
      // Final segment reached the last word of activeTrack
    case AutoReanchorEvent():
      // Local lookback or active-track re-anchor
  }
});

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

1. Ensure sessions request `TajweedTakeDecoder.activeHeads` (`['log_probs', 'attr_qalqalah', 'conf']`) and `topK: TajweedTakeDecoder.defaultTopK` (`8`) when grading Tajweed (`TajweedTakeDecoder.wordOnlyHeads` = `['log_probs', 'conf']` suffices for plain tracking/search).
2. Load `words_phonemes.json` directly into `QuranRepository`:
   ```dart
   final repo = QuranRepository()..loadJsonString(wordsPhonemesJson);
   ```
3. Create `QuranScorer` + `TajweedSessionBinder` and attach your existing `TajweedSession`:
   ```dart
   final scorer = QuranScorer(
     repository: repo,
     config: TrackerConfig.general(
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
> - Note: `TajweedRecorder` in `quranlab_tajweedformer_record` (`^4.2.2`, over `record ^7.2.0`) uses a fixed `const RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: 16000, numChannels: 1)` (where `autoGain`, `echoCancel`, `noiseSuppress` default to `false`, `audioRouteChange` defaults to `AudioRouteChangeMode.pause`, and `androidConfig` is default) and `pumpPcm16` buffers backpressure cleanly without dropping captured chunks when `session.pushInt16` waits. Use `AudioRecorder` directly below whenever you need custom `androidConfig` / `iosConfig` / `audioRouteChange`, software playback muting, or WebRTC call toggling.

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
Use `TajweedTakeDecoder` directly when you only want phonetic text, token timestamps, `qalqalahScore`, and `altProbs`:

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

### Mode E: Decoupled Scoring (`package:quran_tarteel/scoring.dart`)
No `quranlab_tajweedformer` or `record` dependency — usable with custom ASR wrappers (only `QuranRepository.loadBundled()` / `loadAsset()` uses `package:flutter/services.dart`):

```dart
import 'package:quran_tarteel/scoring.dart';

final repo = QuranRepository()..loadJsonString(wordsPhonemesJson);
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
| `setTargetTrack(QuranTrack track, {int startWordIndex = 0})` | Loads any contiguous `QuranTrack` (single surah, multi-surah range, or custom) into the worker and resets the segment cursor. |
| `setTargetRange(QuranWordKey start, QuranWordKey end, {int startWordIndex = 0})` | Loads a contiguous 1-based `[start, end]` range across ayahs or surahs. |
| `setTargetSurah(int surahNumber, {int startGlobalWord = 0})` | Loads Surah phonemes and Tajweed rules into the worker and resets the segment cursor. |
| `setTargetAyah(int surahNumber, int ayahNumber)` | Loads Surah if needed and jumps to the first word of 1-based `ayahNumber`. |
| `setTargetWord(QuranWordKey key)` | Targets 1-based `QuranWordKey` (`(surah: s, ayah: a, word: w)`). Jumps within `activeTrack` if present; otherwise loads that Surah. |
| `jumpToWord(int wordIndex)` | Seeks cursor within `activeTrack` (`0 <= wordIndex <= activeTrack.wordCount`) and clears committed/pending state from `>= wordIndex`. |
| `resetBuffer()` | Starts a new ASR transcript buffer segment while keeping committed active-track word progress intact. |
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

| Preset | Factory | `matchingStrictness` | Best For |
| :--- | :--- | :--- | :--- |
| **`strict`** | `TrackerConfig(matchingStrictness: MatchingStrictness.strict, ...)` | `MatchingStrictness.strict` | **Hifz / memorization checking & strict word-by-word grading.** Rejects any vowel/consonant edit or `trailingVowel` immediately. |
| **`general`** (default) | `const TrackerConfig()` / `TrackerConfig.general(...)` | `MatchingStrictness.general` | **Everyday fluent recitation & Tajweed-grading mode.** Lets `TajweedEngine` grade errors in context instead of blunt skips. |

Preset builders default to `speed: RecitationSpeed.normal` and `enableAutoReanchor: false`. Pass `qalqalahTau: TajweedTakeDecoder.resolveValidatedQalqalahTau(model)` inside `TajweedConfig(...)` when grading Qalqalah.

Fields:
- `recitationSpeed` (`RecitationSpeed`: `fast`, `normal`, `slow`): Selects harakat duration thresholds in `TajweedEngine`. Separate from `matchingStrictness`.
- `matchingStrictness` (`MatchingStrictness`: `strict`, `general`): Selects the `MatchingPolicy` preset when `policy` is `null`.
- `policy` (`MatchingPolicy?`): Explicit alignment cost and edit-cap overrides.
- `enableAutoReanchor` (`bool`, default `false`): Enables active-track recovery when dictation stalls (bidirectional by default via `ReanchorPolicy.allowBackward`).
- `reanchorStallThreshold` (`int`, default `100`): Minimum unconsumed phonetic chars before auto-reanchor probes.
- `reanchor` (`ReanchorPolicy`): Query window, direction, and ambiguity thresholds.
- `tajweed` (`TajweedConfig`): Per-rule toggles and `qalqalahTau`.
- For hands-free Mushaf page entry outside active-track recovery, pair `QuranScorer` with scoped `VoiceSearchController` (`ayahFilter` & `minLength`) — see [Voice Search & Auto-Reanchor](VOICE_SEARCH_AND_REANCHOR.md) and [Hands-Free Per-Page Auto-Reanchor](HANDS_FREE_PAGE_REANCHOR.md).

### `MatchingPolicy` Defaults by `MatchingStrictness`

Verified against `lib/src/config.dart` and `lib/src/dictation/word_matcher.dart`:

| Field | `general` (default) | `strict` |
| :--- | :---: | :---: |
| `maxConsonantEdits` | `3` | `0` |
| `maxVowelEdits` | `2` | `0` |
| `maxLookaheadWords` | `3` | `3` |
| `maxLookbackWords` | `8` *(recommend `0`)* | `8` *(recommend `0`)* |
| `lookbackTargetVerdicts` | `{skipped, tajweedWarning}` | `{skipped, tajweedWarning}` |
| `vowelEditCost` | `1.35` | `1.35` |
| `vowelSubCost` | `0.65` | `0.65` |
| `longToShortCost` | `0.70` | `0.70` |
| `consonantEditCost` | `2.25` | `2.25` |
| `maxTotalCost` | `6.5` | `0.0` |

Runtime matching rules in `QuranDictationMatcher`:
- **Both presets** keep **free leading skip** (`dp[i * stride] = 0.0`) so extra leading audio does not stall alignment.
- **`general`:** Enforces a length-based hard consonant cap `min(maxConsonantEdits, refCons ~/ 4)` (`0` for 1–3 consonants, `1` for 4–7, `2` for 8+), and rescues up to **1** consonant substitution per word when the model's `altProbs` gives probability `>= 0.20` to the expected consonant.
- **`strict`:** Zero consonant edits, zero vowel edits, `maxTotalCost: 0.0`, no `altProbs` rescue, and rejects trailing vowel tokens immediately after a matched word (`trailingVowel`). When stopped (`!speech || isFinal`), allows dropping a single non-doubled trailing short vowel (waqf) if `refCons >= 2`; while `speech == true`, holds prefix-extension matches so a shorter word does not commit mid-word.
- **Skipped/red words:** Emit `WordEvaluationVerdict.skipped`, `isStructuralSkip: true`, `skipReason` (`SkipReason.skipped` or `SkipReason.mismatch`), raw tj3 `cleanAsr`, and `tajweedErrors: null` — see [Skipped & Mismatch Word Handling](SKIPPED_AND_MISMATCH_HANDLING.md).
- **Local lookback:** Recommend `MatchingPolicy(maxLookbackWords: 0)` for predictable forward-only tracking (pair with `ReanchorPolicy(allowBackward: false)` if `enableAutoReanchor: true`). Details and `lookbackTargetVerdicts` options: [Voice Search & Auto-Reanchor](VOICE_SEARCH_AND_REANCHOR.md#2-auto-reanchor-autoreanchorfinder--local-lookback).

### Debug Log Legend (`enableDebugLogs: true`)

| Marker | Meaning |
| :--- | :--- |
| `✓` (green) | Matched word (`vN` only for variants, `asr=` only when different from `ref=`, `waqf`, `skip=`, `edits=c/v`, `cost=`, `sp=0`, `final`). |
| `⚠` (yellow) | Matched word with Tajweed warning (`tj=[...]`), deferred Qalqalah failure (`rev=2`), or slow `syncStream`. |
| `✗` (red) | Skipped/mismatched word (`skipped`/`mismatch`, optional `reason=`, `got=`, `-> wN`) or load error. |
| `↻` (green) | Active-track `AutoReanchor` or local `Lookback`. |
| `•` (cyan) | Lifecycle & speech edge (`Init`, `Config`, `Track`, `Jump`, `tajweed=`, `sp 0->1`, `sp 1->0 rem="..."`). |

`QuranDictationMatcher` evaluates canonical words plus alternate Tajweed/Waqf/Wasl pronunciations from `words_phonemes.json` via `VariantWordMatcher`.

---

## 5. Error Semantics (`QuranTarteelException`)

Every failure condition raises a typed `QuranTarteelException(code, [cause])`:

| `QuranTarteelErrorCode` | When Thrown |
| :--- | :--- |
| `uninitialized` | `initialize()` / `setTarget*` / `feedTranscript` / `VoiceSearchController` before repository or scorer is initialized. |
| `disposed` | Using `QuranScorer` or `TajweedSessionBinder` after `dispose()`. |
| `invalidReferenceData` | Malformed `words_phonemes.json` structure, non-contiguous surah/ayah keys, or invalid rule/class metadata. |
| `missingCalibrationThreshold` | `TajweedConfig.checkQalqalah` triggers on a Qalqalah letter while `qalqalahTau == null` (reported on `onEvent`; the other checks go on). |
| `missingAcousticHead` | `log_probs` is missing, or `requireQalqalahHead: true` and `attr_qalqalah` is missing / `classes < 3` / invalid `frameMs`. |
| `isolateStartTimeout` | Background alignment isolate did not complete startup handshake within 10 seconds. |

Repository loading guard: calling `repo.loadJsonString(...)` twice throws `StateError` unless `forceReload: true`.

---

## 6. Download Resilience, Device Checks & Switching to a Fallback ASR Model

`quranlab_tajweedformer` (`^4.2.2`) handles downloads, verification, retries, backup failover, background model updates, and hardware attestation natively — handle `TajweedError` directly in `catch`:

- **Non-disruptive auto-updates, reference pack, accelerator & session reporting (`4.2.0+`):**
  - Keep `version: null` (default) on `client.model()` and pass `appVersion` in `TajweedClientOptions` so Quran Lab serves the latest compatible model release for your app automatically.
  - Newer model builds download beside the active one, run an on-device trial, and only become active on a subsequent `client.model()` call after `model.close()` or app restart. Calling `unawaited(client.prefetch().catchError((_) {}))` after `client.model()` returns ensures cached installs proactively stage newer server releases during short sessions too.
  - `session.reportRecited(...)` reports where the learner recited: reporting during the take or within 30 seconds after it ends avoids a redundant SDK ayah search.
  - `model.reference` (`fetch()`, `words()`, `crossAyah()`, `names()`) exposes Quran Lab's raw reference pack when needed, while `QuranRepository.loadBundled()` continues to power `quran_tarteel`'s `1..11` rule taxonomy and word alignment.
  - `TajweedClientOptions(accelerator: false)` (`4.2.2+`) keeps the Neural Engine off on iOS when all takes should run on the CPU engine.

- **Downloads, slow links, cancellation, and network cuts:**
  - `client.prefetch()` / `client.model()` downloads are **resumable** (inside a single call and across app restarts) and use whatever network is available. From `4.2.2+`, `client.model(onProgress: ...)` invokes `onProgress` only while bytes actually download (skipping prefetch when the model is already open or on-device).
  - Call `await client.cancelDownload()` (`4.2.2+`) to cancel an in-flight `model()` or `prefetch()` download with `TajweedErrorCode.cancelled` while preserving partial files on disk for resumption.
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


---

## 7. Production Integration & Lifecycle Guardrails

Package boundaries:
- **`quran_tarteel`:** `QuranScorer`, `VoiceSearchController`, `AutoReanchorFinder`, `TajweedTakeDecoder`, `TajweedSessionBinder`.
- **`quranlab_tajweedformer`** (re-exported by `quran_tarteel.dart`): `TajweedClient`, `TajweedModel`, `TajweedSession`.
- **Host app:** Mic capture (`model.listen()` or `record`), audio cue muting, DSP switching, native lifecycle locking, stale-epoch filtering, and fallback ASR wiring.

For the full DO/DON'T checklist, continuous buffer rules, `session.reportRecited(...)` timing, and custom PCM DSP recipes, see **[AI Agent & Developer Integration Guide](AI_INTEGRATION_GUIDE.md)**.
