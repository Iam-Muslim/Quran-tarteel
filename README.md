<sub>وما اسالكم عليه من اجر ان اجري الا على رب العالمين • الحمد لله رب العالمين • بفضل الله و برحمته</sub>

<br />
<a href="https://github.com/yayaiu6/Real-Time-Quran-recitation-tracker-System">
  <img width="2400" alt="quran_tarteel — Real-time Quran word matching and optional Tajweed engine powered by QuranLab" src="https://github.com/user-attachments/assets/1f180486-a4a0-43ab-b70d-913140d30b51" />
</a>

<br />

<div align="center">

# Quran Tarteel — ترتيل القرآن

**Follow a Quran recitation word by word, on the device and offline: right, wrong and skipped words, Tajweed mistakes, and finding any ayah by voice. For Flutter, powered by [QuranLab](https://quranlab.ai) TajweedFormer.**

[![Powered by QuranLab](https://img.shields.io/badge/Models-QuranLab%20TajweedFormer-2D6A4F?style=flat-square)](https://huggingface.co/Quran-Lab/tajweedformer-v4)
[![Full Example App](https://img.shields.io/badge/Example-Tarteel%20Tracker%20App-1E3A5F?style=flat-square)](https://github.com/yayaiu6/Real-Time-Quran-recitation-tracker-System)
[![Platforms](https://img.shields.io/badge/Platforms-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20Linux%20%7C%20Web-33453B?style=flat-square)](#platform-setup)

<sub>Dedicated solely for the sake of Allah (<code>لوجه الله تعالى</code>)</sub>

</div>

---

## What it does

| | |
| :--- | :--- |
| **Word tracking** | Tells you which word was just read, and whether it was right, wrong or skipped. |
| **Tajweed** | Madd, Ghunnah, Shaddah, Qalqalah, vowels and swapped letters, with the measured and the expected length. |
| **Voice search** | Finds the ayah being read among all 6,236, or only on the open page. |
| **Finding the place again** | When the reader skips further on, tracking follows. |

**What your app brings:** the screens, the Mushaf pages, and the Arabic text. The package knows the *sounds* of every word, not its written text. Split your text into the same words: ayah `(s, a)` must have `repository.getVerse(s, a).wordCount` words.

## Quick start

**1. Install.** Do not pin another version of `quranlab_tajweedformer`; it comes with this package.

```sh
flutter pub add quran_tarteel
```

**2. Get a free key** (`qlk_v1_...`) from [sdk.quranlab.ai](https://sdk.quranlab.ai), and do the [platform setup](#platform-setup) below.

**3. Add the engine.** This class is complete; copy it as it is.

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

**4. Colour the words.** Surah, ayah and word numbers all start from 1.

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

**5. Run it.**

```sh
flutter run --dart-define=QURANLAB_KEY=qlk_v1_...
```

## `general` or `strict`

| | Use it for | Setting |
| :--- | :--- | :--- |
| **`general`** (default) | Everyday reading, learners, and Tajweed mode. Forgives small slips and letters the model misheard. | nothing to set |
| **`strict`** | Hifz. Every letter and vowel must be right. Only the last vowel may be dropped when the reader stops. | `matchingStrictness: MatchingStrictness.strict` |

To never go back to earlier words, add `policy: MatchingPolicy(maxLookbackWords: 0)`. It works the same in both modes.

`recitationSpeed` (`fast`, `normal`, `slow`) is something else: it only sets how long Madds and other holds should be.

## Find an ayah by voice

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

To start on the open page without choosing an ayah, see [Hands-free start](doc/HANDS_FREE_PAGE_REANCHOR.md).

## Five rules that prevent most problems

1. **Let one take run on** over pauses, ayah ends and page turns. Do not call `scorer.resetBuffer()` in between.
2. **One take at a time.** Finish it before you start another, and before you change the surah.
3. **Listen to `binder.onSessionEvent`.** `TajweedEnded` means the take ended by itself: the app went to the background, a phone call came, or the 20 minutes a take can hold are over. Call `stop()` and update your button; `start()` without `from` then goes on from the same place.
4. **Never show `event.cleanAsr` as Quran text.** It is sounds (`لiغaضiu`), not writing.
5. **Do not play sound while listening.** The model would hear it as the reader.

## Platform setup

| Platform | What it needs |
| :--- | :--- |
| **Android** | `minSdk = 26`, and an Apps key with your package name and signing certificates. |
| **iOS** | iOS 15+, `NSMicrophoneUsageDescription`, Swift Package Manager, and an Apps key with your bundle id. For the Simulator: `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`. |
| **Web** | HTTPS (or `http://localhost` with a development key) and a Web key. If your site needs COOP/COEP headers, copy [doc/web/sw.js](doc/web/sw.js). |
| **Windows** | Windows 10+ x64, Visual Studio C++ tools, a Desktop key and its `appId`. `model.listen()` has no microphone here: use [`quranlab_tajweedformer_record`](https://pub.dev/packages/quranlab_tajweedformer_record), [as shown here](doc/API_GUIDE.md#windows-and-linux). |
| **Linux** | x86-64, `git`, the libcurl and OpenSSL 3 development files, a Desktop key. Microphone as on Windows. |
| **macOS** | Not supported by the QuranLab SDK. You can use `scoring.dart` with your own recogniser. |

Needs Dart `^3.11.0` and Flutter `>=3.44.0`.

## Guides

| I want to... | Read |
| :--- | :--- |
| see every class, method, event and setting | [API guide](doc/API_GUIDE.md) |
| show red words well | [Red words](doc/SKIPPED_AND_MISMATCH_HANDLING.md) |
| show Tajweed mistakes | [Tajweed](doc/TAJWEED_RULES_AND_GRADING.md) |
| search by voice, or follow a reader who jumps | [Voice search and jumps](doc/VOICE_SEARCH_AND_REANCHOR.md) |
| start on the open page without choosing an ayah | [Hands-free start](doc/HANDS_FREE_PAGE_REANCHOR.md) |
| make a finished app solid | [App checklist](doc/AI_INTEGRATION_GUIDE.md) |

**Examples:** a [full app](https://github.com/yayaiu6/Real-Time-Quran-recitation-tracker-System), and a [small one in this repository](example/lib/main.dart).

**With an AI assistant:** run `dart run skills@ get` in your app. It gives Claude Code, Cursor, Copilot and others the instructions for this package. There is also an [llms.txt](llms.txt).

## License (لوجه الله تعالى)

Dedicated for the sake of Allah alone:
1. **Free to End Users:** May be used, distributed, or modified only in apps and services completely free of charge to all users.
2. **Strictly Non-Commercial:** May not be sold, placed behind paywalls/subscriptions/IAPs, or monetized with ads.
3. **Pass-Through:** Forks and derivative works must remain open under these exact terms.

*Underlying `quranlab_tajweedformer` SDK binaries, weights, and API keys are subject to QuranLab's separate terms at [sdk.quranlab.ai](https://sdk.quranlab.ai).*
