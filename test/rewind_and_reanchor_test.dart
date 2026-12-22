import 'dart:io';

import 'package:quran_tarteel/src/config.dart';
import 'package:quran_tarteel/src/core_types.dart';
import 'package:quran_tarteel/src/dictation/auto_reanchor.dart';
import 'package:quran_tarteel/src/dictation/sequencer.dart';
import 'package:quran_tarteel/src/dictation/worker.dart';
import 'package:quran_tarteel/src/reference/words_phonemes_loader.dart';

int _passed = 0;
int _failed = 0;
final List<String> _failures = [];

void check(String name, bool condition, [String? detail]) {
  if (condition) {
    _passed++;
    stdout.writeln('PASS: $name');
  } else {
    _failed++;
    final msg = 'FAIL: $name${detail != null ? " -> $detail" : ""}';
    _failures.add(msg);
    stdout.writeln(msg);
  }
}

List<String> tokenizePhonemes(String s) {
  final tokens = <String>[];
  int i = 0;
  while (i < s.length) {
    final c = s[i];
    if ((c == 'a' || c == 'i' || c == 'u') && i + 1 < s.length && s[i + 1] == c) {
      tokens.add('$c$c');
      i += 2;
    } else {
      tokens.add(c);
      i++;
    }
  }
  return tokens;
}

class SyntheticSurah {
  final int surahNumber;
  final List<String> words;
  final List<int> ayahs;
  final List<int> wordsInAyah;
  final List<int> boundaries;
  final String fullPhonemes;
  final List<List<WordTajweedRule>>? wordRules;
  final List<int>? charRuleClasses;
  final List<List<ComposedWord>>? wordForms;

  SyntheticSurah({
    required this.surahNumber,
    required this.words,
    required this.ayahs,
    required this.wordsInAyah,
    required this.boundaries,
    required this.fullPhonemes,
    this.wordRules,
    this.charRuleClasses,
    this.wordForms,
  });

  factory SyntheticSurah.fromWords(
    List<String> words, {
    List<int>? ayahs,
    int surahNumber = 999,
  }) {
    final resolvedAyahs = ayahs ?? List<int>.filled(words.length, 1);
    final wInAyah = <int>[];
    final boundaries = <int>[];
    final buf = StringBuffer();
    int prevAyah = -1;
    int idx = 0;
    for (int i = 0; i < words.length; i++) {
      boundaries.add(buf.length);
      buf.write(words[i]);
      if (resolvedAyahs[i] != prevAyah) {
        prevAyah = resolvedAyahs[i];
        idx = 0;
      }
      wInAyah.add(idx++);
    }
    boundaries.add(buf.length);
    return SyntheticSurah(
      surahNumber: surahNumber,
      words: words,
      ayahs: resolvedAyahs,
      wordsInAyah: wInAyah,
      boundaries: boundaries,
      fullPhonemes: buf.toString(),
    );
  }

  factory SyntheticSurah.fromRepoSurah(List<QuranVerse> verses, int surahNumber) {
    final words = <String>[];
    final ayahs = <int>[];
    final wInAyah = <int>[];
    final boundaries = <int>[];
    final buf = StringBuffer();
    final wordRules = <List<WordTajweedRule>>[];
    final charClasses = <int>[];
    final wordForms = <List<ComposedWord>>[];
    for (final v in verses) {
      for (int w = 0; w < v.phonemeWords.length; w++) {
        boundaries.add(buf.length);
        buf.write(v.phonemeWords[w]);
        words.add(v.phonemeWords[w]);
        ayahs.add(v.ayah);
        wInAyah.add(w);
        wordRules.add(w < v.wordRules.length ? v.wordRules[w] : const []);
        final cc = w < v.wordCharClasses.length
            ? v.wordCharClasses[w]
            : List<int>.filled(v.phonemeWords[w].length, 0);
        if (cc.length == v.phonemeWords[w].length) {
          charClasses.addAll(cc);
        } else {
          for (int k = 0; k < v.phonemeWords[w].length; k++) {
            charClasses.add(k < cc.length ? cc[k] : 0);
          }
        }
        wordForms.add(w < v.wordForms.length ? v.wordForms[w] : const []);
      }
    }
    boundaries.add(buf.length);
    return SyntheticSurah(
      surahNumber: surahNumber,
      words: words,
      ayahs: ayahs,
      wordsInAyah: wInAyah,
      boundaries: boundaries,
      fullPhonemes: buf.toString(),
      wordRules: wordRules,
      charRuleClasses: charClasses,
      wordForms: wordForms,
    );
  }
}

class Harness {
  final DictationSequencer seq;
  final List<IsolateEvent> events;
  int _segId = 1;

  Harness._(this.seq, this.events);

  factory Harness.create(
    SyntheticSurah surah, {
    int startWord = 0,
    bool isTajweed = false,
    TrackerConfig config = const TrackerConfig(),
  }) {
    final events = <IsolateEvent>[];
    final seq = DictationSequencer(events.add);
    seq.updateConfig(config);
    seq.setSurahReference(
      SetSurahReferenceCommand(
        surahNumber: surah.surahNumber,
        fullPhonemes: surah.fullPhonemes,
        boundaries: surah.boundaries,
        ayahs: surah.ayahs,
        wordsInAyah: surah.wordsInAyah,
        isTajweed: isTajweed,
        wordRules: surah.wordRules,
        charRuleClasses: surah.charRuleClasses,
        wordForms: surah.wordForms,
        startGlobalWord: startWord,
        targetEpoch: 1,
      ),
    );
    return Harness._(seq, events);
  }

