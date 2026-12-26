# API guide

Start with the [quick start](../README.md#quick-start). This page is for looking things up.

- [Imports](#imports)
- [Where the sound comes from](#where-the-sound-comes-from)
- [`QuranScorer`](#quranscorer)
- [Events](#events)
- [Settings](#settings)
- [Errors](#errors)
- [Debug log](#debug-log)

## Imports

| Import | Gives you |
| :--- | :--- |
| `package:quran_tarteel/quran_tarteel.dart` | Everything, with the QuranLab SDK. Most apps need only this. |
| `package:quran_tarteel/scoring.dart` | The same without the SDK, for your own recogniser or for unit tests. |

| Class | Job |
| :--- | :--- |
| `QuranRepository` | The sounds and Tajweed rules of every word. `await QuranRepository.loadBundled()`; no asset entry needed in your app. |
| `QuranScorer` | Compares what was read with the Quran and sends events. |
| `TajweedSessionBinder` | Connects one take of the SDK to a `QuranScorer`. |
| `TajweedTakeDecoder` | Turns the SDK's output into a `TranscriptionResult`, for search or for your own use. |
| `VoiceSearchController` | Finds an ayah by voice. |

`TajweedClient`, `TajweedModel` and `TajweedSession` belong to the [QuranLab SDK](https://pub.dev/packages/quranlab_tajweedformer). Make one client and one model for the whole app.

## Where the sound comes from

### Android, iOS and web

`model.listen()`, as in the quick start.

### Windows and Linux

The SDK has no microphone there (`listen()` fails with `runtimeUnsupported`). Add `quranlab_tajweedformer_record`:

```dart
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:quranlab_tajweedformer_record/quranlab_tajweedformer_record.dart';

final mic = TajweedRecorder();

Future<TajweedSession> startMic(TajweedModel model, TajweedSessionBinder binder) async {
  final session = await mic.start(
    model,
    options: const TajweedSessionOptions(
      heads: TajweedTakeDecoder.activeHeads,
      topK: TajweedTakeDecoder.defaultTopK,
    ),
  );
  await binder.attach(session);
  return session;
}

Future<void> stopMic(TajweedSession session, TajweedSessionBinder binder) async {
  await mic.stop();
  await binder.finishAndFlush(session);
}
```

### Your own recording

For example to mute the microphone while your app plays an ayah. Open the take with `model.session()` and push 16 kHz mono samples:

```dart
final session = await model.session(
  options: const TajweedSessionOptions(
    heads: TajweedTakeDecoder.activeHeads,
    topK: TajweedTakeDecoder.defaultTopK,
  ),
);
await binder.attach(session);

final recorder = AudioRecorder(); // package:record
final sound = await recorder.startStream(
  const RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: 16000,
    numChannels: 1,
    // Keep these off: they damage Madd endings and weak letters.
    autoGain: false,
    echoCancel: false,
    noiseSuppress: false,
  ),
);
// From quranlab_tajweedformer_record. To mute, drop the samples here.
unawaited(pumpPcm16(sound, (samples) async {
  if (!isPlaying) await session.pushInt16(samples);
}));

// Stop:
await recorder.stop();
await binder.finishAndFlush(session);
```

Some Android phones still filter the sound. `androidConfig: AndroidRecordConfig(audioSource: AndroidAudioSource.unprocessed)` asks for the raw microphone.

### Your own recogniser

Import `scoring.dart` and call `scorer.feedTranscript(...)`. Each result holds **the whole take so far**, not only what is new:

```dart
import 'package:quran_tarteel/scoring.dart';

Future<QuranScorer> makeScorer(String wordsPhonemesJson) async {
  final scorer = QuranScorer(
    repository: QuranRepository()..loadJsonString(wordsPhonemesJson),
    isTajweed: false,
  );
  await scorer.initialize();
  scorer.setTargetAyah(112, 1);
  return scorer;
}

void onHeard(QuranScorer scorer) => scorer.feedTranscript(
      const TranscriptionResult(
        text: 'قuلهuوa',
        tokens: ['ق', 'u', 'ل', 'ه', 'u', 'و', 'a'],
        timestamps: [0.30, 0.42, 0.60, 0.74, 0.86, 1.02, 1.10],
        durations: [0.08, 0.10, 0.12, 0.08, 0.10, 0.10, 0.08],
        speech: true,
      ),
    );
```

| Field | Meaning |
| :--- | :--- |
| `tokens` | **Required.** The sounds: Arabic consonants, `a i u`, and long `aa ii uu` ([how they look](SKIPPED_AND_MISMATCH_HANDLING.md#what-cleanasr-looks-like)). `<...>` and `\|` are ignored. |
| `timestamps` | **Required**, one for each token: when it ends, in seconds. |
| `durations` | How long each token lasts, in seconds. Needed for Tajweed. |
| `text` | The tokens joined. Used by voice search. |
| `speech` | `false` when the reader is silent. This is how a stop (waqf) is known, so set it. |
| `isFinal` | `true` on the last result of a take. |
| `streamEpoch` | Give every take another number. |
| `neuralAcoustics` | What the model was unsure about, one for each token. Optional. |

Qalqalah needs scores that only the QuranLab model gives. With another recogniser in Tajweed mode, set `TajweedConfig(checkQalqalah: false)`.

### Only the recognised sounds

`TajweedTakeDecoder.decodeSessionStream(session, vocab: model.tokens)` gives a stream of `TranscriptionResult` without comparing it to the Quran. Pass `requireQalqalahHead: false` when the take uses `wordOnlyHeads`.

| Heads for `TajweedSessionOptions` | When |
| :--- | :--- |
| `TajweedTakeDecoder.activeHeads` | Tajweed |
| `TajweedTakeDecoder.wordOnlyHeads` | Voice search, or words without Tajweed. Then also pass `requireQalqalahHead: false` to the binder or the decoder. |

Pass `topK: TajweedTakeDecoder.defaultTopK` for tracking. Without it, `general` mode cannot forgive letters the model misheard.

## `QuranScorer`

Call `initialize()` once, then choose a place, then feed it.

| Method | What it does |
| :--- | :--- |
| `setTargetAyah(surah, ayah)` | Start at this ayah. |
| `setTargetWord((surah:, ayah:, word:))` | Start at this word. |
| `setTargetSurah(surah)` | Start at the beginning of the surah. |
| `setTargetRange(start, end)` | Track only these words, also over several surahs. |
| `setTargetTrack(track)` | The same with a `QuranTrack` you built (`repository.buildRangeTrack`). |
| `jumpToWord(index)` | Move inside the current track. |
| `keyOf(index, trackId: event.trackId)` | The surah, ayah and word of an event, or `null` when it belongs to an old track. |
| `setTajweedMode(on)` | Turn Tajweed on or off. |
| `updateConfig(config)` | Change any setting while running. |
| `updateTajweedConfig(config)` | Change only the Tajweed checks. |
| `resetBuffer()` | Forget what was heard and keep the place. The binder does it for every new take; you rarely need it. |
| `dispose()` | Free it. Afterwards every call throws `disposed`. |

- `setTargetAyah` and `setTargetWord` stay in the current track when it holds that place. Otherwise they load the surah.
- When **you** move the place, no event tells you to clear colours. Clear them yourself from there on.
- A track ends where it ends: after the last word of a surah, choose the next surah.

## Events

All come from `scorer.onEvent`, in order. The newest event about a word is always the right one.

| Event | When | Useful fields |
| :--- | :--- | :--- |
| `WordPlacementEvent` | A word was passed. The next one to read is `wordIndex + 1`. | `wordIndex`, `isStructuralSkip` (it was skipped), `startTimestamp`, `endTimestamp` |
| `WordVerdictEvent` | Right after it, with the result. Again later if a Tajweed mistake is found late (`revision` 2 or more). | `verdict`, `skipReason`, `cleanAsr`, `expectedPhonemes`, `tajweedErrors` |
| `AyahCompletedEvent` | The next ayah began, or the take ended on the ayah's last word (`reason`). | `surah`, `ayah`, `hadSkippedWords` |
| `TrackCompletedEvent` | The take ended on the last word of the track. | `trackId` |
| `AutoReanchorEvent` | Tracking jumped. | `previousWordIndex`, `newWordIndex` |

| `verdict` | Colour | Meaning |
| :--- | :--- | :--- |
| `correct` | green | Right. |
| `tajweedWarning` | yellow | The word is right, with Tajweed mistakes in `tajweedErrors` ([Tajweed](TAJWEED_RULES_AND_GRADING.md)). |
| `skipped` | red | Skipped, or read wrongly: see `skipReason` ([Red words](SKIPPED_AND_MISMATCH_HANDLING.md)). |

A word turns red only when a later word is heard clearly. Until then the reader may still correct it.

After an `AutoReanchorEvent`, clear the colours from `newWordIndex` on. After a jump forward, the words in between get no verdict; mark them yourself if you want them red.

## Settings

### `TrackerConfig`

| Field | Default | Meaning |
| :--- | :--- | :--- |
| `matchingStrictness` | `general` | `general` or `strict`. `strict` never allows a wrong letter or vowel, whatever `policy` says. |
| `policy` | from the line above | Exact limits, see below. For example, turn lookback off. |
| `recitationSpeed` | `normal` | Lengths for Tajweed only. Does not change word matching. |
| `tajweed` | all checks on | Which rules to check, and `qalqalahTau` ([Tajweed](TAJWEED_RULES_AND_GRADING.md#choosing-the-checks)). |
| `enableAutoReanchor` | `false` | Follow a reader who jumps to another place in the track. |
| `reanchorStallThreshold` | `100` | How many unmatched letters to wait for before that. `30` finds the place after a few words. |
| `reanchor` | | Limits of the jump ([Voice search and jumps](VOICE_SEARCH_AND_REANCHOR.md#following-a-reader-who-jumps)). |
| `enableDebugLogs` | `false` | See [Debug log](#debug-log). |

`TrackerConfig.general(speed: ...)` is a shortcut for the same fields. To switch between the two modes while running, use `copyWith(matchingStrictness: ...)`; your `policy` stays.

### `MatchingPolicy`

| Field | `general` | `strict` | Meaning |
| :--- | :---: | :---: | :--- |
| `maxConsonantEdits` | `3` | `0` | Wrong letters allowed. Short words allow fewer: none up to 3 letters, 1 up to 7, 2 up to 11. |
| `maxVowelEdits` | `2` | `0` | Wrong vowels allowed. |
| `maxTotalCost` | `6.5` | `0` | Limit for all mistakes together. `0` means no such limit; `strict` comes from the two zeros above. |
| `maxLookaheadWords` | `3` | `3` | How many words the reader may skip and be found at once. |
| `maxLookbackWords` | `8` | `8` | How far back tracking may go by itself. **`0` is recommended:** it never goes back. |
| `lookbackTargetVerdicts` | red, yellow | red, yellow | Which words it may go back to. |

The four costs (`vowelEditCost` `1.35`, `vowelSubCost` `0.65`, `longToShortCost` `0.70`, `consonantEditCost` `2.25`) rarely need a change.

```dart
// general, never goes back
const general = TrackerConfig(policy: MatchingPolicy(maxLookbackWords: 0));

// strict, never goes back
const strict = TrackerConfig(
  matchingStrictness: MatchingStrictness.strict,
  policy: MatchingPolicy(maxLookbackWords: 0),
);
```

### What `strict` accepts

- Every letter and every vowel, exactly. Allowed ways of reading a word (joined, or stopped on) all count as right.
- When the reader stops (`speech: false`), the last short vowel of the word may be missing.
- Letters before a word that belong to no word are passed over, for example a repeated beginning.

On a real microphone some right words still turn red, when the model misses or mishears a letter. Say so in your app, or offer `general`.

### What `general` forgives

- A few wrong letters or vowels, within the limits above.
- One letter in a word that the model itself was unsure about: the right one had a probability of `0.20` or more.
- Letters the model heard after a pause but did not write.
- An added letter, only while the model is unsure of it (below `0.90`).

With Tajweed on, forgiven letters and vowels still show up in `tajweedErrors`.

## Errors

### From this package

`QuranTarteelException`, with a `code`:

| Code | Cause |
| :--- | :--- |
| `uninitialized` | Used before `initialize()`, or before the Quran data or the search index was loaded. |
| `disposed` | Used after `dispose()`. |
| `missingCalibrationThreshold` | Qalqalah is checked without `qalqalahTau`. Comes as an error on `onEvent`; everything else goes on. |
| `missingAcousticHead` | The take was opened without the heads that are needed. |
| `invalidReferenceData` | The `words_phonemes.json` you loaded is damaged. |
| `isolateStartTimeout` | The background worker did not start within 10 seconds. |

### From the SDK

`TajweedError`, with `code`, a `message` and a `fix` you can show:

```dart
try {
  model = await client.model(onProgress: showProgress);
} on TajweedError catch (e) {
  switch (e.code) {
    case TajweedErrorCode.needsConnection:
    case TajweedErrorCode.downloadFailed:
      // No internet yet. Try again later: the download goes on where it stopped.
      retryLater(e.message);
    case TajweedErrorCode.checksumMismatch:
    case TajweedErrorCode.modelInvalid:
      // Damaged files: remove them, then call client.model() again.
      await client.removeModels();
    default:
      showError('${e.message}\n${e.fix}');
  }
}
```

`model.listen()` can fail with `microphoneDenied` or `microphoneUnavailable`. Errors during a take reach the binder's `onError`. All codes: [sdk.quranlab.ai/docs/errors](https://sdk.quranlab.ai/docs/errors).

## Debug log

Set `enableDebugLogs: true` and listen to `scorer.onLog`:

```dart
scorer.onLog.listen((entry) => debugPrint(entry.toString(ansi: false)));
```

```text
[01:45:33.690][Seq] ✓ w331 ref="فaكaaنa"
[01:45:40.410][Seq] ✓ w344 ref="تaقu" asr="تaق" waqf sp=0
[01:45:43.272][Seq] ✗ w350 ref="لiغaدi" mismatch reason=consEdits(1>0) got="لiغaضiu" -> w351
[01:45:45.120][Seq] ⚠ w340 ref="ظaaلiمiiن" tj=[madd:underheld(0.22s/0.40s)]
[01:45:50.100][Seq] ↻ Reanchor 12->45 dist=1 off=3
```

`✓` right, `⚠` Tajweed mistake, `✗` red (`reason` says why, `got` is what was heard), `↻` jump, `•` start, settings and pauses (`sp 1->0`). `w331` is the word's index in the track.
