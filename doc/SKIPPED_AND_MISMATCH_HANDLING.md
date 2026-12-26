# Red words

A word is red when `event.verdict == WordEvaluationVerdict.skipped`. It was either left out, or read wrongly:

| `event.skipReason` | Meaning | `event.cleanAsr` |
| :--- | :--- | :--- |
| `SkipReason.skipped` | Nothing was heard for this word. | `''` |
| `SkipReason.mismatch` | Something else was heard. | what was heard, for example `لiغaضiu` |

`event.expectedPhonemes` is what should have been read (`لiغaدi`). `tajweedErrors` is always `null` on a red word.

```dart
void onVerdict(WordVerdictEvent event) {
  if (event.verdict != WordEvaluationVerdict.skipped) return;
  switch (event.skipReason!) {
    case SkipReason.skipped:
      showNote('This word was left out');
    case SkipReason.mismatch:
      showNote('Read differently. Heard: ${toArabic(event.cleanAsr)}');
  }
}
```

**Several red words in a row:** only the first gets the text that was heard, because nobody can say which part belongs to which word. The others say `skipped`. If you show one message for the whole group, take `cleanAsr` from the first.

## What `cleanAsr` looks like

It is sounds, not Quran writing. Never put it in the Mushaf in place of the word.

| Sign | Sound |
| :--- | :--- |
| Arabic letters | consonants; `ء` is every hamza |
| `a` `i` `u` | fatha, kasra, damma |
| `aa` `ii` `uu` | long vowels |
| `ں` | a hidden noon (before letters of ikhfaa) |

There is no sign for shaddah: `رaبi` is both `رَبِ` and `رَبِّ`. The length of a shaddah is checked in Tajweed mode.

This makes it readable for a note or a details sheet:

```dart
String toArabic(String sounds) => sounds
    .replaceAll('aa', '\u064Eا')
    .replaceAll('ii', '\u0650ي')
    .replaceAll('uu', '\u064Fو')
    .replaceAll('a', '\u064E')
    .replaceAll('i', '\u0650')
    .replaceAll('u', '\u064F')
    .replaceAll('ں', 'ن');
```

## Showing it to the reader

1. **Colour the right word red in the Mushaf.** Keep the Quran text as it is.
2. **On tap, say which of the two it was:** "left out" or "read differently".
3. **Show what was heard only when it is close** to `expectedPhonemes`, for example at most two different signs. A long or strange text is usually noise, or several words together. Then "read differently" is enough.
4. **Do not guess another Quran word** from it, unless it is exactly that word's sounds. A wrong guess is worse than none. The sounds of any word are in `repository.getVerse(surah, ayah).phonemeWords`; its written text comes from your app.

## Too many red words?

- Use `general` instead of `strict` ([what each accepts](API_GUIDE.md#what-strict-accepts)). It is made for everyday reading.
- Check that nothing else reaches the microphone, and that noise filters are off ([Your own recording](API_GUIDE.md#your-own-recording)).
- Turn on the [debug log](API_GUIDE.md#debug-log). Each `✗` line says why the word was refused.