  void feed(
    String text, {
    bool isNewSegment = true,
    bool isFinal = false,
    bool speech = true,
    List<TokenNeuralAcoustics>? tokenAcoustics,
    double stepSec = 0.08,
  }) {
    if (isNewSegment) _segId++;
    final tokens = tokenizePhonemes(text);
    final timestamps = <double>[];
    final acoustics = <TokenNeuralAcoustics>[];
    final charTokenIndices = <int>[];
    final tokenDurations = <double>[];
    final tokenStarts = <double>[];
    final tokenEnds = <double>[];
    double t = 0.0;
    for (int i = 0; i < tokens.length; i++) {
      final tok = tokens[i];
      tokenStarts.add(t);
      t += stepSec;
      tokenEnds.add(t);
      tokenDurations.add(stepSec);
      final na = (tokenAcoustics != null && i < tokenAcoustics.length)
          ? tokenAcoustics[i]
          : const TokenNeuralAcoustics();
      for (int c = 0; c < tok.length; c++) {
        timestamps.add(t);
        acoustics.add(na);
        charTokenIndices.add(i);
      }
    }
    seq.syncStream(
      SyncStreamCommand(
        segmentId: _segId,
        isNewSegment: isNewSegment,
        asrText: text,
        timestamps: timestamps,
        neuralAcoustics: acoustics,
        charTokenIndices: charTokenIndices,
        tokenDurations: tokenDurations,
        tokenStarts: tokenStarts,
        tokenEnds: tokenEnds,
        isFinal: isFinal,
        speech: speech,
      ),
    );
  }

  List<WordPlacementEvent> get placementEvents =>
      events.whereType<WordPlacementEvent>().toList();

  List<WordVerdictEvent> get wordEvents =>
      events.whereType<WordVerdictEvent>().toList();

  List<RecitationEvent> get recitationEvents =>
      events.whereType<RecitationEvent>().toList();

  List<AutoReanchorEvent> get reanchorEvents =>
      events.whereType<AutoReanchorEvent>().toList();

  List<AyahCompletedEvent> get ayahEvents =>
      events.whereType<AyahCompletedEvent>().toList();

  List<BufferTrimmedEvent> get trimEvents =>
      events.whereType<BufferTrimmedEvent>().toList();
}

