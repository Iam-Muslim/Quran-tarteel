# Voice search and jumps

| The reader... | Use |
| :--- | :--- |
| has no ayah chosen yet | [Voice search](#voice-search), or [hands-free start](HANDS_FREE_PAGE_REANCHOR.md) for the open page |
| skips one to three words | nothing; tracking finds it by itself and marks them red |
| jumps further, inside the same surah | [Following a reader who jumps](#following-a-reader-who-jumps) |
| goes to another surah | voice search again, then `setTargetAyah` |

## Voice search

The [README](../README.md#find-an-ayah-by-voice) has a complete example.

| Call | What it does |
| :--- | :--- |
| `preloadIndex()` | Loads the index. Do it early; `startSearch()` waits for it. `onIndexLoadingChanged` tells when it is loading. |
| `startSearch()` | Begins a new search. |
| `processRealtime(text)` | Searches with the whole text heard so far. Call it for every result. Returns a result only when it is sure of one ayah. |
| `stopSearch(text)` | The last search, after the reader stopped. |
| `clear()` | Forgets the search, for example when the page is turned. |
| `dispose()` | Frees it. |

Each search also arrives on `onSearchResult`:

| `VoiceSearchResult` | |
| :--- | :--- |
| `isUnique` | `true`: one ayah fits clearly better than all others. Open it. |
| `topMatch` | The best one, as an `AyahSearchMatch`. |
| `candidates` | All that fit, the best first. Show them as a list when `isUnique` is `false`. |

| `AyahSearchMatch` | |
| :--- | :--- |
| `surah`, `ayah` | The ayah. When the reading runs over several ayahs, the middle one. |
| `startAyah`, `endAyah` | The first and the last ayah of the reading. |
| `startWordIdx`, `wordIdx`, `endWordIdx` | Its first, middle and last word, **counted from 0**. Add 1 for a `QuranWordKey`. |
| `score` | `0` to `1`, `1` is exact. |

### Options

| Option | Default | Advice |
| :--- | :---: | :--- |
| `ignorePrefixes` | none | Isti'adha and Basmalah, as in the README, so that they do not disturb the search. |
| `useAdaptiveErrorRatio` | `false` | `true`: stricter for short readings. |
| `allowSuffixFallback` | `false` | `true`: when nothing fits, also tries without the beginning. |
| `ayahFilter` | all ayahs | On each call: search only some ayahs, for example `(surah, ayah) => surah == 2`. |
| `minLength` | `6`, at the stop `4` | On each call: how many letters are needed. With a narrow `ayahFilter`, `stopSearch(minLength: 2)` also finds `يس`. |
| `requireUnique` | `false` | On `stopSearch`: return nothing when more than one ayah fits. |

Many ayahs begin alike. The search then stays unsure until the reader comes to a word that differs.

## Following a reader who jumps

Off by default: tracking waits at the skipped place, which is right for Hifz. To follow the reader:

```dart
const config = TrackerConfig(
  policy: MatchingPolicy(maxLookbackWords: 0),
  enableAutoReanchor: true,
  reanchorStallThreshold: 30,
  reanchor: ReanchorPolicy(allowBackward: false, maxDistRatio: 0.15),
);
```

When that many letters fit nowhere near, the package looks for them in the whole track. It jumps only when one place is clearly the best, so in ayahs that are alike it waits for more. Then `AutoReanchorEvent` arrives:

```dart
void onJump(AutoReanchorEvent event) {
  final place = scorer.keyOf(event.newWordIndex, trackId: event.trackId);
  if (place == null) return;
  colors.removeWhere((word, _) => word.compareTo(place) >= 0);
  scrollTo(place);
}
```

The words in between get no verdict.

| `ReanchorPolicy` | Default | Meaning |
| :--- | :---: | :--- |
| `allowBackward` | `true` | `false`: only jump forward. |
| `maxDistRatio` | `0.22` | How much of the text may differ. Smaller: fewer wrong jumps. |
| `ambiguityDistGap` | `3` | How much better than the next similar place it must be. |
| `ambiguityWordGap` | `2` | Places closer than this count as the same. |
| `fullQueryMaxLen`, `frontQueryMaxLen`, `tailQueryMaxLen` | `64`, `36`, `28` | How many letters are compared: all, only the first, only the last. |
| `minQueryLen`, `maxMinQueryLen` | `8`, `18` | The fewest letters to compare. |

It searches only the current track: one surah, or your `setTargetRange`.

## Going back

`MatchingPolicy.maxLookbackWords` lets tracking go back by itself when the reader repeats red or yellow words. The default is `8`, but **`0` is recommended**: going back clears colours the reader has already seen.

If you keep it on:

- It needs about six consonants in a row that fit, so that short words do not trigger it by chance.
- `lookbackTargetVerdicts` chooses the words it may go back to. Add `WordEvaluationVerdict.correct` for green words too.
- It also undoes a wrong jump, even with `allowBackward: false`, but only soon after it. With `0`, a wrong jump stays.
- It arrives as an `AutoReanchorEvent` whose `newWordIndex` is smaller than `previousWordIndex`. Handle it like any other jump.

Do not ignore such events to stay "forward only": tracking has already moved. Use `maxLookbackWords: 0` and `allowBackward: false`.
