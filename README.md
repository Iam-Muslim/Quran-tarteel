

<sub>وما اسالكم عليه من اجر ان اجري الا على رب العالمين • الحمد لله رب العالمين • بفضل الله و برحمته</sub>

<br />
<a href="https://github.com/yayaiu6/Real-Time-Quran-recitation-tracker-System">
  <img width="2400" alt="quran_tarteel — Real-time Quran word matching and optional Tajweed engine powered by QuranLab" src="https://github.com/user-attachments/assets/1f180486-a4a0-43ab-b70d-913140d30b51" />
</a>

<br />

<div align="center">

# Quran Tarteel — ترتيل القرآن

**Build a Tarteel-style Quran recitation app in Flutter & Dart — by [QuranLab](https://quranlab.ai) on-device models.**

A fast, deterministic **word matching & alignment engine** with **optional real-time Tajweed checking** (**Tashkeel**, **Madd**, **Ghunnah**, **Shaddah**, and **Qalqalah**) — plus auto-reanchor and voice search across all 6,236 ayahs.

[![Powered by QuranLab](https://img.shields.io/badge/Models-QuranLab%20TajweedFormer%20V4-2D6A4F?style=flat-square)](https://huggingface.co/Quran-Lab/tajweedformer-v4)
[![Full Example App](https://img.shields.io/badge/Example-Tarteel%20Tracker%20App-1E3A5F?style=flat-square)](https://github.com/yayaiu6/Real-Time-Quran-recitation-tracker-System)
[![Platforms](https://img.shields.io/badge/Platforms-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20Linux%20%7C%20macOS%20%7C%20Web-33453B?style=flat-square)](#-platform--audio-setup)

<p>
  <a href="#features">Features</a> &nbsp;•&nbsp;
  <a href="#quick-start">Quick Start</a> &nbsp;•&nbsp;
  <a href="#example-apps">Example Apps</a> &nbsp;•&nbsp;
  <a href="https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/TAJWEED_RULES_AND_GRADING.md">Tajweed Rules</a> &nbsp;•&nbsp;
  <a href="https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/API_GUIDE.md">API Guide</a> &nbsp;•&nbsp;
  <a href="#documentation">Documentation</a>
</p>

<sub>Dedicated solely for the sake of Allah (<code>لوجه الله تعالى</code>) </sub>

</div>

---

## Example Apps

- **Full Example App:** [**Real-Time-Quran-recitation-tracker-System**](https://github.com/yayaiu6/Real-Time-Quran-recitation-tracker-System)
- **Minimal In-Repo Example:** [`example/lib/main.dart`](example/lib/main.dart)

---

## Features

`quran_tarteel` handles Quranic alignment, grading, and search while your app owns Mushaf UI, audio capture, and SDK lifecycle:

- **Word Matching & Alignment (`QuranScorer`):** Aligns streaming phonemes from [`quranlab_tajweedformer`](https://pub.dev/packages/quranlab_tajweedformer) (TajweedFormer V4) against bundled `assets/words_phonemes.json` in a background worker (`Isolate` on IO, in-process on Web). Supports pronunciation variants, `QuranTrack` / `setTargetRange` across any contiguous word range, `MatchingStrictness` (`general`, `strict`), `RecitationSpeed` (`fast`, `normal`, `slow`), forward lookahead (`maxLookaheadWords`), and optional pair-confirmed local lookback (`maxLookbackWords` + `lookbackTargetVerdicts`, default `{skipped, tajweedWarning}`; **recommended off** with `maxLookbackWords: 0`).
- **Optional Real-Time Tajweed Checking (`isTajweed` / `TajweedConfig`):** Toggle word-tracking only or enable deterministic checks for **Tashkeel** (`checkTashkeel`), **Madd** (`checkMadd`), **Ghunnah** (`checkGhunnah`), **Shaddah** (`checkShaddah`), **Qalqalah** (`checkQalqalah` via `attr_qalqalah`), **Letter Swaps** (`checkLetterSwap`), and **Plain Letters** (`checkPlainLetters`).
- **Auto-Reanchor (`AutoReanchorFinder`):** When `TrackerConfig.enableAutoReanchor` is `true`, recovers position within the **active track** once unconsumed phonemes reach `reanchorStallThreshold` (bidirectional by default; forward-only with `ReanchorPolicy(allowBackward: false)`), while rejecting ambiguous Mutashabihat matches.
- **Voice Search (`VoiceSearchController`):** 64-bit Myers bit-parallel fuzzy matching (with DP fallback on JS/long queries) across all 6,236 ayahs, with `ignorePrefixes` (`A'udhu` / `Basmala`), `useAdaptiveErrorRatio`, `allowSuffixFallback`, and `ayahFilter` scoping for hands-free page tracking.
- **Headless Event Stream:** Emits ordered `RecitationEvent` packets (`WordPlacementEvent`, `WordVerdictEvent`, `AyahCompletedEvent`, `TrackCompletedEvent`, `AutoReanchorEvent`) resolved via `scorer.keyOf(index, trackId: event.trackId)`, plus typed `QuranTarteelException` errors.

---

## Package Entry Points

```text
package:quran_tarteel/
├── quran_tarteel.dart   # Full integration: re-exports quranlab_tajweedformer + scoring.dart + TajweedTakeDecoder + TajweedSessionBinder
└── scoring.dart         # Standalone scoring layer (QuranRepository, QuranScorer, VoiceSearchController, config, Tajweed types)
```

---

## Quick Start

### 1. Add the Package & API Key

Add `quran_tarteel` to your `pubspec.yaml` and obtain a QuranLab API key (`qlk_v1_...`) from [sdk.quranlab.ai](https://sdk.quranlab.ai):
- **Android / iOS:** Apps key (`--dart-define=QURANLAB_KEY=qlk_v1_...`)
- **Web:** Web key configured for your origin(s)
- **Windows / Linux:** Desktop key (`TajweedClientOptions(appId: 'com.example.app')` on unpackaged Windows, paired with [`quranlab_tajweedformer_record`](https://pub.dev/packages/quranlab_tajweedformer_record) or `model.session()`)

> **`words_phonemes.json` is already bundled inside `quran_tarteel`.** Call `await QuranRepository.loadBundled()` — no extra `pubspec.yaml` asset configuration needed in your app.

### 2. Track Recitation (With Optional Tajweed Checking)

```dart
import 'package:quran_tarteel/quran_tarteel.dart';

// 1. Initialize QuranLab TajweedFormer V4 (one client per process):
final client = await TajweedClient.create(
  const String.fromEnvironment('QURANLAB_KEY'),
  options: const TajweedClientOptions(
    appId: 'com.example.app', // required for unpackaged Windows builds
  ),
);
final model = await client.model(
  onProgress: (done, total) {
    // First run downloads & verifies the on-device model (~56.5 MB); cached offline thereafter.
  },
);

// 2. Load the bundled phonetic Quran reference:
final repo = await QuranRepository.loadBundled();

// 3. Start QuranScorer (set isTajweed: true for Tajweed checking, or false for word matching only):
// Choose TrackerConfig.general() (default) or matchingStrictness: MatchingStrictness.strict.
final scorer = QuranScorer(
  repository: repo,
  isTajweed: true,
  config: TrackerConfig.general(
    tajweed: TajweedConfig(
      checkTashkeel: true,
      checkMadd: true,
      checkGhunnah: true,
      checkShaddah: true,
      checkQalqalah: true,
      qalqalahTau: TajweedTakeDecoder.resolveValidatedQalqalahTau(model),
    ),
  ),
);
await scorer.initialize();
scorer.setTargetAyah(1, 1);

scorer.onEvent.listen((RecitationEvent event) {
  switch (event) {
    case WordPlacementEvent():
      final key = scorer.keyOf(event.wordIndex, trackId: event.trackId);
      // cursor placement: key?.surah, key?.ayah, key?.word (1-based)
    case WordVerdictEvent():
      // grading verdict: event.verdict, event.tajweedErrors
    case AyahCompletedEvent():
    case TrackCompletedEvent():
    case AutoReanchorEvent():
      break;
  }
});

// 4. Bind any active TajweedSession (model.listen(), model.listenFrom(), or model.session()):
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

// On stop:
await binder.finishAndFlush(session);
```

Want to toggle Tajweed checks dynamically at runtime? Call `scorer.setTajweedMode(false)` for pure word matching or `scorer.updateTajweedConfig(...)` to enable/disable individual checks (`checkTashkeel`, `checkMadd`, `checkGhunnah`, `checkShaddah`, `checkQalqalah`).

#### Choosing the Right Matching Preset (`MatchingStrictness`)

Pick the preset that matches your users and grading goal:

| Preset | Configuration | Best For | Behavior |
| :--- | :--- | :--- | :--- |
| `general` (normal — default) | `TrackerConfig.general(...)` | **Normal, everyday recitation** | Balanced tolerance (`maxConsonantEdits: 3`, `maxVowelEdits: 10`, `maxTotalCost: 6.5`). |
| `strict` | `TrackerConfig(matchingStrictness: MatchingStrictness.strict, ...)` | **Professional or slow recitation**, or **strict word-by-word grading** | Requires exact consonants (`maxConsonantEdits: 0`), tight vowel tolerance (`maxVowelEdits: 2`, `maxTotalCost: 2.5`). |

> **Tip:** `MatchingStrictness` (`strict`, `general`) controls **word matching tolerance**. `RecitationSpeed` (`slow`, `normal`, `fast`) is separate and only adjusts **Tajweed harakat duration thresholds** (e.g., Madd/Ghunnah timing).

### 3. Already Using `quranlab_tajweedformer` Directly?

`quran_tarteel` never wraps or hijacks your `TajweedClient`, `TajweedModel`, or `TajweedSession`. Simply load `QuranRepository.loadBundled()`, create your `QuranScorer`, and wire any existing session into `TajweedSessionBinder(vocab: model.tokens, scorer: scorer)`. See [doc/API_GUIDE.md](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/API_GUIDE.md) for all session modes.

### 4. Search Any Ayah by Voice (`VoiceSearchController`)

```dart
final search = VoiceSearchController(
  repository: repo,
  // Enable ignorePrefixes before allowSuffixFallback when reciters start with Isti'adha/Basmala.
  ignorePrefixes: const [
    'a3uuTHubillaahiminashshayTaanirrajiim',
  ],
  useAdaptiveErrorRatio: true,
  allowSuffixFallback: true,
);
await search.preloadIndex();
await search.startSearch();

final session = await model.listen(
  options: const TajweedSessionOptions(
    heads: TajweedTakeDecoder.wordOnlyHeads,
    topK: TajweedTakeDecoder.defaultTopK,
    endOnSilenceMs: 1500,
  ),
);

final transcriptSub = TajweedTakeDecoder.decodeSessionStream(
  session,
  vocab: model.tokens,
  requireQalqalahHead: false,
).listen((res) {
  if (res.text.isNotEmpty) search.processRealtime(res.text);
});

search.onSearchResult.listen((VoiceSearchResult? result) {
  final isUnique = result?.isUnique ?? false;
  final top = result?.topMatch; // surah, ayah, wordIdx, startAyah, endAyah, startWordIdx, endWordIdx, distance, score
});
```

> **Building hands-free Mushaf page tracking?** Scope voice search to the visible page with `ayahFilter: (surah, ayah) => ...` (and lower `minLength` on final `stopSearch`), then hand off directly to `QuranScorer` — see **[doc/HANDS_FREE_PAGE_REANCHOR.md](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/HANDS_FREE_PAGE_REANCHOR.md)**.
>
> **Using an AI coding agent or building a production app?** Read **[doc/AI_INTEGRATION_GUIDE.md](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/AI_INTEGRATION_GUIDE.md)** for strict buffer/epoch invariants, cue muting, WebRTC DSP recipes, and ready-to-wire app architecture.

---

## Platform & Audio Setup

| Target Platform | Recommended Wiring |
| :--- | :--- |
| **Android / iOS** | Apps key (`qlk_v1_...`) + `model.listen()` + `TajweedSessionBinder` (Android SDK 4.1.1+ buffers up to 60s of mic audio during slower inference). |
| **Web** | Web key (`qlk_v1_...`) + `model.listen()`. Copy [`doc/web/sw.js`](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/web/sw.js) for COOP/COEP + cross-origin CDN passthrough. |
| **Windows / Linux** | Desktop key (`qlk_v1_...`) + `TajweedClientOptions(appId: '...')` on unpackaged Windows + [`quranlab_tajweedformer_record`](https://pub.dev/packages/quranlab_tajweedformer_record) (`^4.2.2`) or `model.session()` + `pumpPcm16`. |
| **Custom Mic / Raw Audio / WebRTC** | Custom `AudioRecorder().startStream(RecordConfig(..., autoGain: false, echoCancel: false, noiseSuppress: false))` -> `pumpPcm16(stream, session.pushInt16)`. Keep Android/iOS DSP flags `false` for solo recitation; see [doc/API_GUIDE.md](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/API_GUIDE.md#mode-c-custom-pcm-or-raw-audio-input-modelsession--pumppcm16). |
| **Custom ASR Input** | Import [`package:quran_tarteel/scoring.dart`](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/lib/scoring.dart) without live SDK session binding and feed `TranscriptionResult` into `QuranScorer.feedTranscript`. |

---

## Core Invariants (Production & AI Integration)

See **[doc/AI_INTEGRATION_GUIDE.md](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/AI_INTEGRATION_GUIDE.md)** for full details. In short:

1. **Keep the ASR stream continuous during recitation:** Never call `scorer.resetBuffer()` on silence, chunk boundaries, breathing pauses, or normal ayah/page progression (`setTargetAyah`, `setTargetWord`, and `jumpToWord` manage cursor state). Reset only on start/stop, manual jumps, or voice-discovery handoff.
2. **Run page re-anchor only when unanchored:** Once locked onto an ayah, let `QuranScorer` advance continuously and use active-track `AutoReanchorFinder` only for long stalls.
3. **Serialize native SDK lifecycle & fence stale streams:** Guard `create`/`model`/`open`/`dispose` under one async lock with `.timeout(...)`, and filter late chunks by stream epoch.
4. **Report `session.reportRecited(...)` before `session.finish()`** while the `TajweedSession` is still open.
5. **Mute mic input during UI cues & disable solo DSP:** Drop outgoing frames during playback cues over `model.session()` + `pumpPcm16`, and keep `autoGain`, `echoCancel`, `noiseSuppress` `false` during solo recitation.

---

## Documentation

Full guides live in the [GitHub documentation folder](https://github.com/Iam-Muslim/Quran-tarteel/tree/subhan-ALLAH/doc):

| Guide | What It Covers |
| :--- | :--- |
| **[AI Agent & Developer Integration Guide](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/AI_INTEGRATION_GUIDE.md)** | Strict DO/DON'T invariants, continuous buffer & unanchored page-search rules, epoch/lifecycle locking, cue muting, DSP switching, and production app wiring. |
| **[Documentation Index & Architecture](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/README.md)** | Module overview, package exports, and full audio-to-word-match data flow. |
| **[API, SDK Wiring & Configuration](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/API_GUIDE.md)** | `TajweedClient`, `TajweedSessionBinder`, `TajweedTakeDecoder`, raw PCM (`model.session()`, `pumpPcm16`), `TrackerConfig` / `MatchingPolicy`, and error handling. |
| **[Tajweed Rules & Grading](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/TAJWEED_RULES_AND_GRADING.md)** | `TajweedConfig`, `RecitationSpeed` duration tables, Qalqalah burst scoring, and rule taxonomy (`1..11`). |
| **[Voice Search & Auto-Reanchor](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/VOICE_SEARCH_AND_REANCHOR.md)** | Fuzzy index, `VoiceSearchController` API, uniqueness scoring, and 100-phoneme stall recovery. |
| **[Hands-Free Per-Page Auto-Reanchor](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/HANDS_FREE_PAGE_REANCHOR.md)** | Mushaf page tracking blueprint (`ayahFilter` + `minLength` + `QuranScorer` handoff). |
| **[Web Service Worker Template](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/web/sw.js)** | Ready-to-copy COOP/COEP Service Worker for Flutter Web. |

---

## Requirements

1. **QuranLab API Key** (`qlk_v1_...` from [sdk.quranlab.ai](https://sdk.quranlab.ai)) — Apps key (Android/iOS), Web key (Web), or Desktop key (Windows/Linux).
2. **Dart / Flutter SDK:** Dart `^3.11.0`, Flutter `>=3.44.0`, `quranlab_tajweedformer: ^4.2.2`.
3. **Platform configuration** for `quranlab_tajweedformer`:
   - **Android:** `minSdk >= 26`
   - **iOS:** iOS 15+, `NSMicrophoneUsageDescription` in `Info.plist`, Swift Package Manager enabled, and simulator `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`
   - **Windows:** Windows 10+ x64, Visual Studio C++ tools; unpackaged builds pass `TajweedClientOptions(appId: '...')` and pair with [`quranlab_tajweedformer_record`](https://pub.dev/packages/quranlab_tajweedformer_record) or `model.session()`
   - **Linux:** x86-64, `git`, `libcurl`, and OpenSSL 3 dev headers; GTK application id and `quranlab_tajweedformer_record` / `model.session()`
   - **Web:** HTTPS (or `http://localhost` with a dev key); configure Content-Security-Policy and Service Worker rules (see [`doc/web/sw.js`](https://github.com/Iam-Muslim/Quran-tarteel/blob/subhan-ALLAH/doc/web/sw.js))
4. **Bundled Reference (`words_phonemes.json`):** Already included in `quran_tarteel` — load with `await QuranRepository.loadBundled()`.

---

## License (لوجه الله تعالى)

Dedicated for the sake of Allah alone:
1. **Free to End Users:** May be used, distributed, or modified only in apps and services completely free of charge to all users.
2. **Strictly Non-Commercial:** May not be sold, placed behind paywalls/subscriptions/IAPs, or monetized with ads.
3. **Pass-Through:** Forks and derivative works must remain open under these exact terms.

*Note: Underlying `quranlab_tajweedformer` SDK runtime binaries, weights, and API keys are subject to QuranLab's separate terms at [sdk.quranlab.ai](https://sdk.quranlab.ai).*
