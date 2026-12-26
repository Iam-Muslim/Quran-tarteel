<div align="center">

### الحمد لله رب العالمين • بفضل الله و برحمته

</div>

# Example app

A small app for `quran_tarteel`: choose a surah, recite, and watch the words change colour. All in [lib/main.dart](lib/main.dart).

Get a free key from [sdk.quranlab.ai](https://sdk.quranlab.ai), then:

```bash
flutter pub get
flutter run --dart-define=QURANLAB_KEY=qlk_v1_your_api_key_here
```

It uses `model.listen()`, so run it on Android or in the browser. On Windows it opens, but there is no microphone without [`quranlab_tajweedformer_record`](../doc/API_GUIDE.md#windows-and-linux).

| To see how to... | Look at |
| :--- | :--- |
| load the model and connect everything | `_initEngine` |
| turn events into colours | `_onRecitationEvent` |
| start and stop a take | `_startRecording`, `_stopRecording` |
| find an ayah by voice | `_startSearchSession` |

Green is right, yellow is a Tajweed mistake, red is skipped or read wrongly.
