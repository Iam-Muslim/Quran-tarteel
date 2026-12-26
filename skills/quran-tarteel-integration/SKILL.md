---
name: quran-tarteel-integration
description: Build and debug Flutter apps that follow a Quran recitation with quran_tarteel - word tracking, Hifz checking, Tajweed mistakes, red (skipped or misread) words, finding an ayah by voice, hands-free start on a Mushaf page. Use when adding, configuring or reviewing quran_tarteel or quranlab_tajweedformer in an app.
compatibility: Dart ^3.11.0, Flutter >=3.44.0, quranlab_tajweedformer ^4.2.2
---

# Building an app with `quran_tarteel`

The package (`2.1.0`) listens through the QuranLab SDK and says which word was read, and how. The app brings the screens, the Arabic text and the page numbers. The package has only sounds: ayah `(s, a)` of the app's text must have `repository.getVerse(s, a).wordCount` words.

## 1. The engine

Copy this class. Make one for the whole app.

```dart
import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

/// Make one for the whole app, not one per screen.
class ReciteEngine {
  late final TajweedModel model;
  late final QuranRepository repository;
  late final QuranScorer scorer;
  late final TajweedSessionBinder binder;
  TajweedSession? _session;

  Future<void> init({void Function(int done, int total)? onDownload}) async {
    final client = await TajweedClient.create(
      const String.fromEnvironment('QURANLAB_KEY'),
      // Windows without a package identity also needs the id of your key:
      // options: const TajweedClientOptions(appId: 'com.example.app'),
    );
    // Downloads about 56 MB the first time, then works offline.
    model = await client.model(onProgress: onDownload);
    repository = await QuranRepository.loadBundled();
    scorer = QuranScorer(
      repository: repository,
      isTajweed: true, // false: only right, wrong and skipped words
      config: TrackerConfig(
        // Never go back to earlier words by itself.
        policy: const MatchingPolicy(maxLookbackWords: 0),
        // Follow a reader who skips further on. Leave these three out to wait
        // at the skipped place instead (Hifz).
        enableAutoReanchor: true,
        reanchorStallThreshold: 30,
        reanchor: const ReanchorPolicy(allowBackward: false, maxDistRatio: 0.15),
        tajweed: TajweedConfig(
          qalqalahTau: TajweedTakeDecoder.resolveValidatedQalqalahTau(model),
        ),
      ),
    );
    await scorer.initialize();
    binder = TajweedSessionBinder(
      vocab: model.tokens,
      scorer: scorer,
      onError: (error, stackTrace) => debugPrint('Recitation error: $error'),
    );
  }

  /// Listens to the microphone (it asks for the permission itself), from the
  /// word [from]. Without it, the reader goes on where the last take ended.
  Future<void> start({QuranWordKey? from}) async {
    if (from != null) scorer.setTargetWord(from);
    final session = _session = await model.listen(
      options: const TajweedSessionOptions(
        heads: TajweedTakeDecoder.activeHeads,
        topK: TajweedTakeDecoder.defaultTopK,
      ),
    );
    await binder.attach(session);
  }

  Future<void> stop() async {
    final session = _session;
    _session = null;
    if (session != null) await binder.finishAndFlush(session);
  }

  Future<void> dispose() async {
    await stop();
    await binder.dispose();
    scorer.dispose();
  }
}
```

- Key: free from sdk.quranlab.ai, passed with `--dart-define=QURANLAB_KEY=...`. Never write it into the source.
- `quran_tarteel.dart` exports the SDK. Do not add `quranlab_tajweedformer` with another version, and do not copy `words_phonemes.json` into the app.
- Android `minSdk = 26`. iOS 15+ with `NSMicrophoneUsageDescription`.
- Windows and Linux: `model.listen()` has no microphone. Add `quranlab_tajweedformer_record`; `TajweedRecorder().start(model, options: ...)` gives the session, `stop()` ends it, then call `binder.finishAndFlush(session)`.
- macOS: not supported by the SDK. Only `package:quran_tarteel/scoring.dart` with another recogniser through `scorer.feedTranscript(...)`. Each `TranscriptionResult` holds the whole take so far, with `tokens` and `timestamps`.

## 2. The events

```dart
final engine = ReciteEngine();
await engine.init();
final colors = <QuranWordKey, Color>{}; // (surah:, ayah:, word:) -> color

engine.scorer.onEvent.listen((event) {
  switch (event) {
    case WordPlacementEvent():
      // This word was just read: move your cursor after it.
      final word = engine.scorer.keyOf(event.wordIndex, trackId: event.trackId);
    case WordVerdictEvent():
      final word = engine.scorer.keyOf(event.wordIndex, trackId: event.trackId);
      if (word == null) return; // from a surah that was left meanwhile
      colors[word] = switch (event.verdict) {
        WordEvaluationVerdict.correct => Colors.green,
        WordEvaluationVerdict.tajweedWarning => Colors.amber, // event.tajweedErrors
        WordEvaluationVerdict.skipped => Colors.red, // event.skipReason
      };
    case AutoReanchorEvent():
      // Tracking jumped: what was coloured from here on is no longer valid.
      final place = engine.scorer.keyOf(event.newWordIndex, trackId: event.trackId);
      if (place != null) colors.removeWhere((w, _) => w.compareTo(place) >= 0);
    case AyahCompletedEvent():
    case TrackCompletedEvent():
      break;
  }
});

await engine.start(from: (surah: 1, ayah: 1, word: 1));
```

