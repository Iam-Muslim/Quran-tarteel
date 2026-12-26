# AGENTS.md

For work on this package. To build an app with it, use [skills/quran-tarteel-integration/SKILL.md](skills/quran-tarteel-integration/SKILL.md).

## Commands

- `flutter pub get`
- `dart analyze lib test`
- `flutter test`
- Example: `cd example && flutter run --dart-define=QURANLAB_KEY=qlk_v1_...`

## Where things are

| File | Holds |
| :--- | :--- |
| `lib/quran_tarteel.dart` | Main import: exports the SDK and `scoring.dart`; `TajweedSessionBinder` |
| `lib/scoring.dart` | `QuranScorer`, and what is public. No SDK import here |
| `lib/src/sdk_bridge.dart` | `TajweedTakeDecoder`: SDK output to `TranscriptionResult` |
| `lib/src/config.dart`, `core_types.dart` | Settings; verdicts, errors, small types |
| `lib/src/calibration.dart` | Reads the thresholds that come with the model |
| `lib/src/dictation/sequencer.dart` | Which word is next: skips, lookback, jumps, late Tajweed results |
| `lib/src/dictation/word_matcher.dart` | Whether the sounds are this word |
| `lib/src/dictation/auto_reanchor.dart` | Finds the place after a jump |
| `lib/src/dictation/worker*.dart` | Events, and the background isolate (in-process on web) |
| `lib/src/reference/` | Reads `assets/words_phonemes.json`, builds a `QuranTrack` |
| `lib/src/search/` | Voice search |
| `lib/src/tajweed/` | Rules, lengths, grading |

## Rules of the code

- `strict` stays exact. What `general` forgives is behind `policy.maxConsonantEdits > 0`.
- A pause (`speech: false`) must never delay a word.
- Red is decided only when a later word pair is heard, and a green word never turns red unless tracking goes back and it is read again.
- On several skipped words, only the first gets `cleanAsr`. Red words have `tajweedErrors: null`.
- Sounds, other readings and rule places come from `assets/words_phonemes.json`. Do not write them into Dart code.
- `qalqalahTau` comes from the model's calibration, never from a constant.
- Test a change of matching both ways: right words that turn red, and similar wrong words that turn green.

## Boundaries

- Screens, Quran text, page numbers, recording and SDK start/stop belong to the app.
- Removed, do not document or bring back: `CtcWordScorer`, `TrackerConfig.strict()`, `TrackerConfig.beginner()`, `MatchingStrictness.beginner`, `TajweedConfig.none()`, `SkipReason.noise`, `QuranDictationMatcher.alignWord`.
- Every Dart block in the docs must compile. Say a thing in one guide and link to it from the others.
