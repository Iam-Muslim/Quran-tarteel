# Hands-free start on the open page

The reader opens a page and recites from any ayah on it, without tapping one first. Voice search finds the ayah; from there `QuranScorer` tracks as usual.

You bring one thing: which ayahs are on which page. The package has no page numbers, because every Mushaf is laid out differently.

## The class

Complete; copy it as it is.

```dart
import 'package:quran_tarteel/scoring.dart';

/// Finds the ayah the reader begins with on the open page, then tracks it.
class HandsFreePage {
  HandsFreePage({
    required this.scorer,
    required this.search,
    required this.isOnPage,
  });

  final QuranScorer scorer; // initialized
  final VoiceSearchController search; // after preloadIndex()
  final bool Function(int surah, int ayah) isOnPage; // the page open now

  TranscriptionResult? _last;
  int _skip = 0; // letters at the start of this take that are not the ayah
  bool _found = false;

  /// Before every take.
  void begin() {
    _last = null;
    _skip = 0;
    _found = false;
    search.clear();
  }

  /// The user turned the page. Once an ayah is found this changes nothing:
  /// a reader who goes on over the page end is simply followed.
  void onPageTurned() {
    if (_found) return;
    _skip = _last?.text.length ?? 0;
    search.clear();
  }

  /// Every result of the take.
  Future<void> onResult(TranscriptionResult result) async {
    _last = result;
    if (_found) return scorer.feedTranscript(_cut(result, _skip));
    final found = await search.processRealtime(
      _cut(result, _start(result)).text,
      ayahFilter: isOnPage,
    );
    if (found != null && !_found) _startAt(found.topMatch!);
  }

  /// After the take: a very short reading (`يس`) is looked up once more.
  Future<void> end() async {
    final last = _last;
    if (_found || last == null) return;
    final found = await search.stopSearch(
      _cut(last, _start(last)).text,
      minLength: 2,
      requireUnique: true,
      ayahFilter: isOnPage,
    );
    if (found != null) _startAt(found.topMatch!);
  }

  void _startAt(AyahSearchMatch match) {
    _found = true;
    _skip = _start(_last!);
    final verse = search.repository.getVerse(match.surah, match.startAyah);
    final word = match.startWordIdx < verse.wordCount ? match.startWordIdx : 0;
    scorer.setTargetWord(
      (surah: match.surah, ayah: match.startAyah, word: word + 1),
    );
    // What was read while searching is graded too.
    scorer.feedTranscript(_cut(_last!, _skip));
  }

  /// Where the ayah starts in [result]: after Isti'adha and Basmalah. While
  /// they are still being read, that is the end of the text.
  int _start(TranscriptionResult result) {
    final text = result.text;
    int start = _skip;
    for (final (first, last) in [
      ('ءaعuuذ', 'رaجiiم'),
      if (!isOnPage(1, 1)) ('بiسمi', 'رaحiiم'), // in Al-Fatihah it is an ayah
    ]) {
      final from = text.indexOf(first, start);
      if (from < 0 || from > start + 2) continue;
      final to = text.indexOf(last, from);
      if (to >= 0 && to < from + 40) {
        start = to + last.length;
      } else if (text.length < from + 40) {
        return text.length;
      }
    }
    return start;
  }

  /// [result] without its first [letters]. Every result holds the whole take,
  /// so they are cut from each one.
  TranscriptionResult _cut(TranscriptionResult result, int letters) {
    int i = 0;
    for (int n = 0; i < result.tokens.length && n < letters; i++) {
      n += result.tokens[i].length;
    }
    List<T> rest<T>(List<T> list) => list.length > i ? list.sublist(i) : [];
    return TranscriptionResult(
      text: rest(result.tokens).join(),
      tokens: rest(result.tokens),
      timestamps: rest(result.timestamps),
      durations: rest(result.durations),
      neuralAcoustics: rest(result.neuralAcoustics),
      isFinal: result.isFinal,
      streamEpoch: result.streamEpoch,
      speech: result.speech,
    );
  }
}
```

## Using it

`engine` and `search` are the ones from the [README](../README.md).

```dart
// Your own page data.
final Map<int, Set<(int, int)>> ayahsOfPage = {
  604: {
    for (var a = 1; a <= 4; a++) (112, a),
    for (var a = 1; a <= 5; a++) (113, a),
    for (var a = 1; a <= 6; a++) (114, a),
  },
};
int openPage = 604;

final page = HandsFreePage(
  scorer: engine.scorer,
  search: search,
  isOnPage: (surah, ayah) => ayahsOfPage[openPage]!.contains((surah, ayah)),
);
await search.preloadIndex();

// Start:
page.begin();
final decoder = TajweedTakeDecoder(vocab: engine.model.tokens);
final session = await engine.model.listen(
  options: const TajweedSessionOptions(
    heads: TajweedTakeDecoder.activeHeads,
    topK: TajweedTakeDecoder.defaultTopK,
  ),
);
session.chunks.listen((chunk) => page.onResult(decoder.decodeChunk(chunk)));

// When the user turns the page:
openPage = 603;
page.onPageTurned();

// Stop:
final heads = await session.finish();
await page.onResult(decoder.decodeFinishedHeads(heads));
await page.end();
```

The words then arrive on `engine.scorer.onEvent`, as always.

## What happens when...

| | |
| :--- | :--- |
| the ayah is also on another page | It is found: only the open page is searched. |
| two ayahs on the page begin alike | The search waits until the reader comes to a word that differs. |
| the reader opens with Isti'adha or Basmalah | They are cut off before the search, so that they disturb neither it nor the first words. |
| the reader goes on over the page end | Tracking goes on. Turn your page when a word of the next one arrives. |
| the reader chose an ayah by hand | Do not use this class. Call `engine.start(from: ...)`. |
| the surah ends | Choose the next one with `setTargetSurah`, or `begin()` again. |