void main() async {
  // Distinct multi-consonant words so unrelated words never accidentally match.
  const distinctWords = <String>[
    'كaتaبa', // 0
    'سaمiعa', // 1
    'قaرaءa', // 2
    'ذaهaبa', // 3
    'نaظaرa', // 4
    'خaرaجa', // 5
    'دaخaلa', // 6
    'جaلaسa', // 7
    'فaهiمa', // 8
    'رaجaعa', // 9
    'حaفiظa', // 10
    'شaكaرa', // 11
  ];
  final syn = SyntheticSurah.fromWords(distinctWords);

  stdout.writeln('=== 1. Local Rewind: Single Skip ===');
  {
    // Skip w=2, green w=3,4 -> cursor=5
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[1]}${distinctWords[3]}${distinctWords[4]}');
    check(
      '1.0 setup: skip w=2, commit w=3,4',
      h.seq.targetWordCursor == 5 &&
          h.seq.committedRedWords.contains(2) &&
          h.seq.committedGreenWords.containsAll([0, 1, 3, 4]),
      'cursor=${h.seq.targetWordCursor} red=${h.seq.committedRedWords} green=${h.seq.committedGreenWords}',
    );

    // 1a: say w=2, w=3 -> rewind to 2, gen increments on 2,3,4
    h.feed('${distinctWords[2]}${distinctWords[3]}');
    final re = h.reanchorEvents;
    final gen2 = h.wordEvents.where((e) => e.wordId == 2).map((e) => e.generation).toList();
    check(
      '1a single skip rewind on w,w+1',
      re.length == 1 &&
          re.first.previousWordIndex == 5 &&
          re.first.newWordIndex == 2 &&
          re.first.editDistance == 0 &&
          h.seq.targetWordCursor == 4 &&
          !h.seq.committedRedWords.contains(2) &&
          gen2.length == 2 &&
          gen2[0] == 1 &&
          gen2[1] == 2,
      're=${re.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()} cursor=${h.seq.targetWordCursor} red=${h.seq.committedRedWords} gen2=$gen2',
    );
  }
  {
    // 1b: skip w=2, green w=3,4; say w=3, w=4 -> MUST NOT rewind
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[1]}${distinctWords[3]}${distinctWords[4]}');
    h.feed('${distinctWords[3]}${distinctWords[4]}');
    check(
      '1b single skip: saying w+1,w+2 (green) does NOT rewind',
      h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 5,
      're=${h.reanchorEvents.length} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // 1c: skip w=2, green w=3,4 (cursor=5); say lead-in w=1, w=2 -> back=4 <= default maxLookbackWords=8
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[1]}${distinctWords[3]}${distinctWords[4]}');
    h.feed('${distinctWords[1]}${distinctWords[2]}');
    check(
      '1c single skip: lead-in w-1,w rewinds to w-1 (default maxLookbackWords=8)',
      h.reanchorEvents.length == 1 &&
          h.reanchorEvents.first.newWordIndex == 1 &&
          h.seq.targetWordCursor == 3 &&
          h.seq.committedGreenWords.containsAll([0, 1, 2]),
      're=${h.reanchorEvents.map((e) => e.newWordIndex).toList()} cursor=${h.seq.targetWordCursor}',
    );
    // Same scenario with maxLookbackWords=3 blocks back=4
    final hCap = Harness.create(
      syn,
      startWord: 0,
      config: const TrackerConfig(policy: MatchingPolicy(maxLookbackWords: 3)),
    );
    hCap.feed('${distinctWords[0]}${distinctWords[1]}${distinctWords[3]}${distinctWords[4]}');
    hCap.feed('${distinctWords[1]}${distinctWords[2]}');
    check(
      '1c-cap single skip: lead-in w-1,w (back=4) blocked when maxLookbackWords=3',
      hCap.reanchorEvents.isEmpty && hCap.seq.targetWordCursor == 5,
      're=${hCap.reanchorEvents.map((e) => e.newWordIndex).toList()} cursor=${hCap.seq.targetWordCursor}',
    );
  }
  {
    // 1d: skip w=2, green w=3,4; say w=0, w=1 -> MUST NOT rewind
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[1]}${distinctWords[3]}${distinctWords[4]}');
    h.feed('${distinctWords[0]}${distinctWords[1]}');
    check(
      '1d single skip: saying w-2,w-1 (not adjacent to red) does NOT rewind',
      h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 5,
      're=${h.reanchorEvents.length} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // 1e: rewind to w=0 when w=0 was skipped
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[1]}${distinctWords[2]}');
    final setupOk = h.seq.committedRedWords.contains(0) && h.seq.targetWordCursor == 3;
    h.feed('${distinctWords[0]}${distinctWords[1]}');
    check(
      '1e rewind to w=0 (start of surah)',
      setupOk &&
          h.reanchorEvents.length == 1 &&
          h.reanchorEvents.first.newWordIndex == 0 &&
          h.seq.targetWordCursor == 2 &&
          !h.seq.committedRedWords.contains(0),
      'setup=$setupOk re=${h.reanchorEvents.map((e) => e.newWordIndex).toList()} cursor=${h.seq.targetWordCursor}',
    );
  }

  stdout.writeln('\n=== 2. Local Rewind: Multi-Skip (default maxLookaheadWords=3, maxLookbackWords=8) ===');
  for (final retryStart in [1, 2, 3, 4]) {
    // Word 0 green, words 1,2,3 skipped (maxLookaheadWords=3), words 4,5,6,7 green -> cursor=8 (back=4..7 <= maxLookbackWords=8)
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[4]}${distinctWords[5]}${distinctWords[6]}${distinctWords[7]}');
    final setupOk = h.seq.targetWordCursor == 8 &&
        h.seq.committedRedWords.containsAll([1, 2, 3]) &&
        h.seq.committedGreenWords.containsAll([0, 4, 5, 6, 7]);
    h.feed('${distinctWords[retryStart]}${distinctWords[retryStart + 1]}');
    final expectedRewind = retryStart <= 3;
    check(
      '2.$retryStart multi-skip w=1..3, cursor=8, retry $retryStart..${retryStart + 1}',
      setupOk &&
          (expectedRewind
              ? (h.reanchorEvents.length == 1 &&
                  h.reanchorEvents.first.newWordIndex == retryStart &&
                  h.seq.targetWordCursor == retryStart + 2)
              : (h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 8)),
      'setup=$setupOk re=${h.reanchorEvents.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // Lead-in w=0 before multi-skip 1..3 at cursor=8 (back=8 == default maxLookbackWords)
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[4]}${distinctWords[5]}${distinctWords[6]}${distinctWords[7]}');
    h.feed('${distinctWords[0]}${distinctWords[1]}');
    check(
      '2.leadin multi-skip w=1..3, cursor=8, retry lead-in 0,1 (back=8 == maxLookbackWords)',
      h.reanchorEvents.length == 1 &&
          h.reanchorEvents.first.newWordIndex == 0 &&
          h.seq.targetWordCursor == 2,
      're=${h.reanchorEvents.map((e) => e.newWordIndex).toList()} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // Cap check: maxLookbackWords=3 blocks w=3 from cursor=8 (back=5 > 3)
    final hCap = Harness.create(
      syn,
      startWord: 0,
      config: const TrackerConfig(policy: MatchingPolicy(maxLookbackWords: 3)),
    );
    hCap.feed('${distinctWords[0]}${distinctWords[4]}${distinctWords[5]}${distinctWords[6]}${distinctWords[7]}');
    hCap.feed('${distinctWords[3]}${distinctWords[4]}');
    check(
      '2.cap maxLookbackWords=3 blocks rewind to w=3 when cursor=8 (back=5 > 3)',
      hCap.seq.targetWordCursor == 8 && hCap.reanchorEvents.isEmpty,
      're=${hCap.reanchorEvents.map((e) => e.newWordIndex).toList()} cursor=${hCap.seq.targetWordCursor}',
    );
  }
  {
    // Disabled check: maxLookbackWords=0 disables local backward rewind entirely
    final hOff = Harness.create(
      syn,
      startWord: 0,
      config: const TrackerConfig(policy: MatchingPolicy(maxLookbackWords: 0)),
    );
    hOff.feed('${distinctWords[0]}${distinctWords[2]}${distinctWords[3]}');
    hOff.feed('${distinctWords[1]}${distinctWords[2]}');
    check(
      '2.off maxLookbackWords=0 disables local backward rewind',
      hOff.reanchorEvents.isEmpty &&
          hOff.seq.targetWordCursor == 4 &&
          hOff.seq.committedRedWords.contains(1),
      're=${hOff.reanchorEvents.map((e) => e.newWordIndex).toList()} cursor=${hOff.seq.targetWordCursor}',
    );
  }

  stdout.writeln('\n=== 3. Cross-Ayah Boundary & Long Ayah (within maxLookbackWords=8) ===');
  {
    final ayahs = [1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2];
    final sAyah = SyntheticSurah.fromWords(distinctWords, ayahs: ayahs);

    // 3a: skip last word of ayah 1 (w=2), green w=3,4 (cursor=5 -> back=3 <= maxLookbackWords=8)
    final h1 = Harness.create(sAyah, startWord: 0);
    h1.feed('${distinctWords[0]}${distinctWords[1]}${distinctWords[3]}${distinctWords[4]}');
    final ayah1Before = h1.ayahEvents.map((e) => e.ayah).toList();
    h1.feed('${distinctWords[2]}${distinctWords[3]}');
    // After rewind to w=2 (ayah 1), committing w=2 then w=3 (ayah 2) should emit AyahCompletedEvent(1) again!
    final ayah1After = h1.ayahEvents.map((e) => e.ayah).toList();
    check(
      '3a cross-ayah rewind (back=3) + re-emits AyahCompletedEvent(1)',
      h1.reanchorEvents.length == 1 &&
          h1.reanchorEvents.first.newWordIndex == 2 &&
          h1.seq.targetWordCursor == 4 &&
          ayah1Before.contains(1) &&
          ayah1After.where((a) => a == 1).length == 2,
      're=${h1.reanchorEvents.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()} ayahBefore=$ayah1Before ayahAfter=$ayah1After',
    );

    // 3b: skip last word of ayah 1 (w=2), green w=3,4,5,6 (cursor=7 -> back=5 <= default maxLookbackWords=8)
    final h2 = Harness.create(sAyah, startWord: 0);
    h2.feed('${distinctWords[0]}${distinctWords[1]}${distinctWords[3]}${distinctWords[4]}${distinctWords[5]}${distinctWords[6]}');
    h2.feed('${distinctWords[2]}${distinctWords[3]}');
    check(
      '3b cross-ayah rewind (back=5) works with default maxLookbackWords=8',
      h2.reanchorEvents.length == 1 &&
          h2.reanchorEvents.first.newWordIndex == 2 &&
          h2.seq.targetWordCursor == 4,
      're=${h2.reanchorEvents.map((e) => e.newWordIndex).toList()} cursor=${h2.seq.targetWordCursor}',
    );
  }
  {
    // 3c: long single ayah (back = 8 == default maxLookbackWords) -> rewinds cleanly
    final h = Harness.create(syn, startWord: 0);
    h.feed(
      '${distinctWords[0]}${distinctWords[2]}${distinctWords[3]}${distinctWords[4]}'
      '${distinctWords[5]}${distinctWords[6]}${distinctWords[7]}${distinctWords[8]}',
    );
    final setupOk = h.seq.committedRedWords.contains(1) && h.seq.targetWordCursor == 9;
    h.feed('${distinctWords[1]}${distinctWords[2]}');
    check(
      '3c same long ayah: back=8 rewinds with default maxLookbackWords=8',
      setupOk &&
          h.reanchorEvents.length == 1 &&
          h.reanchorEvents.first.newWordIndex == 1 &&
          h.seq.targetWordCursor == 3,
      'setup=$setupOk re=${h.reanchorEvents.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()} cursor=${h.seq.targetWordCursor}',
    );
  }

  stdout.writeln('\n=== 4. Forward Priority (Lean Forward) ===');
  {
    // Skip w=1, cursor=4; next audio matches m0 (w=4) exact -> must move forward
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[2]}${distinctWords[3]}');
    h.feed(distinctWords[4]);
    check(
      '4a m0 exact beats rewind',
      h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 5,
      're=${h.reanchorEvents.length} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // Skip w=1, cursor=4; next audio matches m0 (w=4) with 1 consonant edit -> must move forward
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[2]}${distinctWords[3]}');
    // نaظaرa -> نaبaرa (1 consonant edit)
    h.feed('نaبaرa');
    check(
      '4b m0 with 1 consonant edit beats rewind',
      h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 5,
      're=${h.reanchorEvents.length} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // Skip w=1, cursor=4; next audio matches forward skip (w=5, w=6) -> skips forward
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[2]}${distinctWords[3]}');
    h.feed('${distinctWords[5]}${distinctWords[6]}');
    check(
      '4c forward skip beats rewind',
      h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 7 && h.seq.committedRedWords.contains(4),
      're=${h.reanchorEvents.length} cursor=${h.seq.targetWordCursor} red=${h.seq.committedRedWords}',
    );
  }

  stdout.writeln('\n=== 5. False-Rewind Resistance ===');
  {
    // 5a: noisy anchor w=1 (1 consonant edit) + w=2 -> MUST NOT rewind
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[2]}${distinctWords[3]}');
    // سaمiعa -> سaمiحa (1 consonant edit)
    h.feed('سaمiحa${distinctWords[2]}');
    check(
      '5a noisy anchor (consEdits>0) does NOT rewind',
      h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 4,
      're=${h.reanchorEvents.length} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // 5b: single-word echo of skipped w=1 without w=2 -> MUST NOT rewind
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[2]}${distinctWords[3]}');
    h.feed(distinctWords[1]);
    check(
      '5b single-word echo (no w+1) does NOT rewind',
      h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 4,
      're=${h.reanchorEvents.length} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // 5c: skipped w=1 + 3 chars noise + w=2 (matchStart > 2 on w+1) -> MUST NOT rewind
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[2]}${distinctWords[3]}');
    h.feed('${distinctWords[1]}تaطaز${distinctWords[2]}');
    check(
      '5c gap>2 before w+1 does NOT rewind',
      h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 4,
      're=${h.reanchorEvents.length} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // 5d: leading consonant prefix before w=1 (matches lookahead skip prefix rule)
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[2]}${distinctWords[3]}');
    h.feed('تa${distinctWords[1]}${distinctWords[2]}');
    check(
      '5d leading consonant prefix before red w,w+1 rewinds (same rule as lookahead)',
      h.reanchorEvents.length == 1 &&
          h.reanchorEvents.first.newWordIndex == 1 &&
          h.seq.targetWordCursor == 3,
      're=${h.reanchorEvents.map((e) => e.newWordIndex).toList()} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // 5e: no skipped words at all -> repeating w=0, w=1 MUST NOT rewind
    final h = Harness.create(syn, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[1]}${distinctWords[2]}${distinctWords[3]}');
    h.feed('${distinctWords[0]}${distinctWords[1]}');
    check(
      '5e no red words: repeating earlier green words does NOT rewind',
      h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 4,
      're=${h.reanchorEvents.length} cursor=${h.seq.targetWordCursor}',
    );
  }
  {
    // 5f: empty / short ayahs list doesn't crash
    final shortAyahs = SyntheticSurah(
      surahNumber: 998,
      words: distinctWords.sublist(0, 5),
      ayahs: const [],
      wordsInAyah: const [],
      boundaries: [0, 6, 12, 18, 24, 30],
      fullPhonemes: distinctWords.sublist(0, 5).join(),
    );
    final h = Harness.create(shortAyahs, startWord: 0);
    h.feed('${distinctWords[0]}${distinctWords[2]}${distinctWords[3]}');
    h.feed('${distinctWords[1]}${distinctWords[2]}');
    check(
      '5f empty ayahs list handles rewind cleanly without crash',
      h.reanchorEvents.length == 1 && h.reanchorEvents.first.newWordIndex == 1,
      're=${h.reanchorEvents.map((e) => e.newWordIndex).toList()}',
    );
  }

  stdout.writeln('\n=== 6. Qalqalah Hold & sdk_bridge Missing Head ===');
  {
    final jsonStr = await File('assets/words_phonemes.json').readAsString();
    final parsed = WordsPhonemesLoader.parseJsonString(jsonStr);
    // Surah 112 (Al-Ikhlas): قُلْ هُوَ اللَّهُ أَحَدٌ (ayah 1: w=0..3, w=3 ends in د Qalqalah)
    final ikhlas = SyntheticSurah.fromRepoSurah(parsed[111], 112);
    final cfgQal = TrackerConfig.general(
      tajweed: const TajweedConfig(checkQalqalah: true, qalqalahTau: 0.5),
    );
    final h = Harness.create(ikhlas, startWord: 0, isTajweed: true, config: cfgQal);
    // Skip w=3 (أحد), commit ayah 2 (w=4..5)
    final a1 = '${ikhlas.words[0]}${ikhlas.words[1]}${ikhlas.words[2]}';
    final a2 = '${ikhlas.words[4]}${ikhlas.words[5]}';
    h.feed('$a1$a2', speech: false, isFinal: true);
    final setupOk = h.seq.committedRedWords.contains(3) && h.seq.targetWordCursor == 6;

    // Retry w=3 + w=4 with incomplete Qalqalah & speech=true -> should hold
    final retryText = '${ikhlas.words[3]}${ikhlas.words[4]}';
    final tokCount = tokenizePhonemes(retryText).length;
    final incompleteNa = List<TokenNeuralAcoustics>.filled(
      tokCount,
      const TokenNeuralAcoustics(
        qalqalahScore: null,
        isQalqalahComplete: false,
        hasQalqalahGap: false,
      ),
    );
    h.feed(retryText, isNewSegment: true, speech: true, isFinal: false, tokenAcoustics: incompleteNa);
    final heldCursor = h.seq.targetWordCursor;
    final heldReanchors = h.reanchorEvents.length;

    // Now speech stops (same segment, speech=false) -> must rewind cleanly, NO stuck!
    h.feed(retryText, isNewSegment: false, speech: false, isFinal: false, tokenAcoustics: incompleteNa);
    check(
      '6a Qalqalah hold on rewind anchor holds during speech=true and releases on speech=false',
      setupOk &&
          heldCursor == 6 &&
          heldReanchors == 0 &&
          h.reanchorEvents.length == 1 &&
          h.reanchorEvents.first.newWordIndex == 3 &&
          h.seq.targetWordCursor == 5,
      'setup=$setupOk heldCursor=$heldCursor heldRe=$heldReanchors finalRe=${h.reanchorEvents.map((e) => e.newWordIndex).toList()} finalCursor=${h.seq.targetWordCursor}',
    );

    // 6b: attr_qalqalah absent -> hasQalqalahGap: true (sdk_bridge.dart) -> must NOT stall
    final missingHeadNa = List<TokenNeuralAcoustics>.filled(
      tokCount,
      const TokenNeuralAcoustics(
        qalqalahScore: null,
        isQalqalahComplete: false,
        hasQalqalahGap: true,
      ),
    );
    final h2 = Harness.create(ikhlas, startWord: 0, isTajweed: true, config: cfgQal);
    h2.feed('$a1$a2', speech: false, isFinal: true);
    h2.feed(retryText, isNewSegment: true, speech: true, isFinal: false, tokenAcoustics: missingHeadNa);
    check(
      '6b missing attr_qalqalah (hasQalqalahGap=true) does NOT stall rewind even while speech=true',
      h2.reanchorEvents.length == 1 &&
          h2.reanchorEvents.first.newWordIndex == 3 &&
          h2.seq.targetWordCursor == 5,
      're=${h2.reanchorEvents.map((e) => e.newWordIndex).toList()} cursor=${h2.seq.targetWordCursor}',
    );
  }

  stdout.writeln('\n=== 7. AutoReanchorFinder: Direction, Mutashabihat, Self-Match, Ping-Pong ===');
  {
    // Build a surah with unique words + a repeated passage (Mutashabihat)
    final words = <String>[
      // 0..3: unique passage A
      'غaفaرaنa', 'لaطaفaخa', 'مaبaعaثa', 'صaدaقaوa',
      // 4..7: filler 1
      'كaتaبaقa', 'سaمiعaبa', 'ذaهaبaنa', 'خaرaجaمa',
      // 8..11: repeated passage M1
      'وaرaزaقaنa', 'شaكaرaتaمa', 'عaلiمaنa', 'حaكiمaنa',
      // 12..15: filler 2
      'جaلaسaفa', 'رaجaعaضa', 'ظaهaرaثa', 'بaلaغaطa',
      // 16..19: repeated passage M2 (identical to M1!)
      'وaرaزaقaنa', 'شaكaرaتaمa', 'عaلiمaنa', 'حaكiمaنa',
      // 20..23: unique passage B
      'نaصaرaهaم', 'يaغaفaرa', 'قaدiيaرa', 'وaجaدaهa',
    ];
    final s = SyntheticSurah.fromWords(words);
    final cfgBidirectional = TrackerConfig.general(
      enableAutoReanchor: true,
      reanchorStallThreshold: 20,
      reanchor: const ReanchorPolicy(allowBackward: true),
    );
    final cfgForwardOnly = TrackerConfig.general(
      enableAutoReanchor: true,
      reanchorStallThreshold: 20,
      reanchor: const ReanchorPolicy(allowBackward: false),
    );

    final queryA = '${words[0]}${words[1]}${words[2]}';
    final queryB = '${words[20]}${words[21]}${words[22]}';
    final queryM = '${words[8]}${words[9]}${words[10]}';

    // 7a: allowBackward: true finds unique backward passage A from cursor=20
    final rBack = AutoReanchorFinder.findReanchor(
      rawQuery: queryA,
      fullPhonemes: s.fullPhonemes,
      wordBoundaries: s.boundaries,
      wordCount: words.length,
      targetWordCursor: 20,
      config: cfgBidirectional,
    );
    check(
      '7a allowBackward=true jumps backward to unique passage A (w=0)',
      rBack != null && rBack.wordIndex == 0,
      'result=${rBack?.wordIndex} dist=${rBack?.dist}',
    );

    // 7b: allowBackward: false rejects backward passage A from cursor=20
    final rBackBlocked = AutoReanchorFinder.findReanchor(
      rawQuery: queryA,
      fullPhonemes: s.fullPhonemes,
      wordBoundaries: s.boundaries,
      wordCount: words.length,
      targetWordCursor: 20,
      config: cfgForwardOnly,
    );
    check(
      '7b allowBackward=false rejects backward jump',
      rBackBlocked == null,
      'result=${rBackBlocked?.wordIndex}',
    );

    // 7c: allowBackward: false still jumps forward to unique passage B from cursor=0
    final rFwd = AutoReanchorFinder.findReanchor(
      rawQuery: queryB,
      fullPhonemes: s.fullPhonemes,
      wordBoundaries: s.boundaries,
      wordCount: words.length,
      targetWordCursor: 0,
      config: cfgForwardOnly,
    );
    check(
      '7c allowBackward=false jumps forward to unique passage B (w=20)',
      rFwd != null && rFwd.wordIndex == 20,
      'result=${rFwd?.wordIndex}',
    );

    // 7d: Mutashabihat (M1 == M2) from cursor=0 -> returns null (ambiguous!)
    final rAmb = AutoReanchorFinder.findReanchor(
      rawQuery: queryM,
      fullPhonemes: s.fullPhonemes,
      wordBoundaries: s.boundaries,
      wordCount: words.length,
      targetWordCursor: 0,
      config: cfgBidirectional,
    );
    check(
      '7d Mutashabihat (M1 & M2 identical) returns null from cursor=0',
      rAmb == null,
      'result=${rAmb?.wordIndex} dist=${rAmb?.dist}',
    );

    // 7e: CRITICAL SELF-MATCH BUG TEST!
    // Cursor IS AT w=8 (M1). Reciter stalls saying M1 (exact match at w=8, dist=0).
    // M2 at w=16 ALSO matches (dist=0). Expected: MUST return null (do NOT jump to M2!).
    final rSelf = AutoReanchorFinder.findReanchor(
      rawQuery: queryM,
      fullPhonemes: s.fullPhonemes,
      wordBoundaries: s.boundaries,
      wordCount: words.length,
      targetWordCursor: 8,
      config: cfgBidirectional,
    );
    check(
      '7e SELF-MATCH GUARD: stalling AT M1 (w=8) must NOT falsely jump to M2 (w=16)',
      rSelf == null,
      'FALSE JUMP: cursor=8 jumped to w=${rSelf?.wordIndex} (dist=${rSelf?.dist}) because w==targetWordCursor was filtered before ambiguity check!',
    );

    // 7f: CRITICAL SELF-MATCH PING-PONG TEST!
    // Suppose M1 (w=8) and M2 (w=16) are identical. From w=8 it returns w=16.
    // From w=16 on the EXACT SAME query, does it return w=8?!
    final rBackPingPong = AutoReanchorFinder.findReanchor(
      rawQuery: queryM,
      fullPhonemes: s.fullPhonemes,
      wordBoundaries: s.boundaries,
      wordCount: words.length,
      targetWordCursor: 16,
      config: cfgBidirectional,
    );
    check(
      '7f PING-PONG GUARD: same query at w=16 must NOT bounce back to w=8',
      rSelf == null && rBackPingPong == null,
      'PING-PONG DETECTED: 8->${rSelf?.wordIndex} and 16->${rBackPingPong?.wordIndex} on identical query!',
    );

    // 7g: NEAR-IDENTICAL Mutashabihat (1 char diff, gap < ambiguityDistGap=3)
    final wordsNear = List<String>.from(words);
    wordsNear[16] = 'وaرaزaقaتa'; // 1 char changed vs words[8] = 'وaرaزaقaنa'
    final sNear = SyntheticSurah.fromWords(wordsNear);
    final rNearSelf = AutoReanchorFinder.findReanchor(
      rawQuery: queryM,
      fullPhonemes: sNear.fullPhonemes,
      wordBoundaries: sNear.boundaries,
      wordCount: wordsNear.length,
      targetWordCursor: 8,
      config: cfgBidirectional,
    );
    check(
      '7g NEAR-IDENTICAL SELF-MATCH GUARD: exact match at w=8 vs 1-edit M2 at w=16 must return null',
      rNearSelf == null,
      'FALSE JUMP: cursor=8 (exact dist=0) jumped to w=${rNearSelf?.wordIndex} (dist=${rNearSelf?.dist})!',
    );

    // 7h: Distant twin with dist >= ambiguityDistGap (e.g. w=8 is noisy dist=5, w=16 is exact dist=0)
    //     Should still jump to the clearly better match w=16.
    final wordsClearWin = List<String>.from(words);
    wordsClearWin[8] = 'وaتaظaخaجa'; // 4+ edits vs queryM
    final sClearWin = SyntheticSurah.fromWords(wordsClearWin);
    final rClearWin = AutoReanchorFinder.findReanchor(
      rawQuery: queryM,
      fullPhonemes: sClearWin.fullPhonemes,
      wordBoundaries: sClearWin.boundaries,
      wordCount: wordsClearWin.length,
      targetWordCursor: 8,
      config: cfgBidirectional,
    );
    check(
      '7h unambiguous distant twin (gap >= ambiguityDistGap) still jumps cleanly',
      rClearWin != null && rClearWin.wordIndex == 16,
      'result=${rClearWin?.wordIndex} dist=${rClearWin?.dist}',
    );
  }

  stdout.writeln('\n=== 7.5. Stall Deduplication & Double-Rewind Generation ===');
  {
    // Feed identical stalled junk buffer 10 times -> no hang, no duplicate reanchor events
    final cfg = TrackerConfig.general(
      enableAutoReanchor: true,
      reanchorStallThreshold: 20,
      reanchor: const ReanchorPolicy(allowBackward: true),
    );
    final h = Harness.create(syn, startWord: 0, config: cfg);
    final junk = 'پپپپپپپپپپپپپپپپپپپپپپپپپ';
    for (int i = 0; i < 10; i++) {
      h.feed(junk, isNewSegment: i == 0);
    }
    check(
      '7.5a repeated unchanged stalled buffer never hangs or reanchors',
      h.reanchorEvents.isEmpty && h.seq.targetWordCursor == 0,
      're=${h.reanchorEvents.length} cursor=${h.seq.targetWordCursor}',
    );

    // Clean double rewind: skip 1,2 -> rewind to 1,2 (gen 2) — actually verify
    // skipping 1,2 -> rewind to 1,2 -> then manual jump? No: pure rewind sequence:
    // skip 1,2,3 (gen 1) -> rewind to 1,2 (invalidates 1..5 -> gen 2 on 1..5)
    // -> skip 3 again (gen 2) -> rewind to 3,4 (gen 3 on 3..5).
    final hDbl = Harness.create(syn, startWord: 0);
    hDbl.feed('${distinctWords[0]}${distinctWords[4]}${distinctWords[5]}'); // skip 1,2,3 (gen 1), green 4,5
    hDbl.feed('${distinctWords[1]}${distinctWords[2]}'); // rewind to 1 (invalidates 1..5 -> gen 2), green 1,2
    hDbl.feed('${distinctWords[4]}${distinctWords[5]}'); // skip 3 (gen 2), green 4,5 (gen 3)
    hDbl.feed('${distinctWords[3]}${distinctWords[4]}'); // rewind to 3 (invalidates 3..5 -> gen 3), green 3,4
    final gens3 = hDbl.wordEvents.where((e) => e.wordId == 3).map((e) => e.generation).toList();
    check(
      '7.5b double rewind increments word generation monotonically (1 -> 2 -> 3)',
      gens3.length == 3 && gens3[0] == 1 && gens3[1] == 2 && gens3[2] == 3,
      'gens3=$gens3 events=${hDbl.reanchorEvents.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()}',
    );
  }

  stdout.writeln('\n=== 8. Buffer Trim + Rewind After Long Input ===');
  {
    // Build a 16-word single ayah so consumption crosses slidingWindowCushion(20)+trimBatch(20)=40
    final longWords = List<String>.generate(16, (i) => distinctWords[i % 12] + (i >= 12 ? 'ب' : ''));
    final sLong = SyntheticSurah.fromWords(longWords);
    final h = Harness.create(sLong, startWord: 0);
    // Green 0..10 (over 66 chars -> triggers trim!)
    final prefix = longWords.sublist(0, 11).join();
    h.feed(prefix);
    final trimmed = h.trimEvents.isNotEmpty;
    // Now continue same segment skipping w=11, matching w=12, w=13
    final cont = '$prefix${longWords[12]}${longWords[13]}';
    h.feed(cont, isNewSegment: false);
    final skipOk = h.seq.committedRedWords.contains(11) && h.seq.targetWordCursor == 14;
    // New segment retries w=11, w=12
    h.feed('${longWords[11]}${longWords[12]}', isNewSegment: true);
    check(
      '8 buffer trim + rewind in same ayah works cleanly',
      trimmed &&
          skipOk &&
          h.reanchorEvents.length == 1 &&
          h.reanchorEvents.first.newWordIndex == 11 &&
          h.seq.targetWordCursor == 13,
      'trimmed=$trimmed skipOk=$skipOk re=${h.reanchorEvents.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()} cursor=${h.seq.targetWordCursor}',
    );
  }

  stdout.writeln('\n=== 9. Real Quran (Al-Baqarah 2:282 & Ar-Rahman 55) ===');
  {
    final jsonStr = await File('assets/words_phonemes.json').readAsString();
    final parsed = WordsPhonemesLoader.parseJsonString(jsonStr);
    // Ar-Rahman (55) has famous repeated refrain فبأي آلاء ربكما تكذبان
    final rahman = SyntheticSurah.fromRepoSurah(parsed[54], 55);
    // Find ayah 13 and ayah 16 (first two occurrences of the refrain)
    final a13Words = <String>[];
    int a13Start = -1;
    final a16Words = <String>[];
    int a16Start = -1;
    for (int i = 0; i < rahman.words.length; i++) {
      if (rahman.ayahs[i] == 13) {
        if (a13Start == -1) a13Start = i;
        a13Words.add(rahman.words[i]);
      } else if (rahman.ayahs[i] == 16) {
        if (a16Start == -1) a16Start = i;
        a16Words.add(rahman.words[i]);
      }
    }
    final refrainQuery = a13Words.join();
    final cfgBidirectional = TrackerConfig.general(
      enableAutoReanchor: true,
      reanchorStallThreshold: 20,
      reanchor: const ReanchorPolicy(allowBackward: true),
    );
    final rRahman = AutoReanchorFinder.findReanchor(
      rawQuery: refrainQuery,
      fullPhonemes: rahman.fullPhonemes,
      wordBoundaries: rahman.boundaries,
      wordCount: rahman.words.length,
      targetWordCursor: a13Start,
      config: cfgBidirectional,
    );
    check(
      '9a Ar-Rahman refrain (31x repeated): stalling at ayah 13 returns null',
      rRahman == null,
      'jumped to w=${rRahman?.wordIndex} ayah=${rRahman != null ? rahman.ayahs[rRahman.wordIndex] : null}',
    );

    // Real Natlu-style test on Al-Baqarah ayah 282 (longest ayah): multi-skip 3 words, green 4 more, retry
    final baqarah = SyntheticSurah.fromRepoSurah(parsed[1], 2);
    int a282Start = -1;
    for (int i = 0; i < baqarah.words.length; i++) {
      if (baqarah.ayahs[i] == 282) {
        a282Start = i;
        break;
      }
    }
    // Use Natlu config: enableAutoReanchor: true, default maxLookaheadWords=3, maxLookbackWords=8
    final natluCfg = TrackerConfig.general(enableAutoReanchor: true);
    final natluCfgLookback10 = TrackerConfig.general(
      enableAutoReanchor: true,
      policy: const MatchingPolicy(maxLookbackWords: 10),
    );
    final h = Harness.create(baqarah, startWord: a282Start, config: natluCfg);
    final w = baqarah.words;
    // Green 0, skip 1,2,3, green 4,5,6,7 (back=7 <= default maxLookbackWords=8)
    h.feed('${w[a282Start]}${w[a282Start + 4]}${w[a282Start + 5]}${w[a282Start + 6]}${w[a282Start + 7]}');
    final setupOk = h.seq.targetWordCursor == a282Start + 8 &&
        h.seq.committedRedWords.containsAll([a282Start + 1, a282Start + 2, a282Start + 3]);
    // Retry 1,2
    h.feed('${w[a282Start + 1]}${w[a282Start + 2]}');
    check(
      '9b Real Al-Baqarah 2:282 multi-skip (3 words skipped, 4 green) rewinds cleanly with default config',
      setupOk &&
          h.reanchorEvents.length == 1 &&
          h.reanchorEvents.first.newWordIndex == a282Start + 1 &&
          h.seq.targetWordCursor == a282Start + 3,
      'setup=$setupOk re=${h.reanchorEvents.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()} cursor=${h.seq.targetWordCursor} target=${a282Start + 3}',
    );

    // 9c: EXACT Natlu log repro — Surah 5:9 words 316..321:
    // skip 316 (وaعaدa), 317 (لaaهu); green 318..321 (cursor=322 -> back=5 <= default maxLookbackWords=8)
    final maida = SyntheticSurah.fromRepoSurah(parsed[4], 5);
    final mw = maida.words;

    final h59 = Harness.create(maida, startWord: 316, config: natluCfg);
    h59.feed('ءa${mw[318]}${mw[319]}${mw[320]}${mw[321]}');
    final s59Setup = h59.seq.targetWordCursor == 322 &&
        h59.seq.committedRedWords.containsAll([316, 317]) &&
        h59.seq.committedGreenWords.containsAll([318, 319, 320, 321]);
    h59.feed('ءaلaaهuلaذiiنa');
    final m317 = h59.wordEvents.where((e) => e.wordId == 317).last;
    check(
      '9c Exact Natlu Surah 5:9 repro (default config): retry "ءaلaaهuلaذiiنa" rewinds to 317 (exact variant, no skippedAsr)',
      s59Setup &&
          h59.reanchorEvents.length == 1 &&
          h59.reanchorEvents.first.newWordIndex == 317 &&
          h59.seq.targetWordCursor == 319 &&
          m317.cleanAsr == 'ءaلaaهu' &&
          !h59.seq.committedRedWords.contains(317),
      'setup=$s59Setup re=${h59.reanchorEvents.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()} cursor=${h59.seq.targetWordCursor} clean317="${m317.cleanAsr}"',
    );

    // 9d: Exact Surah 5:9 repro with ءa on BOTH words (ءaلaaهuءaلaذiiنa)
    final h59b = Harness.create(maida, startWord: 316, config: natluCfg);
    h59b.feed('ءa${mw[318]}${mw[319]}${mw[320]}${mw[321]}');
    h59b.feed('ءaلaaهuءaلaذiiنa');
    check(
      '9d Surah 5:9 retry "ءaلaaهuءaلaذiiنa" (hamzat al-wasl on both words, default config) rewinds to 317',
      h59b.reanchorEvents.length == 1 &&
          h59b.reanchorEvents.first.newWordIndex == 317 &&
          h59b.seq.targetWordCursor == 319,
      're=${h59b.reanchorEvents.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()} cursor=${h59b.seq.targetWordCursor}',
    );

    // 9e-cap: Surah 5:9 -> 5:10 cross-ayah (back=10 > default maxLookbackWords=8) blocked by default cap
    final h59Cap = Harness.create(maida, startWord: 316, config: natluCfg);
    h59Cap.feed('ءa${mw[318]}${mw[319]}${mw[320]}${mw[321]}${mw[322]}${mw[323]}${mw[324]}${mw[325]}${mw[326]}');
    h59Cap.feed('ءaلaaهuلaذiiنa');
    check(
      '9e-cap Surah 5:9->5:10 (back=10) blocked by default maxLookbackWords=8',
      h59Cap.reanchorEvents.isEmpty && h59Cap.seq.committedRedWords.contains(317),
      're=${h59Cap.reanchorEvents.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()} cursor=${h59Cap.seq.targetWordCursor}',
    );

    // 9e: Surah 5:9 -> 5:10 cross-ayah (back=10) rewinds when maxLookbackWords=10
    final h59c = Harness.create(maida, startWord: 316, config: natluCfgLookback10);
    h59c.feed('ءa${mw[318]}${mw[319]}${mw[320]}${mw[321]}${mw[322]}${mw[323]}${mw[324]}${mw[325]}${mw[326]}');
    final s59cSetup = maida.ayahs[326] > maida.ayahs[317] &&
        h59c.seq.committedRedWords.containsAll([316, 317]);
    h59c.feed('ءaلaaهuلaذiiنa');
    check(
      '9e Surah 5:9->5:10 cross-ayah rewind on "ءaلaaهuلaذiiنa" (maxLookbackWords=10) rewinds to 317',
      s59cSetup &&
          h59c.reanchorEvents.length == 1 &&
          h59c.reanchorEvents.first.newWordIndex == 317 &&
          h59c.seq.targetWordCursor == 319,
      'setup=$s59cSetup ayah317=${maida.ayahs[317]} ayah326=${maida.ayahs[326]} re=${h59c.reanchorEvents.map((e) => "${e.previousWordIndex}->${e.newWordIndex}").toList()} cursor=${h59c.seq.targetWordCursor}',
    );
  }

  // ── 10. Split event contract: eventSeq, Placement->Verdict order, newGenerations ──
  {
    final surah = SyntheticSurah.fromWords(distinctWords.sublist(0, 6));
    final h = Harness.create(surah);
    h.feed('${distinctWords[0]}${distinctWords[1]}${distinctWords[3]}${distinctWords[4]}');
    h.feed('${distinctWords[2]}${distinctWords[3]}');

    final rec = h.recitationEvents;
    bool seqMonotonic = rec.isNotEmpty;
    for (int i = 1; i < rec.length; i++) {
      if (rec[i].eventSeq <= rec[i - 1].eventSeq) {
        seqMonotonic = false;
        break;
      }
    }
    final reIdx = rec.indexWhere((e) => e is AutoReanchorEvent);
    final re = reIdx >= 0 ? rec[reIdx] as AutoReanchorEvent : null;
    final afterRe = reIdx >= 0 ? rec.sublist(reIdx + 1) : const <RecitationEvent>[];
    final orderedPairAfterRe = afterRe.length >= 2 &&
        afterRe[0] is WordPlacementEvent &&
        afterRe[1] is WordVerdictEvent &&
        (afterRe[0] as WordPlacementEvent).wordId == 2 &&
        (afterRe[1] as WordVerdictEvent).wordId == 2 &&
        (afterRe[0] as WordPlacementEvent).generation == 2 &&
        (afterRe[1] as WordVerdictEvent).generation == 2 &&
        (afterRe[1] as WordVerdictEvent).revision == 1;
    final gensOk = re != null &&
        re.newWordIndex == 2 &&
        re.newGenerations[2] == 2 &&
        re.newGenerations[3] == 2 &&
        re.newGenerations[4] == 2;
    check(
      '10a split event contract (monotonic eventSeq, newGenerations, Reanchor->Placement->Verdict order)',
      seqMonotonic && gensOk && orderedPairAfterRe,
      'seqMonotonic=$seqMonotonic newGens=${re?.newGenerations} orderedPair=$orderedPairAfterRe',
    );
  }

  stdout.writeln('\n=== SUMMARY ===');
  stdout.writeln('Passed: $_passed | Failed: $_failed');
  if (_failures.isNotEmpty) {
    exitCode = 1;
  }
}
