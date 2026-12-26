# App checklist

What a finished app needs besides the [quick start](../README.md#quick-start). For people and for AI assistants.

## While listening

| Do | Because |
| :--- | :--- |
| Let one take run on over pauses, ayah ends and page turns. | `resetBuffer()` or a new take in the middle of a word loses it. |
| Finish a take before you start another, or change the surah. | The model runs one take at a time, and the last words belong to the old surah. |
| Handle `TajweedEnded` on `binder.onSessionEvent`. | A take also ends by itself: app in the background, a phone call, or after 20 minutes. |
| Mute the microphone while your app plays sound. | The model hears it as the reader. See [Your own recording](API_GUIDE.md#your-own-recording). |
| Keep noise, echo and volume filters off when you record yourself. | They damage Madd endings and weak letters. |
| Search by voice only while no ayah is chosen. | For jumps during tracking there is [auto-reanchor](VOICE_SEARCH_AND_REANCHOR.md#following-a-reader-who-jumps). |

## Showing the result

| Do | Because |
| :--- | :--- |
| Always show the newest event of a word. | A Tajweed mistake can arrive a moment later. |
| Ignore an event when `keyOf(index, trackId: event.trackId)` is `null`. | It belongs to a surah that was left. |
| Clear colours from `newWordIndex` on after an `AutoReanchorEvent`, and yourself after your own jump. | Those words will be read again. |
| Show the Quran text from your own data only. | `cleanAsr` is [sounds](SKIPPED_AND_MISMATCH_HANDLING.md#what-cleanasr-looks-like). |
| Let the user choose between `general` and `strict`. | `strict` is for Hifz; in everyday reading it is too hard for most. |
| Say that automatic feedback can be wrong. | It does not replace a teacher. |

## Starting and stopping the SDK

- Create **one** `TajweedClient` and **one** model, at app start. Keep them for the life of the app.
- Users tap quickly. Run start and stop one after the other:

```dart
Future<void> _queue = Future.value();

Future<void> inOrder(Future<void> Function() job) {
  final done = _queue.then((_) => job());
  _queue = done.catchError((_) {}); // one failure must not block the next
  return done;
}

void onRecordPressed() => inOrder(() => engine.start(from: chosenWord));
void onStopPressed() => inOrder(engine.stop);
```

- Show the download the first time (`client.model(onProgress: ...)`, about 56 MB), and handle [the errors](API_GUIDE.md#from-the-sdk).
- You may tell QuranLab where the reader was, before you finish the take. It saves the SDK a search of its own:

```dart
await session.reportRecited(surah: 1, ayahFrom: 1, ayahTo: 7);
await binder.finishAndFlush(session);
```

## Before you release

- [ ] Your text has the same words as the package: `repository.getVerse(s, a).wordCount` for all 6,236 ayahs.
- [ ] Airplane mode works after the first start.
- [ ] A refused microphone shows a message, not an empty screen.
- [ ] Record, stop and record again quickly; change the surah while recording; send the app to the background and come back.
- [ ] Read one ayah right, one with a wrong word, and skip one word. The colours are right.
- [ ] Android: the certificate that signs the store version is on your key, not only the debug one.
- [ ] The app is free and without ads ([license](../LICENSE)).
