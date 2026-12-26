<div align="center">

### الحمد لله رب العالمين • بفضل الله و برحمته

</div>

# Changelog

All notable changes to the `quran_tarteel` package are documented in this file.

## 2.1.0

No public name was removed. `AlignmentOp` has a new value, `faint`: a `switch` over it without a default needs one more case.

**Words**

* **Fewer right words turn red (`general`):** After a pause the model often hears letters, or whole weak words, that it does not write. `TokenNeuralAcoustics.faintBefore` and `whisperedBefore` now carry them, and they no longer count as missing.
* **One bad word no longer turns the next one red (`general`):** What was heard between a misread word and the next clear one is matched once more before those words turn red. Nothing is decided later than before.
* **A right word at a stop stays green (`strict`):** After a misread word, a right word turned red when the reader stopped on it and dropped its last vowel.
* **`strict` stays strict with your own `policy`:** `strict` together with `MatchingPolicy(maxLookbackWords: 0)` silently became `general`. Now wrong letters and vowels are never allowed in `strict`, and the policy changes only the rest. If your app passed both, it shows more red words now.
* **Added letters are caught (`general`):** An extra consonant inside a word is a mistake when the model is sure of it (`0.90` or more).
* **Short words are not found by chance:** After skipped letters, a word of one or two consonants (`ما`, `في`) counts once the next word is heard too, or the reader stops. After more than three of them, `general` also wants it exact. `ما` turned green inside `سماوات`.
* **Words are not judged before they end (`general`):** A word whose last letter also comes earlier in it, or with a pause inside a long Madd, now waits for its ending.
* **Faster without Tajweed (`general`):** With `isTajweed: false` a word is accepted once all its consonants are heard.

**Tajweed**

