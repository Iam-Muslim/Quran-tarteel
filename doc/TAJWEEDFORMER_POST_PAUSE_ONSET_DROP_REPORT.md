# TajweedFormer V4 Bug Report: Post-Pause Onset Phoneme Drop in Streaming Takes

## 1. Summary

In a single continuous streaming session (`TajweedSession`), reciting **immediately after a mid-take silence** (`chunk.speech: true -> false -> true`) causes the **initial phonemes of the resumed utterance to be absent from `chunk.decoded.text`**.

- On **Surah 112 (Al-Ikhlas)**, reciting **Ayah 1** (`قُلْ هُوَ اللَّهُ أَحَدٌ`), pausing, and then reciting **Ayah 2** (`اللَّهُ الصَّمَدُ`) causes the onset (`ءaلaaهu` / `ءaلaa`) to be missing from `chunk.decoded.text` across multiple repeated attempts before finally emitting `ل aa`.
- Starting a **fresh take** directly on Ayah 2 catches `اللَّهُ الصَّمَدُ` on the first attempt.
- The **initial utterance of a take** (after 13.12 s of silence at `startMs=13120`) emits `"ق u"` immediately without dropping onset phonemes.
- Timeline continuity (`firstFrame` and `startMs` vs. wall-clock time) and source-level audits confirm zero audio frames are dropped, gated, modified, or reset in either the app (`Natlu`) or `quran_tarteel`.
- This report strictly separates **verified observations** from **unknowns inside the closed-source engine/model**. It makes **no assumptions** about internal causes inside `qlcore` or the model weights.

---

## 2. Environment, SDK & Model Versions

### Verified from `Natlu/pubspec.lock` and `quranlab_tajweedformer-4.2.2/CHANGELOG.md`
| Component | Version / Identifier |
| --- | --- |
| Flutter plugin | `quranlab_tajweedformer: 4.2.2` |
| Plugin SHA-256 (`pubspec.lock`) | `3482948b4094edc59f8130e47bab2a1092d82b4912ff842256cf34a64d96a43f` |
| Quran Lab Core (native) | `4.1.1-c4` |
| Windows / Linux C SDK (wrapped by 4.2.2) | `4.1.1` |
| Android SDK (wrapped by 4.2.2) | `4.1.2` |
| iOS SDK (wrapped by 4.2.2) | `4.1.1` |
| Web SDK (wrapped by 4.2.2) | `4.1.2` |

### Verified from local offline model `manifest.json`
| Field | Value |
| --- | --- |
| `family` | `"tajweedformer"` |
| `model_id` | `"v4.1"` |
| `version` | `"4.1.3"` |
| `revision` | `"v4.1.3-2026-11-17.p2"` |
| `default_context` | `"c16_l128"` |
| `contexts` | `["c8_l256", "c16_l128", "c16_l256", "c24_l256", "c16_l64"]` |
| `min_sdk_version` | `"4.0.0"` |
| `tokens_sha256` | `"66fe6eb81b15506270f9e3c6efb0724cda757cd54326f26ca4bcd6be4f3b2aa4"` |

### Fill in from runtime before sending (not captured in logs below)
- Platform / OS / Device: `[fill in — e.g., Windows 11 x64 / Android model]`
- `chunk.backend`: `[fill in — e.g., TajweedBackend(cpu, cpu, cpu)]`
- Live runtime `model.id`, `model.version`, `model.build`, `model.defaultContext`: `[fill in if different from manifest.json above]`

> Note: In the live session, `Natlu` opens the model via `client.model()` and passes default `TajweedClientOptions()`. The offline `manifest.json` above is from the local model build inspected during debugging (`v4.1.3-2026-11-17.p2`).

---

## 3. Audio Capture & Session Configuration

All facts below are verified directly from source code:

### Audio capture (`Natlu/lib/core/app_audio_processor.dart`)
- Format: `AudioEncoder.pcm16bits` (little-endian Int16 PCM)
- Sample rate: `16000 Hz`
- Channels: `1` (mono)
- Solo DSP flags:
  - `autoGain: false`
  - `echoCancel: false`
  - `noiseSuppress: false`
- No VAD, no amplitude gating, no silence trimming, no packet dropping. Every decoded `Int16List` chunk is forwarded verbatim via `onChunk(samples, false)`.

### Forwarding (`Natlu/lib/app/recitation_orchestrator.dart:1101-1102`)
```dart
if (QuranAudioService.instance.isPlaying || !_isRecording) return;
_engine.transcribe(chunk, isFinal: isFinal);
```
No gating or dropping based on speech state or amplitude.

### SDK session (`Natlu/lib/engine/sdk_runner.dart:465-471, 647-650`)
- Every PCM chunk is pushed via `session.pushInt16(audioChunk)`.
- Session options in production code:
  ```dart
  const TajweedSessionOptions(
    heads: ['log_probs', 'attr_qalqalah', 'conf'],
    topK: 8,
  )
  ```
- Context:
  - Production default: **not overridden** (uses model's `default_context`, `c16_l128`).
  - Raw `[SDK]` diagnostic run (Section 5, Run A): temporarily passed `context: 'c16_l64'` (and `qalqalahTau: 0.285`, which is used only downstream by `quran_tarteel` for Qalqalah pass/fail comparison and is not sent to the SDK).
- `chunk.speech` is never used to pause, drop, trim, or reset the SDK session or audio buffers.

---

## 4. Reproduction Steps

1. Open a single streaming `TajweedSession` on Surah 112 (Al-Ikhlas).
2. Wait silently after recording starts (~13 s in Run A), then recite Ayah 1: `قُلْ هُوَ اللَّهُ أَحَدٌ`.
   - Observe clean recognition of Ayah 1 on the first attempt.
3. Pause until `chunk.speech` transitions `true -> false` (in Run A: ~6.7 s pause; in Run B: ~2.2 s pause).
4. Resume reciting Ayah 2: `اللَّهُ الصَّمَدُ`.
5. Repeat Ayah 2 after brief pauses.
   - Observe that the word-initial phonemes (`ءaلaaهu` / `ءaلaa`) are missing from `chunk.decoded.text` on the first several attempts before eventually appearing.
6. Control check: stop, start a **new** take directly at Ayah 2 (`اللَّهُ الصَّمَدُ`).
   - Observe that Ayah 2 is recognized immediately on the first attempt.

---

## 5. Observed Evidence (Verbatim Logs)

### Run A — Raw `chunk.decoded.text` printed directly from `session.chunks` (`context: c16_l64`, `tau = 0.285`)

The `[SDK]` lines print `chunk.decoded.text` straight from `quranlab_tajweedformer` **before** `quran_tarteel` executes any decoding or matching logic:

```text
[SDK] ff=328 startMs=13120 speech=true raw="ق u"
[02:25:31.080][DEBUG][Sequencer] chunk.speech: false -> true
[SDK] ff=336 startMs=13440 speech=true raw="ق u ل ه u"
[02:25:31.398][DEBUG][Sequencer] Matched word 0 (112:1:0) ref="قuل" asr="قuل"
[SDK] ff=344 startMs=13760 speech=true raw="ق u ل ه u و a"
[02:25:31.758][DEBUG][Sequencer] Matched word 1 (112:1:1) ref="هuوa" asr="هuوa"
[02:25:32.421][DEBUG][Sequencer] Matched word 2 (112:1:2) ref="لaaهu" asr="لaaهu"
[02:25:33.377][DEBUG][Sequencer] chunk.speech: true -> false
[02:25:33.379][DEBUG][Tajweed] w=3 ["د"->"د" q:0.748/0.285:ok]
[02:25:33.379][DEBUG][Sequencer] Matched word 3 (112:1:3) ref="ءaحaد" asr="ءaحaد"

[SDK] ff=552 startMs=22080 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د"
[02:25:40.059][DEBUG][Sequencer] chunk.speech: false -> true
[SDK] ff=560 startMs=22400 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a"
[SDK] ff=568 startMs=22720 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a م a"
[02:25:41.335][DEBUG][Sequencer] chunk.speech: true -> false

[SDK] ff=648 startMs=25920 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a م a د"
[02:25:43.874][DEBUG][Sequencer] chunk.speech: false -> true
[SDK] ff=656 startMs=26240 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a م a د"
[SDK] ff=664 startMs=26560 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a م a د ه u"
[02:25:45.812][DEBUG][Sequencer] chunk.speech: true -> false

[SDK] ff=752 startMs=30080 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a م a د ه u ص a م a د"
[02:25:48.045][DEBUG][Sequencer] chunk.speech: false -> true
[SDK] ff=760 startMs=30400 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a م a د ه u ص a م a د"
[SDK] ff=768 startMs=30720 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a م a د ه u ص a م a د ه u"
[02:25:50.011][DEBUG][Sequencer] chunk.speech: true -> false

[SDK] ff=840 startMs=33600 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a م a د ه u ص a م a د ه u ص a م a د"
[02:25:51.605][DEBUG][Sequencer] chunk.speech: false -> true
[SDK] ff=848 startMs=33920 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a م a د ه u ص a م a د ه u ص a م a د"
[SDK] ff=856 startMs=34240 speech=true raw="ق u ل ه u و a ل aa ه u ء a ح a د س a م a د ه u ص a م a د ه u ص a م a د ل aa"
[02:25:52.551][DEBUG][Sequencer] Matched word 4 (112:2:0) ref="لaaهu" asr="لaaهu" skippedAsr="سaمaدهuصaمaدهuصaمaد"
[02:25:53.475][DEBUG][Tajweed] w=5 ["د"->"د" q:0.047/0.285:fail]
[02:25:53.476][DEBUG][Sequencer] Matched word 5 (112:2:1) ref="صaمaد" asr="صaمaد" tajweed=[qalqalah:underheld(د->د)]
[02:25:53.810][DEBUG][Sequencer] chunk.speech: true -> false
```

### Run B — Default context (`c16_l128`, `tau = 0.512`)

The exact same symptom occurs under the model's default context (`c16_l128`):

**Excerpt 1 (01:36:36–01:36:52):**
```text
[01:36:36.107][INFO][Sequencer] Jumped to word 0 (112:1:0)
[01:36:37.641][DEBUG][Sequencer] chunk.speech: false -> true
[01:36:37.942][DEBUG][Sequencer] Matched word 0 (112:1:0) ref="قuل" asr="قuل"
[01:36:38.258][DEBUG][Sequencer] Matched word 1 (112:1:1) ref="هuوa" asr="هuوa"
[01:36:38.918][DEBUG][Sequencer] Matched word 2 (112:1:2) ref="لaaهu" asr="لaaهu"
[01:36:39.541][DEBUG][Sequencer] chunk.speech: true -> false
[01:36:39.543][DEBUG][Tajweed] w=3 ["د"->"د" q:0.207/0.512:fail]
[01:36:39.544][DEBUG][Sequencer] Matched word 3 (112:1:3) ref="ءaحaد" asr="ءaحaد" tajweed=[qalqalah:underheld(د->د)]
[01:36:41.762][DEBUG][Sequencer] chunk.speech: false -> true
[01:36:42.115][DEBUG][Sequencer] chunk.speech: true -> false
[01:36:44.953][DEBUG][Sequencer] chunk.speech: false -> true
[01:36:45.934][DEBUG][Sequencer] chunk.speech: true -> false
[01:36:47.209][DEBUG][Sequencer] chunk.speech: false -> true
[01:36:48.805][DEBUG][Sequencer] chunk.speech: true -> false
[01:36:50.392][DEBUG][Sequencer] chunk.speech: false -> true
[01:36:51.048][DEBUG][Sequencer] Matched word 4 (112:2:0) ref="لaaهu" asr="لaaهu" skippedAsr="uصaمaد"
[01:36:52.010][DEBUG][Tajweed] w=5 ["د"->"د" q:0.023/0.512:fail]
[01:36:52.010][DEBUG][Sequencer] Matched word 5 (112:2:1) ref="صaمaد" asr="صaمaد" tajweed=[qalqalah:underheld(د->د)]
[01:36:52.325][DEBUG][Sequencer] chunk.speech: true -> false
```
Note `skippedAsr="uصaمaد"` on word 4 (`112:2:0`): only the trailing `u` of `لaaهu` plus `صaمaد` was emitted before word 4 finally matched on a later repeat.

**Excerpt 2 (01:39:10–01:39:19, same default context):**
```text
Matched word 4 (112:2:0) ref="لaaهu" asr="لaaهu" skippedAsr="صaمaدuصaمaد"
```
Again, `صaمaد` and `uصaمaد` arrived without the leading `ءaلaa` / `لaaه` phonemes on repeated attempts.

### Run C — Downstream `chunk.speech` A/B test (`speech: false` forced in `Natlu`)

To confirm `chunk.speech` handling downstream does not contribute to the issue, `Natlu/lib/engine/tarteel_engine.dart` temporarily passed `speech: false` for every live `TranscriptionResult` fed into `quran_tarteel` (leaving `quran_tarteel` and `sdk_runner.dart` unchanged).

- Result: **Identical behavior** — Ayah 2 (`اللَّهُ الصَّمَدُ`) was still not matched until repeated multiple times.
- After verification, the temporary `speech: false` override was reverted.

---

## 6. Timeline Continuity Analysis (Audio Frames Not Dropped)

From Run A (`session.chunks` timestamps and frame indices, 40 ms/frame, 320 ms/chunk = 8 frames/chunk):

| Transition | `firstFrame` | `startMs` | Audio Δ | Wall-clock Δ |
| --- | --- | --- | --- | --- |
| Clean take start (`ff=328`) → post-pause resume (`ff=552`) | `328 → 552` (`+224`) | `13120 → 22080` | `8960 ms` (`8.96 s`) | `02:25:31.080 → 02:25:40.059` (`8.979 s`) |
| Resume attempt 1 (`ff=552 → 560 → 568`) | `+8` per chunk | `22080 → 22400 → 22720` | `320 ms` per chunk | Continuous |
| Resume attempt 2 (`ff=648 → 656 → 664`) | `+8` per chunk | `25920 → 26240 → 26560` | `320 ms` per chunk | Continuous |
| Resume attempt 3 (`ff=752 → 760 → 768`) | `+8` per chunk | `30080 → 30400 → 30720` | `320 ms` per chunk | Continuous |
| Resume attempt 4 (`ff=840 → 848 → 856`) | `+8` per chunk | `33600 → 33920 → 34240` | `320 ms` per chunk | Continuous |

Duration of preceding `chunk.speech == false` silence intervals in Run A:
- Before attempt 1: `02:25:33.377 → 02:25:40.059` = **`6.682 s`**
- Before attempt 2: `02:25:41.335 → 02:25:43.874` = **`2.539 s`**
- Before attempt 3: `02:25:45.812 → 02:25:48.045` = **`2.233 s`**
- Before attempt 4: `02:25:50.011 → 02:25:51.605` = **`1.594 s`**

And in Run A, `chunk.decoded.text` shows the exact missing onset **at the moment speech resumes**:
- `ff=552`: `"... ء a ح a د"` → `ff=560`: `"... ء a ح a د س a"` (**`ءaلaaهu` missing**)
- `ff=656`: `"... س a م a د"` → `ff=664`: `"... س a م a د ه u"` (**`ءaلaa` missing**)
- `ff=760`: `"... ص a م a د"` → `ff=768`: `"... ص a م a د ه u"` (**`ءaلaa` missing**)
- `ff=848`: `"... ص a م a د"` → `ff=856`: `"... ص a م a د ل aa"` (`ل aa` emitted on the 4th attempt)

---

## 7. Root-Cause Boundary (No Speculation)

### What is verified as **NOT** the cause
1. **Microphone / OS audio DSP (`Natlu/lib/core/app_audio_processor.dart`):** `autoGain`, `echoCancel`, and `noiseSuppress` are all `false`; no VAD or silence suppression exists; every sample packet is forwarded.
2. **App forwarding (`Natlu/lib/app/recitation_orchestrator.dart` & `Natlu/lib/engine/sdk_runner.dart`):** Frames are only skipped if audio playback is active or recording is stopped. `firstFrame` and `startMs` track wall-clock time continuously (`8.96 s` audio vs `8.98 s` wall clock). No session restart occurs.
3. **`chunk.speech` handling downstream (`quran_tarteel`):**
   - Per `quranlab_tajweedformer-4.2.2/lib/src/output.dart`, `chunk.speech` is computed **from the model's own output** (`// Whether the model heard speech in this chunk, from its own output (not the signal's level).`).
   - Downstream, `chunk.speech` only affects:
     - `scoring.dart`: `hasStateSignal = result.isFinal || !result.speech || isNewSegment` (allows empty state updates).
     - `sequencer.dart`: logs `chunk.speech: prev -> curr` and stores `_speech`.
     - `word_matcher.dart`: `if (consumedAllAsr && !isFinal && hasDeletedTrailing && speech) return reject('waitingTrailingPhoneme');`.
   - It never deletes frames, clears buffers, or resets the session. Confirmed by Run C (`speech: false` A/B test).
4. **Streaming context choice alone:** Reproduced under **both** `c16_l128` (default) and `c16_l64`.
5. **Downstream `quran_tarteel` matching/scoring:** The missing tokens (`ءaلaaهu` / `ءaلaa`) are already absent in `chunk.decoded.text` before `quran_tarteel` runs.

### Where the defect is isolated
The onset phonemes are missing **inside `chunk.decoded.text` emitted by `quranlab_tajweedformer: 4.2.2` (Core `4.1.1-c4`, model `v4.1.3`)** after a mid-take silence period (`chunk.speech: true -> false -> true`).

### What is NOT claimed (requires Quran Lab inspection)
Because the native engine (`qlcore`) and model are closed-source, this report does **not** claim to know the internal root cause. Areas worth inspecting on the Quran Lab side include:
- Streaming encoder / decoder state behavior across idle/silence chunks inside an active take (vs. start of a fresh take).
- Frame/blank probabilities in `log_probs` at `ff=552..560`, `ff=656..664`, `ff=760..768`, and `ff=848..856` — specifically whether the model predicts blank/`<eps>` during the onset, or whether the streaming decoder suppresses/delays those tokens.
- Whether `chunk.speech` onset transition latency or internal VAD/state gating interacts with the first 1–2 words after silence inside the native SDK (not in Flutter).
- Whether the same input WAV replayed offline through `model.finish()` / `c8_l256` / `c16_l256` / `c24_l256` reproduces the identical omission.

---

## 8. Suggested Follow-Up Artifacts (If Requested by Author)

If the Quran Lab team needs deeper diagnostics, we can capture and share from the exact same reproducing take:
1. The raw `16 kHz` mono PCM WAV sent into `session.pushInt16(...)`.
2. Per-chunk `chunk.backend`, `chunk.index`, `chunk.firstFrame`, `chunk.startMs`, `chunk.endMs`, `chunk.speech`, `chunk.decoded.settled`, and `chunk.decoded.text`.
3. Per-frame `log_probs` top-1 / runner-up (`chunk.decoded.frames`) across the onset frames after each pause.
4. Runtime `model.id`, `model.version`, `model.build`, and `model.defaultContext`.