- The newest event of a word is always right. A Tajweed mistake may arrive later (`revision` 2 or more).
- `keyOf` gives `null` for events of a surah that was left. Skip them.
- When the app itself moves the place (`setTargetAyah`, `setTargetWord`, `jumpToWord`), it clears its own colours.

## 3. Which mode

| The user wants | Config |
| :--- | :--- |
| everyday reading, learning, Tajweed | the default (`MatchingStrictness.general`) |
| Hifz, every letter exact | `TrackerConfig(matchingStrictness: MatchingStrictness.strict)` |
| never go back by itself, in either mode | add `policy: MatchingPolicy(maxLookbackWords: 0)` |
| only words, no Tajweed | `QuranScorer(isTajweed: false, ...)` |
| follow a reader who skips further on | `enableAutoReanchor: true, reanchorStallThreshold: 30, reanchor: ReanchorPolicy(allowBackward: false, maxDistRatio: 0.15)` |

`recitationSpeed` only changes the lengths of Tajweed holds.

## 4. Red words and Tajweed mistakes

- Red (`WordEvaluationVerdict.skipped`): `skipReason` is `SkipReason.skipped` (nothing heard) or `SkipReason.mismatch` (something else heard, in `cleanAsr`). `tajweedErrors` is `null`.
- Several red words in a row: only the first has `cleanAsr`.
- `cleanAsr` and `expectedPhonemes` are sounds: Arabic consonants, `a i u` for fatha, kasra, damma, `aa ii uu` for long vowels, `ں` for a hidden noon. Never show them as Quran text.
- Yellow (`tajweedWarning`): read `event.tajweedErrors`. `errorType` is `normal` (a letter), `tashkeel` (a vowel) or `tajweed` (a rule: `expectedRule?.ruleType`, `durationStatus`, `actualDuration`, `expectedDuration` in seconds).

## 5. Finding an ayah by voice

```dart
final search = VoiceSearchController(
  repository: engine.repository,
  // So that the search still works when the reader opens with these.
  ignorePrefixes: const ['ءaعuuذuبiلaaهiمiنaشaيطaaنiرaجiiم', 'بiسمiلaaهiرaحمaaنiرaحiiم'],
  useAdaptiveErrorRatio: true,
  allowSuffixFallback: true,
);
search.onSearchResult.listen((result) {
  final match = result?.topMatch;
  if (match == null) return;
  if (result!.isUnique) {
    // Open match.surah, match.ayah, then engine.start(from: ...)
  } else {
    // Show result.candidates as a list
  }
});
await search.startSearch();

final session = await engine.model.listen(
  options: const TajweedSessionOptions(
    heads: TajweedTakeDecoder.wordOnlyHeads,
    endOnSilenceMs: 1500, // ends by itself after 1.5 s of silence
  ),
);
var heard = '';
TajweedTakeDecoder.decodeSessionStream(
  session,
  vocab: engine.model.tokens,
  requireQalqalahHead: false,
).listen(
  (result) {
    heard = result.text;
    if (heard.isNotEmpty) search.processRealtime(heard);
  },
  onDone: () => search.stopSearch(heard), // the last look, also at short readings
);
```

- `startWordIdx`, `wordIdx` and `endWordIdx` count from 0. Add 1 for a `QuranWordKey`.
- Search only while no ayah is chosen. For one page, pass `ayahFilter: (surah, ayah) => ...` on every call, and call `search.clear()` when the page is turned.
- To go on with tracking from the found ayah in the same take, copy the `HandsFreePage` class from [doc/HANDS_FREE_PAGE_REANCHOR.md](https://github.com/Iam-Muslim/Quran-tarteel/blob/HEAD/doc/HANDS_FREE_PAGE_REANCHOR.md). It also cuts off Isti'adha and Basmalah.

## 6. Do not

- Do not call `scorer.resetBuffer()` or open a new take at a pause, an ayah end or a page turn.
- Do not run two takes at once. Run start and stop one after the other; users tap quickly.
- Do not make a new client or model for each screen.
- Do not forget `TajweedEnded` on `binder.onSessionEvent`: a take ends by itself in the background, on a phone call, or after 20 minutes.
- Do not play sound while listening, and do not turn on `autoGain`, `echoCancel` or `noiseSuppress` when recording yourself.
- Do not write a number for `qalqalahTau`. Use `TajweedTakeDecoder.resolveValidatedQalqalahTau(model)`.
- Do not ignore an `AutoReanchorEvent` to stay forward only. Use `maxLookbackWords: 0` and `allowBackward: false`.
- Do not use names that no longer exist: `TrackerConfig.strict()`, `TrackerConfig.beginner()`, `MatchingStrictness.beginner`, `TajweedConfig.none()`, `CtcWordScorer`, `SkipReason.noise`, `QuranDictationMatcher.alignWord`.

More: [API guide](https://github.com/Iam-Muslim/Quran-tarteel/blob/HEAD/doc/API_GUIDE.md), [Tajweed](https://github.com/Iam-Muslim/Quran-tarteel/blob/HEAD/doc/TAJWEED_RULES_AND_GRADING.md), [app checklist](https://github.com/Iam-Muslim/Quran-tarteel/blob/HEAD/doc/AI_INTEGRATION_GUIDE.md).