* **Lengths are measured correctly:** Holds longer than 1.25 s (2.50 s for the long Madds) were read as 0.08 s, so good Madds were called too short. Leen, and a Shaddah or Ghunnah after a long Madd, now get their own length.
* **Rules at the end of a word are graded:** They are known once the next letter is heard. A mistake found then arrives as another `WordVerdictEvent` with `revision: 2` or more.
* **A word that ends with a Monfasel** is accepted when its Madd ends, not when it starts.
* **Limits come from real reciters of each speed.** Aared and Leen need more than two counts in `normal`, and more than four in `slow`. See [the table](doc/TAJWEED_RULES_AND_GRADING.md#choosing-the-speed).
* **Qalqalah:** The burst is looked for near the letter instead of at a fixed distance, which missed it in correct reading.
* **A missing `qalqalahTau` no longer stops tracking:** The error still arrives on `onEvent`, and only the Qalqalah check is left out.

**Jumps and search**

* **Fewer wrong jumps:** A similar passage just past the allowed distance also blocks an uncertain jump. With `enableAutoReanchor`, an ayah left out is no longer taken for a few skipped words when the next ayahs open alike (Al-Falaq). A jump lands on the word being read, not on a later repeat of it.
* **A wrong jump is undone** when the reader corrects themselves, soon after it, also with `allowBackward: false` (needs `maxLookbackWords > 0`).
* **Fewer wrong lookbacks:** Going back takes six matching consonants in a row instead of any two words.
* **No more stuck jumps (`strict`):** When the first words after a skipped ayah were misheard, the new place was found but never used.
* **Faster long searches:** Queries over 64 letters, and every query on the web, take about a third of the time. A `VoiceSearchController` disposed while loading no longer leaves its worker running.

**Guides and example**

* The guides are shorter and rewritten for building an app, with complete classes for tracking and for a [hands-free start](doc/HANDS_FREE_PAGE_REANCHOR.md).
* The example waits for a take to end before it changes the surah.

## 2.0.0

* **Track-Based Scoring API (Breaking):** Replaced surah-coupled alignment coordinates and `ContinuousQuranWord` / `QuranCoordinate` with track-local `QuranTrack` indexing and 1-based `QuranWordKey` (`({int surah, int ayah, int word})`). Added `QuranScorer.setTargetTrack`, `setTargetRange`, `setTargetSurah`, `setTargetAyah`, `setTargetWord`, `jumpToWord`, `keyOf(wordIndex, {trackId})`, and `TrackCompletedEvent`. Moved `WordEvaluationVerdict` and `PhonemeSpan` into `core_types.dart`.
* **Local Lookback & Reanchor Controls (Breaking):** Renamed `MatchingPolicy.maxSkipWords` → `maxLookaheadWords`. Added `maxLookbackWords` (default `8`; docs recommend `0` to disable) and `lookbackTargetVerdicts` (default `{WordEvaluationVerdict.skipped, WordEvaluationVerdict.tajweedWarning}`). Local lookback requires a 2-word pair `(w, w+1)`, prefers forward matches in scope, and runs cleanly after the final word of a track. Added `ReanchorPolicy.allowBackward` (default `true`).
* **Simplified Presets & Config (Breaking):** Removed `MatchingStrictness.beginner`, `TrackerConfig.strict(...)`, `TrackerConfig.beginner(...)`, `TajweedConfig.none(...)`, `CalibrationProfile` dependency on `TrackerConfig`, `MatchingPolicy.allowTrailingConsonantDeletion`, `capConsonantEditsByWordLength`, and `RecitationSpeed.harakahBaseSeconds`. `MatchingPolicy.fromStrictness` builds policies directly for `general` (default) and `strict`.
* **SDK Bridge, Search & Tajweed Updates (Breaking):** Switched `TokenNeuralAcoustics.qalqalahScore` to nullable with `isQalqalahComplete` / `hasQalqalahGap` coverage tracking; replaced `TranscriptionResult.audioElapsedSeconds` with `speech`. Simplified `TajweedSessionBinder` (removed `onTranscription` / `isAttached`; resets scorer buffer on backend switch at chunk 0) and `TajweedTakeDecoder` calibration helpers. Converted `PhonemesSearchSpan` / `PhonemesSearchResult` to record typedefs and removed `AyahSearchMatch.isMultiAyah`, `textPhoneme`, and `VoiceSearchResult.hasCandidates`.
* **Skipped / Mismatch Diagnostics (`SkipReason`):** Every `WordEvaluationVerdict.skipped` event now reports `skipReason` (`SkipReason.skipped` or `SkipReason.mismatch`) with raw tj3 `cleanAsr` (first skipped word only on multi-word skips) and `tajweedErrors: null`.
* **Strict-Mode Waqf & `speech` Hold:** In `MatchingStrictness.strict`, stopping (`!speech || isFinal`) allows dropping a single non-doubled trailing short vowel when `refCons >= 2`, and prefix-extension holds while `speech == true` instead of prematurely committing a shorter word.
* **Compact Debug Logs (`enableDebugLogs`):** Replaced verbose `[DEBUG]`/`(track=X v=-1)` lines with symbol-tagged logs (`✓`, `⚠`, `✗`, `↻`, `•`), `waqf` / `sp=0` / `edits=c/v` markers, `sp 0->1`/`1->0` edge logs, and dropped passing plain-letter Tajweed span spam.
* **Tests & Docs:** Updated documentation across `README.md` and `doc/` to match the current API, removed redundant/dead pass-through branches in `lib/scoring.dart`, and consolidated tests into `lookahead_lookback_test.dart`, `auto_reanchor_test.dart`, `tajweed_system_test.dart`, and `scoring_and_contract_test.dart`.

## 1.2.2

* **Removed Stage-2 CTC Word Verification (Breaking Cleanup):** Removed `CtcWordScorer` (`lib/src/dictation/ctc_scorer.dart`), `AcousticHeadWindow`, `TranscriptionResult.headWindow`, `inter1_log_probs` head requests/buffering in `TajweedTakeDecoder`, and word/site/fusion calibration members (`SiteErrorClass`, `SiteCalibration`, `wordValidated`, `wordPresetTaus`, `fusionHeads`, `defaultFusionWeight`, `fusionWeightsByClass`, `clipMin`, `clipMax`, `sites`, `fusionWeightForClass`, `wordTauForStrictness`). Word matching now runs directly through `QuranDictationMatcher` / `VariantWordMatcher` without dual-head matrix copying or `strictUnverifiedEdit` rejections.
* **Fixed `missingCalibrationThreshold` Crash:** Removed the unused `word.presets.<preset>.tau` check from `MatchingPolicy.fromCalibration` that crashed on `calibration.json` profiles lacking `word.presets.general.tau`.

## 1.2.1

* **TajweedFormer SDK Sync (`^4.2.2`):** Updated `quranlab_tajweedformer` dependency constraint to `^4.2.2` (over Android `4.1.2`, iOS/Windows/Linux `4.1.1`, Web `4.1.2`, and Core `4.1.1-c4`), bringing busy-device chunk pacing fixes, Android keystore attestation fallbacks, safe Android `session.cancel()` stream closing without process termination, per-key config/model isolation, `TajweedClientOptions(accelerator: false)` for CPU-only iOS runs, `client.cancelDownload()`, smart `client.model(onProgress: ...)` skipping prefetch when already open or on-device, and non-blocking Windows/Linux `client.storage()` during downloads. Updated docs and example references to `4.2.2` and fixed API/AI guide symbol names.
* **Calibrated Matching Presets (`strict`, `general`, `beginner`):** Replaced the legacy `easy` / `normal` / `hard` names with the author-aligned `MatchingStrictness` presets (`TrackerConfig.beginner()`, `TrackerConfig.general()`, `TrackerConfig.strict()`), driven by `CalibrationProfile` (`TajweedTakeDecoder.resolveCalibrationProfile(model)`) and two-stage DP + CTC LLR verification:
  * `beginner`: forgiving preset for very fast recitation and weaker/non-native accents (Stage-2 acoustic rejection disabled).
  * `general` (default): balanced preset for normal, everyday recitation (Stage-2 `word.presets.strict.tau`).
  * `strict`: for professional or slow recitation, or strict word-by-word grading (exact consonants, tight vowel tolerance, Stage-2 Bayes-tie `0.0` nats).
* **Real-Scenario Matching Tests:** Added `test/matching_system_test.dart` covering identity, benign fast-recitation variants, cross-word false positives, acoustic vs non-acoustic slips, and end-to-end sequencer runs over Surah 1 (exact, fast, and one omitted word).

## 1.2.0

* **Documentation & README Refresh:** Updated `README.md` with the new banner, QuranLab model attribution, and improved presentation for Flutter & Dart developers.

## 1.1.2

* **TajweedFormer & Record SDK Sync (`^4.2.1`):** Updated `quranlab_tajweedformer` dependency constraint to `^4.2.1` (bringing Android SDK `4.1.1`'s 60s `MicBacklog` capture buffering so slow devices no longer drop mic audio during `model.listen()`, plus `4.2.0`'s non-disruptive background model updates, 30s `reportRecited` window, signed-clock C SDK fixes, and `model.reference.words()` / `crossAyah()` / `names()` exports), and updated docs for `quranlab_tajweedformer_record` `4.2.1` / `record` `7.2.0`.
* **Cleanup & Example Fixes:** Removed unused legacy `QuranTarteelErrorCode.microphonePermissionDenied`, fixed `example/lib/main.dart` stop fallback (avoiding `session.finish()` after `session.cancel()`), and ensured `example/android/app/build.gradle.kts` enforces `minSdk >= 26`.

## 1.1.1

* **Flutter Web (`dart2js`) Compatibility:** Fixed `Unsupported operation: Uint64List not supported on the web` in `findNearMatches` (`lib/src/search/fuzzy_matcher.dart`) by falling back to the `Int32List`-based DP matcher on JS targets while keeping 64-bit Myers bit-parallel search on Dart VM and Wasm. Resolves silent Web failures in `VoiceSearchController` (including `ignorePrefixes` and `PageAnchor`-style hands-free discovery) and `AutoReanchorFinder`.

## 1.1.0

* **Scoped Voice Search (`VoiceSearchController`):** Added optional `ayahFilter` (`bool Function(int surah, int ayah)?`) and `minLength` (`int`) parameters to `processRealtime(...)` (default `minLength = 6`) and `stopSearch(...)` (default `minLength = 4`, clamped to `>= 1`), filtering candidates by `(surah, ayah)` before `bestPerAyah`, `maxCandidates`, and `isUnique` ranking while preserving identical default behavior when omitted.
* **Hands-Free Per-Page Documentation:** Added [`doc/HANDS_FREE_PAGE_REANCHOR.md`](doc/HANDS_FREE_PAGE_REANCHOR.md) and updated [`README.md`](README.md), [`doc/README.md`](doc/README.md), [`doc/VOICE_SEARCH_AND_REANCHOR.md`](doc/VOICE_SEARCH_AND_REANCHOR.md), and [`doc/API_GUIDE.md`](doc/API_GUIDE.md) so developers and AI agents can cleanly wire page-scoped hands-free recitation + `QuranScorer` handoff without coupling Mushaf page layouts into `quran_tarteel`.

## 1.0.0

* Elhamdule Allah The Greatest .

## 0.2.1

* Maintenance release and package metadata update for pub.dev publishing.

## 0.2.0 — Matching System Improvements

* **Improved Word Matching & False-Green Rejection**: Refined `QuranDictationMatcher` and `DictationSequencer` alignment calibration, confidence weighting, and boundary handling to prevent false-green commits and cross-word leaks.
* **Streaming Recovery & Frontier Shield**: Improved stutter handling, consecutive-word skip confirmation, lookahead on final Ayah words, and Tajweed Frontier Shield protection for held terminal Madd sounds.
* **Muqattaat & Reference Alignment**: Verified 1:1 Muqattaat alignment with calligraphy word counts in `expected_tj3.zfx` and expanded unit test coverage in `test/word_matcher_test.dart`.

## 0.1.0 — Architecture Modularization & Developer Ergonomics

### Modular Entry Points
* **`package:quran_tarteel/quran_tarteel.dart`**: Unified high-level SDK facade combining on-device neural ASR and full Tajweed verification.
* **`package:quran_tarteel/engine.dart`**: Speech-to-phoneme recognition and acoustics layer. Allows apps to access raw phonemes, timestamps, and neural logits without scoring overhead.
* **`package:quran_tarteel/scoring.dart`**: Pure Dart recitation scoring and Tajweed verification layer. Evaluates transcripts from any speech engine in pure Dart (Flutter, CLI, isolates, servers), with no Flutter asset or ASR dependencies.

### Audio Source Abstraction
* **`QuranAudioSource`**: Pluggable interface for feeding audio into the recognition engine.
* **`MicrophoneAudioSource`**: Native 16 kHz Float32 microphone recording with hardware DSP filters bypassed.
* **`StreamAudioSource`**: Feed external audio streams (WebRTC calls, remote sessions, audio files, synthetic generators).
* **Simplified Audio Lifecycle**: Added `engine.startListening({QuranAudioSource? source})`, `engine.stopListening()`, and `engine.isListening`.

### Pluggable Reference Providers
* **`QuranReferenceProvider`**: Abstract provider decoupling reference metadata (`expected_tj3.zfx`, ayah boundaries, word maps) from Flutter assets.
* **`QuranLabReferenceProvider` (Default in `.sdk()`)**: Dynamically discovers and loads `expected_tj3.zfx` from the on-device cache verified by QuranLab SDK during initialization, without manual asset bundling in `pubspec.yaml`.
* **`FlutterAssetReferenceProvider`**: Asset loader for Flutter applications with cascading fallback paths.
* **`FileReferenceProvider`**: Load reference files directly from the filesystem (desktop, server, or custom cache).
* **`MemoryReferenceProvider`**: In-memory byte array provider for headless unit testing.

### Instant Mus'haf Page Recording
* **Zero-Click Page Start**: Added support for instant re-anchoring when `reanchorStallThreshold == 0` (with a safe query guard of at least 8 phonetic characters), allowing Mus'haf apps to start recording hands-free without requiring the user to tap a verse first.

### Fast Coordinate System
* **32-Bit Packed Key Arithmetic**: Added `packWordKey(surah, ayah, wordIndex)`, `unpackWordKey(key)`, `packAyahKey(surah, ayah)`, and `unpackAyahKey(key)`.
* **Zero Allocation Lookups**: `WordMatchedEvent.packedWordKey`, `WordMatchedEvent.packedAyahKey`, and `AutoReanchorEvent.packedAyahKey` enable instant O(1) integer map lookups in presentation layers without string allocations.

### Structured Lifecycle & Exceptions
* **`QuranTarteelStatus`**: Strongly-typed state machine (`uninitialized`, `downloadingModel`, `ready`, `listening`, `paused`, `error`, `disposed`) exposed via `engine.status` and `engine.onStatusChanged`.
* **Typed Domain Exceptions**: `QuranTarteelException`, `QuranModelDownloadException`, `QuranAuthenticationException`, `QuranAudioSourceException`, `QuranReferenceNotFoundException`, and `QuranTrackingException`.

### Tajweed & Tracking Optimizations
* **Consolidated Tajweed Subsystem**: Merged internal checker classes from `tajweed_checkers.dart` directly into `tajweed_engine.dart`, eliminating circular import cycles and simplifying internal dependencies.
* **Matcher Trace Allocation Bypass**: `QuranDictationMatcher` skips backtrack trace generation when `isTajweed: false`, eliminating unnecessary object allocations during standard recitation.
* **Memoized ASR Tokens**: `AsrTokenProcessor` memoizes character timestamps, neural acoustics, and durations to avoid redundant list allocations during high-frequency audio streaming.

---

## 0.0.1 — Initial Release

* **TajweedFormer Engine**: Integration with the official QuranLab SDK (`quranlab_tajweedformer`).
* **Real-Time Word Recitation Tracking**: Dynamic DTW phoneme alignment across all 6,236 Ayahs.
* **Deterministic Tajweed Matrix**: Real-time verification of Madd durations, Ghunnah, Qalqalah, Shaddah, and Tashkeel.
* **Directional Blank Attribution**: Implementation attributing CTC blanks to true physical phonation intervals.
* **Tajweed Frontier Holding Shield**: Prevents premature word commitments while reciters sustain prolonged vowels into the microphone.
* **Hands-Free Dictation**: Streaming 16 kHz float audio pipeline with automatic verse re-anchoring.
* **Voice Search ("Recite to Navigate")**: Instant sub-second phonetic search across the entire Quran.

---

<div align="center">

### هذا من فضل ربي - ربنا تقبل منا انك انت السميع العليم

</div>
