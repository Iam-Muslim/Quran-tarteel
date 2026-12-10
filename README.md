<div align="center">

# وما اسالكم عليه من اجر ان اجري الا على رب العالمين
### الحمد لله رب العالمين • بفضل الله و برحمته

# Quran Tarteel — ترتيل القرآن
**On-device Quran recitation tracking, dynamic DTW word alignment, deterministic Tajweed grading, and phonetic voice search for Flutter & Dart powered by TajweedFormer V4.**

*Dedicated for the sake of Allah (لوجه الله تعالى) — free and non-commercial.*

*Built on [QuranLab](https://quranlab.ai)'s [TajweedFormer V4](https://huggingface.co/Quran-Lab/tajweedformer-v4) (`quranlab_tajweedformer`).*

</div>

---

## What It Does

- **Recitation Tracking (`QuranScorer`):** Aligns streaming ASR phoneme emissions against `words_phonemes.json` in a background worker (`Isolate` on IO, async stream on Web), supporting within-surah word/ayah targeting (`setTarget`, `setTargetSurah`, `setTargetAyah`, `setTargetWord`, `jumpToWord`), pronunciation variants, and word skipping up to `maxSkipWords`.
- **Deterministic Tajweed Grading (`TajweedEngine`):** Evaluates Madd (`1..7`), Qalqalah (`8`), Shaddah (`9`), Ghunnah (`10`), letter substitutions/deletions, and harakat (`checkTashkeel`) using active SDK heads (`log_probs`, `attr_qalqalah`, `conf`), bidirectional CTC blank attribution (`SpanDurationCalculator`), and streaming commit protection (`HeldFrontierShield`).
- **Auto-Reanchor (`AutoReanchorFinder`):** When enabled (`TrackerConfig.enableAutoReanchor`), recovers lost position by scanning strictly forward in the active Surah once unconsumed ASR buffer hits `reanchorStallThreshold`, with Mutashabihat ambiguity rejection.
- **Voice Search (`VoiceSearchController`):** Searches all 6,236 ayahs in a background isolate using 64-bit Myers bit-parallel fuzzy matching with optional prefix stripping (`A'udhu` / `Basmala`), adaptive error ratio, uniqueness scoring, and optional per-call scoping (`ayahFilter`, `minLength`) for hands-free Mushaf page tracking.
- **Zero UI / Zero Swallowed Errors:** Emits typed structural events (`WordMatchedEvent`, `AutoReanchorEvent`, `VoiceSearchResult`) and propagates SDK/validation errors explicitly via `QuranTarteelException`.

---

## Package Entry Points

```text
package:quran_tarteel/
├── quran_tarteel.dart   # Re-exports quranlab_tajweedformer + scoring.dart + TajweedTakeDecoder + TajweedSessionBinder
└── scoring.dart         # Standalone scoring entrypoint (QuranRepository, QuranScorer, VoiceSearchController, config, and Tajweed types) without live session/SDK wrapper deps
```

---

## Quick Start

### 1. Standard SDK Integration (`TajweedClient` + `TajweedSessionBinder`)
Get an API key (`qlk_v1_...`) from [sdk.quranlab.ai](https://sdk.quranlab.ai):
- **Android / iOS:** Apps key (`--dart-define=QURANLAB_KEY=qlk_v1_...`)
- **Web:** Web key configured for your origin(s)
- **Windows / Linux:** Desktop key (on unpackaged Windows builds also pass `TajweedClientOptions(appId: 'com.example.app')`, and pair with [`quranlab_tajweedformer_record`](https://pub.dev/packages/quranlab_tajweedformer_record) or `model.session()` for desktop microphone capture)

`words_phonemes.json` is **already bundled inside `quran_tarteel`** — load it with `await QuranRepository.loadBundled()` with zero extra assets required in your app.

```dart
import 'package:quran_tarteel/quran_tarteel.dart';

// 1. Standard quranlab_tajweedformer setup (one client per process):
final client = await TajweedClient.create(
  const String.fromEnvironment('QURANLAB_KEY'),
  options: const TajweedClientOptions(
    appId: 'com.example.app', // required for unpackaged Windows builds
  ),
);
final model = await client.model(
  onProgress: (done, total) {
    // First run downloads & verifies the encrypted model (~56.5 MB); cached offline thereafter.
  },
);

// 2. Load the bundled phonetic Quran reference (1 line, no extra assets needed):
final repo = await QuranRepository.loadBundled();

// 3. Configure and start QuranScorer:
final scorer = QuranScorer(
  repository: repo,
  isTajweed: true,
  config: TrackerConfig(
    tajweed: TajweedConfig(
      qalqalahTau: TajweedTakeDecoder.resolveValidatedQalqalahTau(model),
    ),
  ),
);
await scorer.initialize();
scorer.setTargetAyah(1, 1);

scorer.onWordEvaluated.listen((WordMatchedEvent event) {
  // event.surah, event.ayah, event.wordInAyah, event.verdict, event.tajweedErrors
});

// 4. Bind any TajweedSession (model.listen(), model.listenFrom(), or model.session()):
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

### 2. Platform & Key Scenarios

| Target Scenario | Recommended Setup |
| :--- | :--- |
| **Android / iOS** | Apps key (`qlk_v1_...`) + `model.listen()` + `TajweedSessionBinder` (Android SDK 4.1.1+ keeps up to 60s of buffered mic audio when inference is slow). |
| **Web** | Web key (`qlk_v1_...`) + `model.listen()`. Copy [`doc/web/sw.js`](doc/web/sw.js) if you need COOP/COEP + cross-origin CDN passthrough. |
| **Desktop (Windows / Linux)** | Desktop key (`qlk_v1_...`) + `TajweedClientOptions(appId: '...')` on unpackaged Windows + [`quranlab_tajweedformer_record`](https://pub.dev/packages/quranlab_tajweedformer_record) (`^4.2.1`, wrapping `record ^7.2.0`: `TajweedRecorder().start(model)` or custom `AudioRecorder` + `pumpPcm16(stream, session.pushInt16)`). |
| **Custom Mic / Raw Audio / WebRTC Coexistence** | Custom `AudioRecorder().startStream(RecordConfig(..., autoGain: false, echoCancel: false, noiseSuppress: false))` -> `pumpPcm16(stream, session.pushInt16)`. Keep Android/iOS DSP flags `false` for solo recitation; see [doc/API_GUIDE.md](doc/API_GUIDE.md#mode-c-custom-pcm-or-raw-audio-input-modelsession--pumppcm16). |
| **No QuranLab API Key Yet** | Prompt for a key or import [`package:quran_tarteel/scoring.dart`](lib/scoring.dart) with your own ASR `TranscriptionResult` stream. |

### 3. Adding Scoring to an App That Already Owns `TajweedClient` / `TajweedModel`
Import `quran_tarteel.dart` alongside your existing `quranlab_tajweedformer` setup. Use `await QuranRepository.loadBundled()` and bind any open `TajweedSession` with `TajweedSessionBinder(vocab: model.tokens, scorer: scorer)` — `quran_tarteel` never wraps or takes ownership of `client`, `model`, or `session`. See [doc/API_GUIDE.md](doc/API_GUIDE.md) for details.

### 4. Voice Search (`VoiceSearchController`)
```dart
final search = VoiceSearchController(
  repository: repo,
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
  final top = result?.topMatch; // surah, ayah, wordIdx, score, isUnique
});
```

> **Hands-free Mushaf page mode?** Pass `ayahFilter: (surah, ayah) => ...` (and lower `minLength` on final `stopSearch` when page-scoped) to restrict matching to the active page before `isUnique` ranking, then hand off into `QuranScorer` — see **[doc/HANDS_FREE_PAGE_REANCHOR.md](doc/HANDS_FREE_PAGE_REANCHOR.md)**.

---

## Documentation

- **[Documentation Index & Architecture](doc/README.md)**
- **[API, SDK Wiring & Configuration](doc/API_GUIDE.md)** — Official `TajweedClient` -> `TajweedModel` -> `TajweedSession` wiring, `TajweedSessionBinder`, `TajweedTakeDecoder`, custom/raw PCM (`model.session()`, Android DSP flags, `pumpPcm16`), `TrackerConfig` / `MatchingPolicy`, SDK error codes (`TajweedError`), and `QuranTarteelException`.
- **[Web Service Worker Template](doc/web/sw.js)** — Ready-to-copy COOP/COEP + cross-origin CDN passthrough Service Worker for Flutter Web.
- **[Voice Search & Auto-Reanchor](doc/VOICE_SEARCH_AND_REANCHOR.md)** — Fuzzy index, `VoiceSearchController` API (`ayahFilter`, `minLength`), uniqueness scoring, and forward stall recovery.
- **[Hands-Free Per-Page Auto-Reanchor](doc/HANDS_FREE_PAGE_REANCHOR.md)** — Developer & AI-agent blueprint for hands-free Mushaf page tracking (`ayahFilter` + `minLength` + `QuranScorer` handoff) while keeping `quran_tarteel` Mushaf-layout-agnostic.
- **[Tajweed Rules & Grading](doc/TAJWEED_RULES_AND_GRADING.md)** — `words_phonemes.json` rule taxonomy (`1..11`), `TajweedConfig`, `RecitationSpeed` duration tables, `SpanDurationCalculator`, `HeldFrontierShield`, Qalqalah burst scoring, and `ReciterError` interpretation.

---

## Requirements

1. **QuranLab API Key** (`qlk_v1_...` from [sdk.quranlab.ai](https://sdk.quranlab.ai)) — Apps key for Android/iOS, Web key for Web, Desktop key for Windows/Linux.
2. **Platform configuration** for `quranlab_tajweedformer` (`^4.2.1`):
   - **Android:** `minSdk >= 26`
   - **iOS:** iOS 15+, `NSMicrophoneUsageDescription` in `Info.plist`, Swift Package Manager enabled, and simulator `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`
   - **Windows:** Windows 10+ x64, Visual Studio C++ tools; unpackaged apps pass `TajweedClientOptions(appId: '...')` and pair with [`quranlab_tajweedformer_record`](https://pub.dev/packages/quranlab_tajweedformer_record) or `model.session()` (the C SDK has no built-in microphone).
   - **Linux:** x86-64, `git`, `libcurl`, and OpenSSL 3 dev headers; uses GTK application id and `quranlab_tajweedformer_record` / `model.session()`.
   - **Web:** HTTPS (or `http://localhost` with a dev key); configure Content-Security-Policy and Service Worker rules (see [`doc/web/sw.js`](doc/web/sw.js)) so `quranlab_tajweedformer`'s loader/iframe and model fetches work cleanly.
3. **`words_phonemes.json` (Bundled):** Already included inside `quran_tarteel` — load with `await QuranRepository.loadBundled()` (no manual download or asset declaration required).

---

## License (لوجه الله تعالى)

Dedicated for the sake of Allah alone:
1. **Free to End Users:** May be used, distributed, or modified only in apps and services completely free of charge to all users.
2. **Strictly Non-Commercial:** May not be sold, placed behind paywalls/subscriptions/IAPs, or monetized with ads.
3. **Pass-Through:** Forks and derivative works must remain open under these exact terms.

*Note: Underlying `quranlab_tajweedformer` SDK runtime binaries, weights, and API keys are subject to QuranLab's separate terms at [sdk.quranlab.ai](https://sdk.quranlab.ai).*
