<sub>وما اسالكم عليه من اجر ان اجري الا على رب العالمين • الحمد لله رب العالمين • بفضل الله و برحمته</sub>

<br />
<a href="https://github.com/yayaiu6/Real-Time-Quran-recitation-tracker-System">
  <img width="2400" alt="quran_tarteel — Real-time Quran word matching and optional Tajweed engine powered by QuranLab" src="https://github.com/user-attachments/assets/1f180486-a4a0-43ab-b70d-913140d30b51" />
</a>

<br />

<div align="center">

# Quran Tarteel — ترتيل القرآن

**Real-time, offline on-device Quran recitation tracking, deterministic Tajweed grading, Hifz mistake detection, and 6,236-ayah voice search for Flutter & Dart — a Tarteel-style engine powered by [QuranLab](https://quranlab.ai) TajweedFormer V4.**

[![Powered by QuranLab](https://img.shields.io/badge/Models-QuranLab%20TajweedFormer%20V4-2D6A4F?style=flat-square)](https://huggingface.co/Quran-Lab/tajweedformer-v4)
[![Full Example App](https://img.shields.io/badge/Example-Tarteel%20Tracker%20App-1E3A5F?style=flat-square)](https://github.com/yayaiu6/Real-Time-Quran-recitation-tracker-System)
[![Platforms](https://img.shields.io/badge/Platforms-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20Linux%20%7C%20macOS%20%7C%20Web-33453B?style=flat-square)](#platform--audio-setup)

<sub>Dedicated solely for the sake of Allah (<code>لوجه الله تعالى</code>)</sub>

</div>

---

| Tajweed Grading | Strict Hifz Mode | 6,236-Ayah Voice Search | 100% On-Device |
| :---: | :---: | :---: | :---: |
| Madd, Qalqalah, Ghunnah, Shaddah, Tashkeel & letter swaps | Zero-tolerance word checking with stopped-waqf support | Myers 64-bit fuzzy search & hands-free page discovery | Offline `Isolate` DP engine powered by TajweedFormer V4 |

`quran_tarteel` (`2.0.0`) is the headless engine for Tarteel-style Quran apps — your app owns Mushaf UI, page layouts, audio capture, and SDK lifecycle.

```text
[01:45:33.690][Seq] ✓ w331 ref="فaكaaنa"
[01:45:40.410][Seq] ✓ w344 ref="تaقu" asr="تaق" waqf sp=0
[01:45:43.272][Seq] ✗ w350 ref="لiغaدi" mismatch reason=consEdits(1>0) got="لiغaضiu" -> w351
[01:45:45.120][Seq] ⚠ w340 ref="ظaaلiمiiن" tj=[madd:underheld(0.22s/0.40s)]
[01:45:50.100][Seq] ↻ Reanchor 12->45 dist=1 off=3
```

- **Real-Time Tajweed Grading (`TajweedEngine` & `TajweedConfig`):** Deterministic on-device checks from bundled `assets/words_phonemes.json` for **Madd** (`1..7`, duration by `RecitationSpeed`), **Qalqalah** (`8`, neural burst scoring via `attr_qalqalah`, late errors with a higher `revision`), **Shaddah** (`9`), **Ghunnah** (`10`), **Plain Letters** (`11`), **Tashkeel** (short vowel errors), and **Letter Swaps** — emitted as prioritized `ReciterError` diagnostics.
- **Word Matching & Hifz Checking (`QuranScorer`):** Background-worker DP alignment (`Isolate` on IO, in-process on Web) with pronunciation variants, contiguous `QuranTrack` / `setTargetRange`, two explicit presets (`strict` for zero-tolerance Hifz/exact grading with stopped-waqf support; `general` for fluent recitation & Tajweed mode), forward lookahead, and optional local lookback (`maxLookbackWords: 0` recommended).
- **Mistake & Skip Diagnostics (`SkipReason`):** Every `WordEvaluationVerdict.skipped` (red) event reports `SkipReason.skipped` or `SkipReason.mismatch` with raw tj3 `cleanAsr` phonemes so apps can show accurate feedback without inventing wrong Arabic words.
- **Auto-Reanchor (`AutoReanchorFinder`):** Active-track stall recovery with Mutashabihat ambiguity guarding (`enableAutoReanchor`).
- **Recite-to-Navigate Voice Search (`VoiceSearchController`):** 64-bit Myers fuzzy search (DP fallback on JS/long queries) across all 6,236 ayahs, with `ignorePrefixes`, `useAdaptiveErrorRatio`, `allowSuffixFallback`, and `ayahFilter` for hands-free Mushaf page entry.

---

## Entry Points

| Import | Purpose |
| :--- | :--- |
| `package:quran_tarteel/quran_tarteel.dart` | Full integration: re-exports `quranlab_tajweedformer`, `scoring.dart`, `TajweedTakeDecoder`, and `TajweedSessionBinder`. |
| `package:quran_tarteel/scoring.dart` | Standalone scoring layer (`QuranRepository`, `QuranScorer`, `VoiceSearchController`, config, `SkipReason`, events, Tajweed types). Only `loadBundled()` / `loadAsset()` uses `flutter/services.dart`. |

---

## Quick Start

### 1. Install & Get a QuranLab Key

Add `quran_tarteel: ^2.0.0` to `pubspec.yaml` (avoid pinning a conflicting `quranlab_tajweedformer` version). Get a key (`qlk_v1_...`) from [sdk.quranlab.ai](https://sdk.quranlab.ai): Apps key (Android/iOS), Web key (Web), or Desktop key (Windows/Linux).

> `assets/words_phonemes.json` is already bundled inside `quran_tarteel`. Call `await QuranRepository.loadBundled()` with no extra `pubspec.yaml` asset entry.

### 2. Track Recitation (With Optional Tajweed)

```dart
import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

// 1. Initialize one TajweedClient + model at app scope.
final client = await TajweedClient.create(
  const String.fromEnvironment('QURANLAB_KEY'),
  options: const TajweedClientOptions(
    appId: 'com.example.app', // required for unpackaged Windows builds
  ),
);
final model = await client.model(
  onProgress: (done, total) {}, // ~56.5 MB download on first run; cached offline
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
    // Recommended: forward-only. Leave it out to let a wrong jump be undone.
    policy: const MatchingPolicy(maxLookbackWords: 0),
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

scorer.onEvent.listen((RecitationEvent event) {
  switch (event) {
    case WordPlacementEvent():
      final key = scorer.keyOf(event.wordIndex, trackId: event.trackId);
      // Move cursor to 1-based (key?.surah, key?.ayah, key?.word)
    case WordVerdictEvent():
      if (event.verdict == WordEvaluationVerdict.skipped) {
        // event.skipReason: SkipReason.skipped or SkipReason.mismatch
        // event.cleanAsr: raw tj3 phonemes; event.tajweedErrors is null
      } else {
        // correct or tajweedWarning; inspect event.tajweedErrors
      }
    case AyahCompletedEvent():
    case TrackCompletedEvent():
    case AutoReanchorEvent():
      break;
  }
});

// 4. Bind any open TajweedSession (model.listen() or model.session()).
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

// On stop: report recited range before finishing while session is open.
await session.reportRecited(surah: 1, ayahFrom: 1, ayahTo: 1);
await binder.finishAndFlush(session);
```

Toggle Tajweed dynamically with `scorer.setTajweedMode(false)` or `scorer.updateTajweedConfig(...)`.

#### Choosing `MatchingStrictness` (`strict` vs `general`)

Pick the preset that matches your app — do not leave `general` on if you want zero-tolerance word checking:

| Preset | Key Defaults (`MatchingPolicy`) | Best For |
| :--- | :--- | :--- |
| **`strict`** | `maxConsonantEdits: 0`, `maxVowelEdits: 0`, `maxTotalCost: 0.0` (allows single trailing short-vowel waqf only when stopped, `!speech \|\| isFinal`; rejects `trailingVowel`, no `altProbs` rescue) | **Hifz / memorization checking & strict word-by-word grading** — turns any wrong word, consonant swap, or vowel mistake red immediately. |
| **`general`** (default) | `maxConsonantEdits: 3`, `maxVowelEdits: 2`, `maxTotalCost: 6.5` (runtime cap `refCons ~/ 4` + 1 `altProbs >= 0.20` rescue) | **Everyday fluent/fast recitation, learners & Tajweed-grading apps** — lets `TajweedEngine` pinpoint specific letter/vowel/duration errors (`ReciterError`) instead of blunt skips. |

Both presets keep free leading skip and are separate from `RecitationSpeed` (`slow`, `normal`, `fast`), which only adjusts Tajweed duration thresholds. Full policy table: [doc/API_GUIDE.md](doc/API_GUIDE.md#4-configuration-reference).

### 3. Search Any Ayah by Voice

```dart
final search = VoiceSearchController(
  repository: repo,
  ignorePrefixes: const ['ءaعuuذuبiلaaهiمiنaشaيطaaنiرaجiiم', 'بiسمiلaaهiرaحمaaنiرaحiiم'],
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

TajweedTakeDecoder.decodeSessionStream(
  session,
  vocab: model.tokens,
  requireQalqalahHead: false,
).listen((res) {
  if (res.text.isNotEmpty) search.processRealtime(res.text);
});

search.onSearchResult.listen((VoiceSearchResult? result) {
  final top = result?.topMatch; // surah, ayah, wordIdx, startAyah, endAyah, distance, score
  final isUnique = result?.isUnique ?? false;
});
```

For hands-free Mushaf page tracking, see [doc/HANDS_FREE_PAGE_REANCHOR.md](doc/HANDS_FREE_PAGE_REANCHOR.md).

---

## Using AI Coding Assistants (Optional)

Not required for `pub.dev` or runtime use, but this package includes machine-readable docs for AI coding tools:

- **Dart Agent Skill (`skills/quran-tarteel-integration/SKILL.md`):** Run `dart run skills@ get` in your Flutter app to load verified integration instructions and anti-patterns into Cursor, Claude Code, Copilot, or Antigravity.
- **LLM index:** [llms.txt](llms.txt) (compact `llmstxt.org` map for AI/RAG tools).
- **Repo agent rules:** [AGENTS.md](AGENTS.md).
- **Production DO/DON'T guide:** [doc/AI_INTEGRATION_GUIDE.md](doc/AI_INTEGRATION_GUIDE.md).

---

## Platform & Audio Setup

| Platform | Recommended Wiring |
| :--- | :--- |
| **Android / iOS** | Apps key + `model.listen()` + `TajweedSessionBinder` (Android SDK `4.1.1+` buffers up to 60s of audio during slower inference). |
| **Web** | Web key + `model.listen()`. Copy [doc/web/sw.js](doc/web/sw.js) for COOP/COEP + cross-origin CDN passthrough. |
| **Windows / Linux** | Desktop key + `TajweedClientOptions(appId: '...')` on unpackaged Windows + [`quranlab_tajweedformer_record`](https://pub.dev/packages/quranlab_tajweedformer_record) (`^4.2.2`) or `model.session()` + `pumpPcm16`. |
| **Custom Mic / Raw PCM** | `AudioRecorder().startStream(RecordConfig(..., autoGain: false, echoCancel: false, noiseSuppress: false))` -> `pumpPcm16(stream, session.pushInt16)`. Keep solo DSP off. |
| **Custom ASR** | Import `package:quran_tarteel/scoring.dart` and call `scorer.feedTranscript(result)`. |

---

## Core Runtime Rules

1. **Keep the ASR stream continuous:** Never call `scorer.resetBuffer()` on silence, pauses, or natural ayah/page advances. Reset only on start/stop, manual jump, or voice-discovery handoff.
2. **Run page search only when unanchored:** Once locked on an ayah, use active-track `AutoReanchorFinder` only for long stalls.
3. **Serialize native SDK lifecycle & fence stale chunks:** Guard `create`/`model`/`open`/`dispose` under one async lock with `.timeout(...)`, and filter late chunks by `streamEpoch`.
4. **Call `session.reportRecited(...)` before `session.finish()`.**
5. **Mute mic during UI cues & disable solo DSP:** Drop outgoing frames during playback over `model.session()` + `pumpPcm16`.

---

## Documentation

| Guide | Covers |
| :--- | :--- |
| [doc/README.md](doc/README.md) | Documentation index, data flow diagram, and `lib/` layout. |
| [doc/AI_INTEGRATION_GUIDE.md](doc/AI_INTEGRATION_GUIDE.md) | Production DO/DON'T invariants and suggested host-app architecture. |
| [doc/API_GUIDE.md](doc/API_GUIDE.md) | All integration modes, `QuranScorer` controls, exact `MatchingPolicy` defaults, errors, and SDK failover. |
| [doc/TAJWEED_RULES_AND_GRADING.md](doc/TAJWEED_RULES_AND_GRADING.md) | Rule taxonomy (`1..11`), `RecitationSpeed` duration tables, Qalqalah burst scoring, and `ReciterError`. |
| [doc/SKIPPED_AND_MISMATCH_HANDLING.md](doc/SKIPPED_AND_MISMATCH_HANDLING.md) | Red-word `SkipReason`, raw `cleanAsr` mapping guide, and choosing `strict` vs `general`. |
| [doc/VOICE_SEARCH_AND_REANCHOR.md](doc/VOICE_SEARCH_AND_REANCHOR.md) | `VoiceSearchController`, local lookback, and `AutoReanchorFinder`. |
| [doc/HANDS_FREE_PAGE_REANCHOR.md](doc/HANDS_FREE_PAGE_REANCHOR.md) | Hands-free Mushaf page-scoped search and `QuranScorer` handoff. |

## Example Apps

- **Full App:** [Real-Time-Quran-recitation-tracker-System](https://github.com/yayaiu6/Real-Time-Quran-recitation-tracker-System)
- **Minimal In-Repo Example:** [example/lib/main.dart](example/lib/main.dart) ([example/README.md](example/README.md))

## Requirements

- **Dart / Flutter:** Dart `^3.11.0`, Flutter `>=3.44.0`, `quranlab_tajweedformer: ^4.2.2`.
- **Android:** `minSdk >= 26`.
- **iOS:** iOS 15+, `NSMicrophoneUsageDescription`, Swift Package Manager, simulator `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`.
- **Windows:** Windows 10+ x64, VS C++ tools; unpackaged builds need `TajweedClientOptions(appId: '...')` + `quranlab_tajweedformer_record` or `model.session()`.
- **Linux:** x86-64, `git`, `libcurl`, OpenSSL 3 dev headers; GTK app id + `quranlab_tajweedformer_record` or `model.session()`.
- **Web:** HTTPS (or `http://localhost` dev key) + CSP/Service Worker ([doc/web/sw.js](doc/web/sw.js)).

## License (لوجه الله تعالى)

Dedicated for the sake of Allah alone:
1. **Free to End Users:** May be used, distributed, or modified only in apps and services completely free of charge to all users.
2. **Strictly Non-Commercial:** May not be sold, placed behind paywalls/subscriptions/IAPs, or monetized with ads.
3. **Pass-Through:** Forks and derivative works must remain open under these exact terms.

*Underlying `quranlab_tajweedformer` SDK binaries, weights, and API keys are subject to QuranLab's separate terms at [sdk.quranlab.ai](https://sdk.quranlab.ai).*
